import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/native_passkeys.dart';
import 'package:securemesh_client/transport.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const signer = 'android:apk-key-hash:trusted-app';
  final endpoint = Uri.parse('https://chat.example.test');
  final profile = {
    'username': 'tester',
    'userId': 'c41b288b-4b45-4013-b651-8efe828ec51e',
    'deviceId': 'ed345c31-c896-4aa3-93ca-ec0e2e841825',
    'trustState': 'DEVICE_TRUSTED',
    'credentialVersion': 2,
    'endpoint': endpoint.origin,
  };
  final identity = {
    'identity': profile['deviceId'],
    'public_key': base64.encode(List.filled(32, 1)),
  };
  late String origin, rp, verification;
  late bool active, lockDuringPrompt;
  late List<String> operations;
  late NativePasskeys keys;

  setUp(() {
    origin = signer;
    rp = endpoint.host;
    verification = 'required';
    active = true;
    lockDuringPrompt = false;
    operations = [];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(nativePasskeyChannel, (call) async {
      if (call.method == 'origin') return origin;
      operations.add('prompt');
      if (lockDuringPrompt) active = false;
      return '{"type":"public-key","response":{}}';
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(nativePasskeyChannel, null),
    );
    keys = NativePasskeys(
      endpoint,
      (route, {data, token, notFoundCode}) async {
        if (route.endsWith('/capabilities')) {
          return {
            'enabled': true,
            'origin': endpoint.origin,
            'rpId': endpoint.host,
            'androidOrigins': [signer],
          };
        }
        operations.add(route);
        if (route.endsWith('/options')) {
          expect(data?['expectedUserId'], profile['userId']);
          expect(data?['expectedTrustState'], 'DEVICE_TRUSTED');
          expect(data?['deviceBoundRefresh'], isTrue);
          return {
            'challengeId': 'sealed',
            'publicKey': {
              'rpId': rp,
              'userVerification': verification,
              'challenge': base64Url
                  .encode(List.filled(32, 2))
                  .replaceAll('=', ''),
            },
          };
        }
        fail('Unexpected finish after a rejected challenge or locked profile');
      },
      () {
        if (!active) throw StateError('Locked');
      },
    );
  });
  Future<void> login() async {
    await keys.login(
      profile: profile,
      identity: identity,
      sign: (_) async {
        operations.add('sign');
        return {'signature': 'unused'};
      },
    );
  }

  test(
    'Android offer requires exact installed signer in the API allowlist',
    () async {
      origin = '${signer}2';
      expect(await keys.available, isFalse);
      await expectLater(login(), throwsA(isA<ApiFailure>()));
      expect(operations, isEmpty);
      origin = signer;
      keys.resetAvailability();
      expect(await keys.available, isTrue);
    },
  );

  test('iOS associated origin must match the saved server', () async {
    origin = 'https://other.example.test';
    expect(await keys.available, isFalse);
    origin = endpoint.origin;
    keys.resetAvailability();
    expect(await keys.available, isTrue);
  });

  test('foreign RP and optional verification never reach system prompt or signing key', () async {
    rp = 'other.example.test';
    await expectLater(login(), throwsFormatException);
    rp = endpoint.host;
    verification = 'preferred';
    await expectLater(login(), throwsFormatException);
    expect(operations, [
      '/v2/auth/passkeys/login/options',
      '/v2/auth/passkeys/login/options',
    ]);
  });

  test('locking during system prompt prevents device signature and session issuance', () async {
    lockDuringPrompt = true;
    await expectLater(login(), throwsStateError);
    expect(operations, ['/v2/auth/passkeys/login/options', 'prompt']);
  });
}
