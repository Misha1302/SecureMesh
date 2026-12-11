import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'http_api.dart';
import 'local_client.dart';
import 'transport.dart';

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
  LinuxDirectoryHandoff._(
    this._token,
    this._run,
    this._freshness,
    this._groupActivation,
  );

  final Uint8List _token;
  final _Dispatch _run;
  final int Function(_Buffer, _Buffer) _freshness;
  final int Function(_Buffer, _Buffer)? _groupActivation;
  Future<bool>? _refreshing;
  bool _writing = false, _closing = false;

  static _Buffer _bytes(Arena arena, Uint8List bytes) {
    final buffer = arena<_Buffer>().ref;
    buffer.length = bytes.length;
    buffer.data = arena<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    buffer.data.asTypedList(bytes.length).setAll(0, bytes);
    return buffer;
  }

  static LinuxDirectoryHandoff? tryOpen(String token) =>
      _open(token, group: false);

  /// Explicitly selects the separate group gate. Missing native support denies
  /// access; a group can never fall back to the two-party dispatcher.
  static LinuxDirectoryHandoff? tryOpenGroup(String token) =>
      _open(token, group: true);

  static LinuxDirectoryHandoff? _open(String token, {required bool group}) {
    if (!(Platform.isLinux || Platform.isAndroid) || token.length != 36) {
      return null;
    }
    try {
      // Share the exact library loader used by FRB, including Android's packaged
      // combined library. Loading a second core would split unlock registries.
      final library = nativeCryptoLibrary().ffiDynamicLibrary;
      final run = library.lookupFunction<_Run, _Dispatch>(
        group ? 'securemesh_kt_group_handoff_v1' : 'securemesh_kt_handoff_v1',
      );
      final attached = library.lookupFunction<_Attached, int Function(_Buffer)>(
        'securemesh_kt_attached_v1',
      );
      final freshness = library
          .lookupFunction<_Freshness, int Function(_Buffer, _Buffer)>(
            'securemesh_kt_freshness_v1',
          );
      final activation = group
          ? library.lookupFunction<_Freshness, int Function(_Buffer, _Buffer)>(
              'securemesh_kt_group_activate_v1',
            )
          : null;
      final bytes = utf8.encode(token);
      return using(
        (arena) => attached(_bytes(arena, bytes)) == 1
            ? LinuxDirectoryHandoff._(bytes, run, freshness, activation)
            : null,
      );
    } catch (_) {
      return null;
    }
  }

  /// Native validation requires the exact persisted own receipt and fresh
  /// root/KT evidence. Parsing a server response alone never grants membership.
  void acceptGroupActivation(Map<String, dynamic> certificate) {
    final activate = _groupActivation;
    if (_closing || _writing || activate == null) {
      throw StateError('GROUP_ACTIVATION_REQUIRED');
    }
    final encoded = utf8.encode(jsonEncode(certificate));
    if (encoded.isEmpty || encoded.length > 512 * 1024) {
      throw StateError('GROUP_ACTIVATION_REQUIRED');
    }
    final accepted = using(
      (arena) => activate(_bytes(arena, _token), _bytes(arena, encoded)),
    );
    if (accepted != 1) throw StateError('GROUP_ACTIVATION_REQUIRED');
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
    final callback = NativeCallable<_Write>.isolateLocal(() {
      try {
        writeEntered = true;
        write();
        return 1;
      } catch (_) {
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
      if (result != 1 || !writeEntered) {
        // Only a denial before the callback is eligible for reconciliation or
        // witness renewal. An error after handing off bytes remains visible.
        if (writeEntered) throw const TransportHandoffUncertain();
        throw StateError('DIRECTORY_HANDOFF_REQUIRED');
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
