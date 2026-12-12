import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show PlatformException;

import 'account_credentials.dart';
import 'account_setup.dart';
import 'transport.dart';

final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);
const _trustStates = {'DEVICE_TRUSTED', 'DEVICE_PENDING_TRUST'};

bool canReauthenticate(Map<String, dynamic> profile) {
  final user = profile['userId'];
  final device = profile['deviceId'];
  final username = profile['username'];
  return user is String &&
      _uuid.hasMatch(user) &&
      device is String &&
      _uuid.hasMatch(device) &&
      username is String &&
      RegExp(r'^[a-z0-9_]{3,32}$').hasMatch(username) &&
      _trustStates.contains(profile['trustState']) &&
      profile['credentialVersion'] is int &&
      const {1, 2}.contains(profile['credentialVersion']);
}

Future<Map<String, dynamic>> reauthenticateDevice({
  required Map<String, dynamic> profile,
  required Uri endpoint,
  required Map<String, dynamic> identity,
  required String password,
  required DeviceLoginRequest request,
  required Future<Map<String, dynamic>> Function(String payload) sign,
  CredentialDerivation derive = accountCredentialFields,
}) async {
  checkReauthenticationOwner(profile, endpoint, identity);
  final version = profile['credentialVersion'] as int;
  final login = await signedDeviceLogin(
    endpoint: endpoint,
    username: profile['username'] as String,
    identity: identity,
    version: version,
    password: password,
    request: request,
    sign: sign,
    derive: derive,
  );
  final session = await request(
    '/v$version/auth/reauthenticate',
    data: {
      ...login,
      'expectedUserId': profile['userId'],
      'expectedTrustState': profile['trustState'],
    },
    notFoundCode: 'REAUTHENTICATION_UNAVAILABLE',
  );
  return checkedReauthenticationSession(profile, session, request);
}

void checkReauthenticationOwner(
  Map<String, dynamic> profile,
  Uri endpoint,
  Map<String, dynamic> identity,
) {
  if (!canReauthenticate(profile) ||
      identity['identity'] != profile['deviceId'] ||
      endpoint.scheme != 'https' ||
      endpoint.host.isEmpty ||
      endpoint.userInfo.isNotEmpty ||
      profile['endpoint'] != endpoint.origin) {
    throw ApiFailure(400, 'REAUTHENTICATION_MISMATCH');
  }
}

Future<Map<String, dynamic>> checkedReauthenticationSession(
  Map<String, dynamic> profile,
  dynamic session,
  DeviceLoginRequest request,
) async {
  final device = profile['deviceId'];
  final trust = profile['trustState'];
  bool validToken(Object? token) =>
      token is String &&
      token.length == 64 &&
      RegExp(r'^[0-9a-f]{64}$').hasMatch(token);
  if (session is Map && session['refreshBinding'] != 'device-signature-v1') {
    throw ApiFailure(502, 'DEVICE_REFRESH_UNAVAILABLE');
  }
  if (session is! Map ||
      session['deviceId'] != device ||
      session['trustState'] != trust ||
      !validToken(session['accessToken']) ||
      !validToken(session['refreshToken']) ||
      session['expiresIn'] is! int ||
      (session['expiresIn'] as int) < 1 ||
      (session['expiresIn'] as int) > 86400) {
    throw ApiFailure(403, 'REAUTHENTICATION_MISMATCH');
  }
  final account = await request(
    '/v1/users/me',
    token: session['accessToken'] as String,
  );
  if (account is! Map ||
      account['userId'] != profile['userId'] ||
      account['deviceId'] != device ||
      account['trustState'] != trust) {
    throw ApiFailure(403, 'REAUTHENTICATION_MISMATCH');
  }
  // Only replace the verified session fields. The local identity, trust, drafts
  // and queued messages remain owned by the open encrypted store.
  return {
    'accessToken': session['accessToken'],
    'refreshToken': session['refreshToken'],
    'expiresIn': session['expiresIn'],
    'refreshBinding': session['refreshBinding'],
  };
}

