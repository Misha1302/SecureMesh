import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'http_api.dart';

final class _Buffer extends Struct {
  external Pointer<Uint8> data;
  @UintPtr()
  external int length;
}

typedef _Write = Int32 Function();
typedef _Run = Int32 Function(
  _Buffer,
  _Buffer,
  Pointer<NativeFunction<_Write>>,
);
typedef _Freshness = Int32 Function(_Buffer, _Buffer);
typedef _Attached = Int32 Function(_Buffer);
typedef _Dispatch = int Function(
  _Buffer,
  _Buffer,
  Pointer<NativeFunction<_Write>>,
);

/// A capability to one unlocked native connection. Holds no independent copy
/// of the SQLCipher key and never opens a database by path.
final class LinuxDirectoryHandoff {
  LinuxDirectoryHandoff._(this._token, this._run, this._freshness);

  final Uint8List _token;
  final _Dispatch _run;
  final int Function(_Buffer, _Buffer) _freshness;
  Future<bool>? _refreshing;
  bool _writing = false, _closing = false;

  static _Buffer _bytes(Arena arena, Uint8List bytes) {
    final buffer = arena<_Buffer>().ref;
    buffer.length = bytes.length;
    buffer.data = arena<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    buffer.data.asTypedList(bytes.length).setAll(0, bytes);
    return buffer;
  }

  static LinuxDirectoryHandoff? tryOpen(String token) {
    if (!Platform.isLinux || token.length != 36) return null;
    try {
      final override = Platform.environment['SECUREMESH_CRYPTO_LIB'];
      final library = DynamicLibrary.open(
        override != null && override.isNotEmpty
            ? override
            : '${File(Platform.resolvedExecutable).parent.path}/lib/libsecuremesh_crypto.so',
      );
      final run = library.lookupFunction<_Run, _Dispatch>(
        'securemesh_kt_handoff_v1',
      );
      final attached = library.lookupFunction<_Attached, int Function(_Buffer)>(
        'securemesh_kt_attached_v1',
      );
      final freshness = library
          .lookupFunction<_Freshness, int Function(_Buffer, _Buffer)>(
            'securemesh_kt_freshness_v1',
          );
      final bytes = utf8.encode(token);
      return using(
        (arena) => attached(_bytes(arena, bytes)) == 1
            ? LinuxDirectoryHandoff._(bytes, run, freshness)
            : null,
      );
    } catch (_) {
      return null;
    }
  }

  /// Called only after a concrete handoff was denied. Preserve the denial for
  /// all other policy failures. The new attempt runs the complete guard again.
  Future<bool> refreshAfterDenial(HttpClient http, Uri endpoint) {
    return _refreshing ??= _refresh(
      http,
      endpoint,
    ).whenComplete(() => _refreshing = null);
  }

  Future<bool> _refresh(HttpClient http, Uri endpoint) async {
    int check(Uint8List bundle) => _closing
        ? -1
        : using(
            (arena) => _freshness(_bytes(arena, _token), _bytes(arena, bundle)),
          );
    // A locked or unavailable profile has no reason to contact the server.
    if (check(Uint8List(0)) != 0) return false;
    try {
      final result = await meshHttp(
        http,
        endpoint,
        '/v1/directory/witness-observations',
        maxResponseBytes: 1024,
      );
      if (result is! Map || result['observations'] is! String) return false;
      final bundle = base64Decode(result['observations'] as String);
      return bundle.isNotEmpty && bundle.length <= 453 && check(bundle) == 1;
    } catch (_) {
      return false;
    }
  }

  /// The callback may only enqueue bytes on the already selected transport.
  /// It must return synchronously. A later retry requires a new call.
  void run(Map<String, dynamic> attempt, void Function() write) {
    if (_writing || _closing) {
      throw StateError('DIRECTORY_HANDOFF_REQUIRED');
    }
    var writeEntered = false;
    Object? error;
    StackTrace? stack;
    final callback = NativeCallable<_Write>.isolateLocal(() {
      try {
        writeEntered = true;
        write();
        return 1;
      } catch (e, trace) {
        error = e;
        stack = trace;
        return 0;
      }
    }, exceptionalReturn: 0);
    _writing = true;
    try {
      final result = using(
        (arena) => _run(
          _bytes(arena, _token),
          _bytes(arena, utf8.encode(jsonEncode(attempt))),
          callback.nativeFunction,
        ),
      );
      if (error != null) Error.throwWithStackTrace(error!, stack!);
      if (result != 1) {
        // Only a denial before the callback is eligible for reconciliation or
        // witness renewal. An error after handing off bytes remains visible.
        throw StateError(
          writeEntered
              ? 'DIRECTORY_HANDOFF_UNCERTAIN'
              : 'DIRECTORY_HANDOFF_REQUIRED',
        );
      }
    } finally {
      callback.close();
      _writing = false;
    }
  }

  void close() {
    _closing = true;
    _token.fillRange(0, _token.length, 0);
  }
}
