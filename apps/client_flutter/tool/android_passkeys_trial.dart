// Device trial. Build with SECUREMESH_PASSKEY_RP_ID=passkey.securemesh.test
// and --target tool/android_passkeys_trial.dart on a disposable Android device.
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('securemesh/passkeys');
  final origin = await channel.invokeMethod<String>('origin');
  if (const bool.fromEnvironment('EXPECT_DISABLED')) {
    if (origin != null) throw StateError('Unexpected signing origin');
    for (final method in ['create', 'get']) {
      try {
        await channel.invokeMethod<String>(method, {'requestJson': '{}'});
        throw StateError('Unconfigured ceremony accepted');
      } on PlatformException catch (error) {
        if (error.code != 'PASSKEY_UNAVAILABLE') rethrow;
      }
    }
    debugPrint('PASS securemesh Android disabled by default');
    return;
  }
  if (origin == null ||
      !RegExp(r'^android:apk-key-hash:[A-Za-z0-9_-]{43}$').hasMatch(origin)) {
    throw StateError('Expected configured signing origin');
  }
  for (final method in ['create', 'get']) {
    final options = method == 'create'
        ? {
            'rp': {'id': 'unrelated.invalid'},
          }
        : {'rpId': 'unrelated.invalid'};
    try {
      await channel.invokeMethod<String>(method, {
        'requestJson': jsonEncode(options),
      });
      throw StateError('Unexpected ceremony for unrelated RP');
    } on PlatformException catch (error) {
      if (error.code != 'PASSKEY_FAILED') rethrow;
    }
  }
  // The host compares this public value with apksigner's SHA-256 digest.
  debugPrint('PASS securemesh Android RP bounds $origin');
  // The host dismisses the system chooser if a provider is present.
  try {
    await channel.invokeMethod<String>('get', {
      'requestJson': jsonEncode({
        'rpId': 'passkey.securemesh.test',
        'challenge': base64Url
            .encode(List.generate(32, (i) => i))
            .replaceAll('=', ''),
        'userVerification': 'required',
      }),
    });
    throw StateError('Unexpected credential on a fresh isolated device');
  } on PlatformException catch (error) {
    if (!{'PASSKEY_UNAVAILABLE', 'PASSKEY_CANCELLED'}.contains(error.code)) {
      rethrow;
    }
    debugPrint('PASS securemesh Android provider ${error.code}');
  }
}