class AccountReauthenticationDialog extends StatefulWidget {
  const AccountReauthenticationDialog({
    super.key,
    required this.russian,
    required this.legacy,
    required this.username,
    required this.confirm,
    this.passkey,
    this.passkeyAvailable,
    required this.recover,
  });

  final bool russian, legacy;
  final String username;
  final Future<void> Function()? passkey;
  final Future<bool>? passkeyAvailable;
  final Future<void> Function(String password) confirm;
  final Future<void> Function(BuildContext context) recover;

  @override
  State<AccountReauthenticationDialog> createState() =>
      _AccountReauthenticationDialogState();
}

class _AccountReauthenticationDialogState
    extends State<AccountReauthenticationDialog> {
  final _password = TextEditingController();
  bool _working = false;
  String? _error;
  String _tr(String ru, String en) => widget.russian ? ru : en;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit({bool usePasskey = false}) async {
    if (_working || (!usePasskey && _password.text.isEmpty)) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      if (usePasskey) {
        await widget.passkey!();
      } else {
        await widget.confirm(_password.text);
      }
      if (mounted) Navigator.pop(context);
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _error = switch (failure) {
          PlatformException(code: 'PASSKEY_CANCELLED') when usePasskey => null,
          ApiFailure(code: 'DEVICE_REFRESH_UNAVAILABLE') => _tr(
            'Для безопасного входа требуется обновление сервера.',
            'The server needs an update before you can sign in securely.',
          ),
          ApiFailure(status: 404) => _tr(
            'Сервер не поддерживает повторный вход на том же устройстве.',
            'This server does not support signing in again on the same device.',
          ),
          ApiFailure(status: 403) => _tr(
            'Сервер не подтвердил прежний аккаунт, устройство или уровень доверия.',
            'The server could not confirm the same account, device, and trust state.',
          ),
          _ when usePasskey => _tr(
            'Не удалось войти с ключом доступа. Повторите или введите пароль аккаунта.',
            'Could not sign in with a passkey. Try again or use your account password.',
          ),
          _ => _tr(
            'Вход не выполнен. Проверьте пароль аккаунта и подключение.',
            'Could not sign in. Check your account password and connection.',
          ),
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_working,
    child: AlertDialog(
      title: Text(_tr('Войти снова', 'Sign in again')),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('@${widget.username}'),
            if (widget.passkeyAvailable != null && widget.passkey != null)
              FutureBuilder<bool>(
                future: widget.passkeyAvailable,
                builder: (_, state) => state.data == true
                    ? FilledButton.icon(
                        onPressed: _working
                            ? null
                            : () => _submit(usePasskey: true),
                        icon: const Icon(Icons.key),
                        label: Text(
                          _tr(
                            'Войти с ключом доступа',
                            'Sign in with a passkey',
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            if (widget.legacy)
              Text(
                _tr(
                  'В старом аккаунте пароль аккаунта отправляется серверу по HTTPS. Не вводите пароль локального хранилища.',
                  'This legacy account sends its account password to the server over HTTPS. Enter only your account password.',
                ),
              ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              autofocus: true,
              enabled: !_working,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) => _submit(),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: _tr('Пароль аккаунта', 'Account password'),
              ),
            ),
            TextButton(
              onPressed: _working
                  ? null
                  : () async {
                      setState(() {
                        _working = true;
                        _password.clear();
                        _error = null;
                      });
                      try {
                        await widget.recover(context);
                      } finally {
                        if (mounted) setState(() => _working = false);
                      }
                    },
              child: Text(
                _tr('Забыли пароль аккаунта?', 'Forgot your account password?'),
              ),
            ),
            if (_error case final String message)
              Semantics(liveRegion: true, child: Text(message)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _working ? null : () => Navigator.pop(context),
          child: Text(_tr('Отмена', 'Cancel')),
        ),
        FilledButton(
          onPressed: _working || _password.text.isEmpty ? null : _submit,
          child: Text(_tr('Войти', 'Sign in')),
        ),
      ],
    ),
  );
}
