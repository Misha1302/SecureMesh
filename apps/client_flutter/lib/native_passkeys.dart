import 'dart:convert';

import 'package:flutter/services.dart';

import 'account_reauthentication.dart';
import 'account_setup.dart';
import 'transport.dart';

const nativePasskeyChannel = MethodChannel('securemesh/passkeys');
const _prefix = '/v2/auth/passkeys';

class NativePasskeys implements RegistrationPasskeys {
  NativePasskeys(this.endpoint, this.request, this.checkOwner);

  final Uri endpoint;
  final DeviceLoginRequest request;
  final void Function() checkOwner;
  Future<({Uri rp, bool signup, bool removal})?>? _association;
  Future<({Uri rp, bool signup, bool removal})?> get _rp =>
      _association ??= _checkAssociation();
  Future<bool> get signupAvailable async => (await _rp)?.signup == true;
  Future<bool> get removalAvailable async => (await _rp)?.removal == true;
  Future<bool>? _availability;
  Future<bool> get available => _availability ??= _rp.then((rp) => rp != null);

  void resetAvailability() {
    _association = null;
    _availability = null;
  }

  Future<({Uri rp, bool signup, bool removal})?> _checkAssociation() async {
    try {
      checkOwner();
      final origin = await nativePasskeyChannel.invokeMethod<String>('origin');
      if (origin == null ||
          endpoint.scheme != 'https' ||
          endpoint.userInfo.isNotEmpty ||
          endpoint.toString() != endpoint.origin) {
        return null;
      }
      final capabilities = await request('$_prefix/capabilities');
      checkOwner();
      if (capabilities is! Map || capabilities['enabled'] != true) return null;
      final configured = capabilities['origin'];
      if (configured == null && !capabilities.containsKey('rpId')) {
        // Original servers publish just the enabled flag and accept only their
        // exact HTTPS web origin. The iOS app can prove this local association.
        return origin == endpoint.origin
            ? (rp: endpoint, signup: false, removal: false)
            : null;
      }
      if (configured is! String) return null;
      final rp = Uri.tryParse(configured);
      if (rp == null ||
          rp.scheme != 'https' ||
          rp.host.isEmpty ||
          rp.userInfo.isNotEmpty ||
          rp.origin != configured ||
          rp.origin != endpoint.origin ||
          rp.host != capabilities['rpId']) {
        return null;
      }
      final binding = (
        rp: rp,
        signup: capabilities['bootstrapOnlyRegistration'] == true,
        removal: capabilities['accountRemoval'] == true,
      );
      if (origin.startsWith('android:apk-key-hash:')) {
        final allowed = capabilities['androidOrigins'];
        return allowed is List && allowed.contains(origin) ? binding : null;
      }
      return origin == rp.origin ? binding : null;
    } catch (_) {
      return null;
    }
  }

  Future<dynamic> _ceremony({
    Map<String, dynamic>? enrollmentProfile,
    String? name,
    String? removalRequest,
    required Map<String, dynamic> fields,
    required DeviceLoginRequest send,
    required Future<Map<String, dynamic>> Function(String payload) sign,
  }) async {
    final enroll = enrollmentProfile != null;
    final association = await _rp;
    if (association == null) throw ApiFailure(400, 'PASSKEY_UNAVAILABLE');
    checkOwner();
    final purpose = enroll
        ? 'enroll'
        : removalRequest != null
        ? 'remove-account'
        : 'login';
    final start = await send('$_prefix/$purpose/options', data: fields);
    checkOwner();
    if (start is! Map ||
        start['challengeId'] is! String ||
        (start['challengeId'] as String).isEmpty) {
      throw const FormatException('Invalid passkey challenge');
    }
    final options = start['publicKey'];
    if (options is! Map) throw const FormatException('Invalid passkey options');
    final relyingParty = options['rp'];
    final rp = enroll && relyingParty is Map
        ? relyingParty['id']
        : options['rpId'];
    final selection = options['authenticatorSelection'];
    final uv = enroll && selection is Map
        ? selection['userVerification']
        : options['userVerification'];
    if (enrollmentProfile != null) {
      final user = options['user'];
      if (selection is! Map ||
          selection['residentKey'] != 'required' ||
          user is! Map ||
          user['name'] != enrollmentProfile['username'] ||
          user['id'] != _userHandle(enrollmentProfile['userId'] as String)) {
        throw const FormatException('Invalid passkey enrollment');
      }
    }
    final challenge = options['challenge'];
    if ((enroll && (relyingParty is! Map || selection is! Map)) ||
        rp != association.rp.host ||
        uv != 'required' ||
        challenge is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(challenge)) {
      throw const FormatException('Invalid passkey policy');
    }
    final bytes = base64Url.decode(base64Url.normalize(challenge));
    if (base64Url.encode(bytes).replaceAll('=', '') != challenge) {
      throw const FormatException('Invalid passkey challenge');
    }
    final result = await nativePasskeyChannel.invokeMethod<String>(
      enroll ? 'create' : 'get',
      {'requestJson': jsonEncode(options)},
    );
    checkOwner();
    if (result == null || result.length > 262144) {
      throw const FormatException('Invalid passkey response');
    }
    final credential = jsonDecode(result);
    if (credential is! Map ||
        credential['type'] != 'public-key' ||
        credential['response'] is! Map) {
      throw const FormatException('Invalid passkey response');
    }
    final statement = 'securemesh/passkey/$purpose/1/${base64.encode(bytes)}';
    final signature = await sign(base64.encode(utf8.encode(statement)));
    checkOwner();
    return send(
      '$_prefix/$purpose/finish',
      data: {
        'challengeId': start['challengeId'],
        'credential': credential,
        'proof': signature['signature'],
        if (enroll && name != null) 'name': name,
        'requestId': ?removalRequest,
      },
    );
  }

