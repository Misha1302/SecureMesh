import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'local_client.dart';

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
typedef _Dispatch = int Function(
  _Buffer,
  _Buffer,
  Pointer<NativeFunction<_Write>>,
);

/// An isolate-local capability to enqueue a prepared write through one
/// unlocked SQLCipher connection.
final class NativeWriteHandoff {
  NativeWriteHandoff._(this._token, this._run, this._failurePrefix);

  final Uint8List _token;
  final _Dispatch _run;
  final String _failurePrefix;
  bool _writing = false;
  bool _closed = false;

  static NativeWriteHandoff? tryOpen(
    String token,
    String symbol, {
    DynamicLibrary? library,
    String failurePrefix = 'STANDARD_HANDOFF',
  }) {
    if (token.length != 36) return null;
    try {
      final run = (library ?? nativeCryptoLibrary().ffiDynamicLibrary)
          .lookupFunction<_Run, _Dispatch>(symbol);
      return NativeWriteHandoff._(utf8.encode(token), run, failurePrefix);
    } catch (_) {
      return null;
    }
  }

  static _Buffer _bytes(Arena arena, Uint8List bytes) {
    final buffer = arena<_Buffer>().ref;
    buffer.length = bytes.length;
    buffer.data = arena<Uint8>(bytes.length);
    buffer.data.asTypedList(bytes.length).setAll(0, bytes);
    return buffer;
  }

  /// The callback may only enqueue bytes on the already prepared transport.
  void run(Map<String, dynamic> attempt, void Function() write) {
    if (_closed || _writing) throw StateError('${_failurePrefix}_REQUIRED');
    final wire = utf8.encode(jsonEncode(attempt));
    var entered = false;
    Object? error;
    StackTrace? stack;
    final callback = NativeCallable<_Write>.isolateLocal(() {
      try {
        entered = true;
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
          _bytes(arena, wire),
          callback.nativeFunction,
        ),
      );
      if (error != null) Error.throwWithStackTrace(error!, stack!);
      if (result != 1) {
        throw StateError(
          entered
              ? '${_failurePrefix}_UNCERTAIN'
              : '${_failurePrefix}_REQUIRED',
        );
      }
    } finally {
      callback.close();
      _writing = false;
    }
  }

  void close() {
    _closed = true;
    _token.fillRange(0, _token.length, 0);
  }
}
