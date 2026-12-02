import 'dart:convert';
import 'dart:io';

import 'account_credentials.dart';
import 'http_api.dart';
import 'src/rust/api.dart';
import 'transport.dart';

typedef DeviceLoginRequest = Future<dynamic> Function(
  String route, {
  Map<String, dynamic>? data,
  String? token,
  String? notFoundCode,
});

/// Native passkey operations used by registration. The password controller also
/// runs in the standalone Dart recovery harness without a platform channel.
abstract interface class RegistrationPasskeys {
  Future<Map<String, dynamic>> login({
    required Map<String, dynamic> profile,
    required Map<String, dynamic> identity,
    required Future<Map<String, dynamic>> Function(String payload) sign,
  });

  Future<void> enroll({
    required Map<String, dynamic> profile,
    required Map<String, dynamic> identity,
    required DeviceLoginRequest authenticated,
    required Future<Map<String, dynamic>> Function(String payload) sign,
  });

  bool credentialUnavailable(Object error);
}

DeviceLoginRequest bindLoginRequest(HttpClient http, Uri endpoint) =>
    (route, {data, token, notFoundCode}) => meshHttp(
      http,
      endpoint,
      route,
      data: data,
      token: token,
      notFoundCode: notFoundCode,
    );

Future<Map<String, dynamic>> signedDeviceLogin({
  required Uri endpoint,
  required String username,
  required Map<String, dynamic> identity,
  required int version,
  required String password,
  required DeviceLoginRequest request,
  required Future<Map<String, dynamic>> Function(String payload) sign,
  CredentialDerivation derive = accountCredentialFields,
  String? registrationCredential,
}) async {
  final device = identity['identity'] as String;
  final publicKey = identity['public_key'] as String;
  final challenge = await request(
    '/v1/auth/challenge',
    data: {'username': username, 'deviceId': device},
  ) as Map;
  _checkChallenge(challenge, device, username);
  final proof = await sign(challenge['payload'] as String);
  final fields = registrationCredential == null
      ? await derive(
          version: version,
          endpoint: endpoint,
          username: username,
          password: password,
        )
      : {'credential': registrationCredential};
  return {
    'username': username,
    ...fields,
    'deviceId': device,
    'publicKey': publicKey,
    'clientOs': Platform.operatingSystem,
    'deviceBoundRefresh': true,
    'challengeId': challenge['challengeId'],
    'signature': proof['signature'],
  };
}

void _checkChallenge(Map challenge, String device, String username) {
  try {
    final payload = challenge['payload'] as String;
    if (payload.length > 2048) throw const FormatException();
    final parts = utf8.decode(base64Decode(payload)).split('\n');
    if (parts.length != 5 ||
        parts[0] != 'SecureMesh/device/v1' ||
        parts[1] != challenge['challengeId'] ||
        !RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
        ).hasMatch(parts[1]) ||
        parts[2] != device ||
        parts[3] != username ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(parts[4])) {
      throw const FormatException();
    }
  } catch (_) {
    throw ApiFailure(400, 'DEVICE_CHALLENGE_MISMATCH');
  }
}

/// Crash-safe setup of one local device. The SQLCipher journal precedes login;
/// retries sign with that same device, including an ambiguous/lost login reply.
class AccountSetup {
  AccountSetup({required this.store, required this.http});
  final NativeClient store;
  final HttpClient http;
  bool _busy = false;

  Future<Map<String, dynamic>> command(
    String op, [
    Map<String, dynamic> fields = const {},
  ]) async => jsonDecode(
    await store.execute(request: jsonEncode({'op': op, ...fields})),
  ) as Map<String, dynamic>;

  Future<void> prepare({
    required String device,
    required Uri endpoint,
    required String username,
    required bool registeredHere,
    int credentialVersion = 1,
    Map<String, String>? passkeyRegistration,
  }) async {
    if (endpoint.scheme != 'https' ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        (endpoint.path.isNotEmpty && endpoint.path != '/')) {
      throw ApiFailure(400, 'TLS_REQUIRED');
    }
    await command('init', {
      'identity': device,
      'onboarding': {
        'endpoint': endpoint.origin,
        'username': username,
        'registeredHere': registeredHere,
        'credentialVersion': credentialVersion,
        'passkeyRegistration': ?passkeyRegistration,
      },
    });
  }

  Future<Map<String, dynamic>> state() => command('onboarding_state');