  Future<String> confirmRemoval({
    required Map<String, dynamic> profile,
    required Map<String, dynamic> identity,
    required DeviceLoginRequest authenticated,
    required Future<Map<String, dynamic>> Function(String payload) sign,
  }) async {
    checkReauthenticationOwner(profile, endpoint, identity);
    if (profile['trustState'] != 'DEVICE_TRUSTED' || !await removalAvailable) {
      throw ApiFailure(403, 'REMOVAL_CONFIRMATION_REQUIRED');
    }
    final id = profile['deviceId'] as String;
    final result = await _ceremony(
      fields: {'requestId': id},
      removalRequest: id,
      send: authenticated,
      sign: sign,
    );
    checkOwner();
    if (result is! Map ||
        result['confirmation'] is! String ||
        (result['confirmation'] as String).isEmpty) {
      throw const FormatException('Invalid removal confirmation');
    }
    return result['confirmation'] as String;
  }

  @override
  Future<Map<String, dynamic>> login({
    required Map<String, dynamic> profile,
    required Map<String, dynamic> identity,
    required Future<Map<String, dynamic>> Function(String payload) sign,
  }) async {
    checkReauthenticationOwner(profile, endpoint, identity);
    final session = await _ceremony(
      fields: {
        'username': profile['username'],
        'deviceId': profile['deviceId'],
        'publicKey': identity['public_key'],
        'expectedUserId': profile['userId'],
        'expectedTrustState': profile['trustState'],
        'deviceBoundRefresh': true,
      },
      send: request,
      sign: sign,
    );
    checkOwner();
    return checkedReauthenticationSession(profile, session, request);
  }

  @override
  bool credentialUnavailable(Object error) =>
      error is PlatformException && error.code == 'PASSKEY_UNAVAILABLE';

  // The API uses Guid.ToByteArray() for the WebAuthn user handle (the first
  // three UUID fields are encoded little-endian).
  static String _userHandle(String uuid) {
    final bytes = uuidBytes(uuid);
    final handle = [
      ...bytes.sublist(0, 4).reversed,
      ...bytes.sublist(4, 6).reversed,
      ...bytes.sublist(6, 8).reversed,
      ...bytes.sublist(8),
    ];
    return base64Url.encode(handle).replaceAll('=', '');
  }

  @override
  Future<void> enroll({
    String? name,
    required Map<String, dynamic> profile,
    required Map<String, dynamic> identity,
    required DeviceLoginRequest authenticated,
    required Future<Map<String, dynamic>> Function(String payload) sign,
  }) async {
    checkReauthenticationOwner(profile, endpoint, identity);
    if (profile['trustState'] != 'DEVICE_TRUSTED' ||
        (profile['requiresEnrollment'] == true &&
            profile['enrollmentVerified'] != true)) {
      throw ApiFailure(403, 'REAUTHENTICATION_MISMATCH');
    }
    await _ceremony(
      enrollmentProfile: profile,
      name: name,
      fields: {},
      send: authenticated,
      sign: sign,
    );
    checkOwner();
  }
}
