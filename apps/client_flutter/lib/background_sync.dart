import 'dart:io';
import 'package:flutter/services.dart';

/// Android foreground service keeps the unlocked profile connected in the
/// background while message notifications are enabled. Its persistent notice
/// is neutral and never carries profile, sender, chat or message data.
class AndroidBackgroundSync {
  const AndroidBackgroundSync();
  static const _channel = MethodChannel('securemesh/background_sync');
  static bool get supported => Platform.isAndroid;
  Future<bool> active() async =>
      await _channel.invokeMethod<bool>('active') == true;
  Future<void> start(bool russian) =>
      _channel.invokeMethod<void>('start', russian);
  Future<void> stop() => _channel.invokeMethod<void>('stop');
}
