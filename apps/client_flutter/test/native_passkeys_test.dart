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
  late String origin, rp, verification, capabilityOrigin;
  late bool active, lockDuringPrompt, supportsBootstrap;
  late List<String> operations;
  late NativePasskeys keys;

  setUp(() {
    origin = signer;
    capabilityOrigin = endpoint.origin;
    rp = endpoint.host;
    verification = 'required';
    active = true;
    supportsBootstrap = false;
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
            'bootstrapOnlyRegistration': supportsBootstrap,
            'origin': capabilityOrigin,
            'rpId': Uri.parse(capabilityOrigin).host,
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

  test(
    'new signup requires explicit server support for retiring a bootstrap',
    () async {
      expect(await keys.available, isTrue);
      expect(await keys.signupAvailable, isFalse);
      supportsBootstrap = true;
      keys.resetAvailability();
      expect(await keys.signupAvailable, isTrue);
    },
  );

  test('iOS associated origin must match the saved server', () async {
    origin = 'https://other.example.test';
    expect(await keys.available, isFalse);
    origin = endpoint.origin;
    keys.resetAvailability();
    expect(await keys.available, isTrue);
  });

  test('a server cannot advertise a different origin to enroll or reauthenticate on either native platform', () async {
    for (final advertised in [
      'https://other.example.test',
      '${endpoint.origin}:9443',
    ]) {
      capabilityOrigin = advertised;
      for (final platformOrigin in [signer, advertised]) {
        origin = platformOrigin;
        keys.resetAvailability();
        expect(await keys.available, isFalse);
        await expectLater(login(), throwsA(isA<ApiFailure>()));
        await expectLater(
          keys.enroll(
            profile: profile,
            identity: identity,
            authenticated: (route, {data, token, notFoundCode}) async =>
                fail('Unexpected enrollment request'),
            sign: (_) async => fail('Unexpected signature'),
          ),
          throwsA(isA<ApiFailure>()),
        );
      }
    }
    expect(operations, isEmpty);
  });

  test('enrollment requires the same account handle, username and discoverable credential policy', () async {
    final options = <String, dynamic>{
      'rp': {'id': endpoint.host},
      'authenticatorSelection': {
        'userVerification': 'required',
        'residentKey': 'required',
      },
      'challenge': base64Url.encode(List.filled(32, 2)).replaceAll('=', ''),
      'user': {'name': 'tester', 'id': 'iygbxEVLE0C2UY7-go7FHg'},
    };
    Future<void> enroll() => keys.enroll(
      profile: profile,
      identity: identity,
      authenticated: (route, {data, token, notFoundCode}) async {
        expect(route, '/v2/auth/passkeys/enroll/options');
        return {'challengeId': 'sealed', 'publicKey': options};
      },
      sign: (_) async => fail('Unexpected signature'),
    );
    options['user']['name'] = 'another';
    await expectLater(enroll(), throwsFormatException);
    options['user']['name'] = 'tester';
    options['user']['id'] = 'another-handle';
    await expectLater(enroll(), throwsFormatException);
    options['user']['id'] = 'iygbxEVLE0C2UY7-go7FHg';
    options['authenticatorSelection']['residentKey'] = 'preferred';
    await expectLater(enroll(), throwsFormatException);
    expect(operations, isEmpty);
    options['authenticatorSelection']['residentKey'] = 'required';
    lockDuringPrompt = true;
    await expectLater(enroll(), throwsStateError);
    expect(operations, ['prompt']);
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
