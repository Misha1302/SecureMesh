import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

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
typedef _Attached = Int32 Function(_Buffer);
typedef _Dispatch = int Function(
  _Buffer,
  _Buffer,
  Pointer<NativeFunction<_Write>>,
);

/// A capability to one unlocked native connection. Holds no independent copy
/// of the SQLCipher key and never opens a database by path.
final class LinuxDirectoryHandoff {
  LinuxDirectoryHandoff._(this._token, this._run);

  final Uint8List _token;
  final _Dispatch _run;
  bool _writing = false, _closing = false;

  static _Buffer _bytes(Arena arena, Uint8List bytes) {
    final buffer = arena<_Buffer>().ref;
    buffer.length = bytes.length;
    buffer.data = arena<Uint8>(bytes.length);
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
      final bytes = utf8.encode(token);
      return using(
        (arena) => attached(_bytes(arena, bytes)) == 1
            ? LinuxDirectoryHandoff._(bytes, run)
            : null,
      );
    } catch (_) {
      return null;
    }
  }

  /// The callback may only enqueue bytes on the already selected transport.
  /// It must return synchronously. A later retry requires a new call.
  void run(Map<String, dynamic> attempt, void Function() write) {
    if (_writing || _closing) {
      throw StateError('DIRECTORY_HANDOFF_REQUIRED');
    }
    Object? error;
    StackTrace? stack;
    final callback = NativeCallable<_Write>.isolateLocal(() {
      try {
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
      if (result != 1) throw StateError('DIRECTORY_HANDOFF_REQUIRED');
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