  Future<void> finish({
    String? password,
    RegistrationPasskeys? passkeys,
  }) async {
    if (_busy) throw ApiFailure(409, 'ONBOARDING_BUSY');
    _busy = true;
    try {
      var current = await state();
      if (current['stage'] == 'complete') return;
      final draft = current['draft'] as Map<String, dynamic>?;
      if (draft == null) throw ApiFailure(400, 'ONBOARDING_DRAFT_MISSING');
      final endpoint = Uri.parse(draft['endpoint'] as String);
      final registration = draft['passkeyRegistration'] as Map?;
      if (registration != null && passkeys == null) {
        throw ApiFailure(400, 'PASSKEY_UNAVAILABLE');
      }
      final bootstrap = registration?['credential'] as String?;
      if (registration?['pendingUserId'] case final String userId) {
        final identity = await command('identity');
        final previous = <String, dynamic>{
          'deviceId': draft['deviceId'],
          'userId': userId,
          'username': draft['username'],
          'credentialVersion': 2,
          'endpoint': endpoint.origin,
          'trustState': 'DEVICE_TRUSTED',
        };
        try {
          final tokens = await passkeys!.login(
            profile: previous,
            identity: identity,
            sign: (payload) => command('sign', {'payload': payload}),
          );
          await command('onboarding_session', {
            'session': {...previous, ...tokens},
          });
          await command('onboarding_complete', {
            'account': previous,
            'passkeyConfirmed': true,
          });
          return;
        } catch (failure) {
          if (!(failure is ApiFailure &&
                  (failure.status == 401 ||
                      failure.code == 'INVALID_PASSKEY') ||
              passkeys!.credentialUnavailable(failure))) {
            rethrow;
          }
          // Enrollment may have stopped before the server accepted the key. Only
          // a fresh login with its still-live bootstrap may retry enrollment.
          await command('onboarding_reauthenticate');
          current = await state();
        }
      }
      if (current['stage'] == 'prepared') {
        if (bootstrap == null && (password == null || password.isEmpty)) {
          throw ApiFailure(401, 'ONBOARDING_PASSWORD_REQUIRED');
        }
        final me = await command('identity');
        final version = (draft['credentialVersion'] ?? 1) as int;
        final login = await signedDeviceLogin(
          endpoint: endpoint,
          username: draft['username'] as String,
          identity: me,
          version: version,
          password: password ?? '',
          registrationCredential: bootstrap,
          request: bindLoginRequest(http, endpoint),
          sign: (payload) => command('sign', {'payload': payload}),
        );
        final attempt = await command('onboarding_attempt');
        Map<String, dynamic> session;
        try {
          session = await meshHttp(
            http,
            endpoint,
            '/v$version/auth/login',
            data: login,
          ) as Map<String, dynamic>;
        } on ApiFailure catch (failure) {
          if (attempt['priorUncertain'] == false &&
              const {400, 401, 403}.contains(failure.status)) {
            await command('onboarding_rejected');
          }
          rethrow;
        }
        if (session['refreshBinding'] != 'device-signature-v1') {
          throw ApiFailure(502, 'DEVICE_REFRESH_UNAVAILABLE');
        }
        await command('onboarding_session', {'session': session});
        current = await state();
      }
      final session = (current['draft'] as Map)['session'] as Map;
      Map<String, dynamic> account;
      try {
        account = await meshHttp(
          http,
          endpoint,
          '/v1/users/me',
          token: session['accessToken'] as String,
        ) as Map<String, dynamic>;
      } on ApiFailure catch (failure) {
        if (failure.status != 401) rethrow;
        await command('onboarding_reauthenticate');
        throw ApiFailure(401, 'ONBOARDING_SESSION_EXPIRED');
      }
      if (registration != null) {
        final identity = await command('identity');
        if (account['deviceId'] != identity['identity'] ||
            session['deviceId'] != identity['identity'] ||
            account['trustState'] != 'DEVICE_TRUSTED' ||
            session['trustState'] != 'DEVICE_TRUSTED') {
          throw ApiFailure(403, 'REAUTHENTICATION_MISMATCH');
        }
        final candidate = <String, dynamic>{
          ...Map<String, dynamic>.from(session),
          'userId': account['userId'],
          'username': draft['username'],
          'credentialVersion': 2,
          'endpoint': endpoint.origin,
        };
        final request = bindLoginRequest(http, endpoint);
        Future<dynamic> authenticated(
          String route, {
          Map<String, dynamic>? data,
          String? token,
          String? notFoundCode,
        }) async {
          if (route == '/v2/auth/passkeys/enroll/finish') {
            await command('onboarding_passkey_pending', {
              'userId': account['userId'],
            });
          }
          return request(
            route,
            data: data,
            token: session['accessToken'] as String,
            notFoundCode: notFoundCode,
          );
        }

        try {
          await passkeys!.enroll(
            profile: candidate,
            identity: identity,
            authenticated: authenticated,
            sign: (payload) => command('sign', {'payload': payload}),
          );
        } on ApiFailure catch (failure) {
          if (failure.code == 'REAUTHENTICATION_REQUIRED') {
            await command('onboarding_reauthenticate');
          }
          rethrow;
        }
      }
      await command('onboarding_complete', {
        'account': account,
        if (registration != null) 'passkeyConfirmed': true,
      });
    } finally {
      _busy = false;
    }
  }
}
