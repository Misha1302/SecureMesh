import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'account_setup.dart';
import 'account_recovery.dart';
import 'account_credentials.dart';
import 'account_username.dart';
import 'display_name.dart';

import 'dart:convert';

import 'http_api.dart';
import 'local_client.dart';
import 'profile_files.dart';
import 'native_passkeys.dart';
import 'src/rust/api.dart';
import 'transport.dart';

Uri? httpsServerOrigin(String text) {
  final value = text.trim();
  if (value.isEmpty || value.contains(RegExp(r'[@\s\\]'))) return null;
  try {
    final uri = Uri.parse(value);
    if (uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.port < 1 ||
        uri.port > 65535) {
      return null;
    }
    return Uri.parse(uri.origin);
  } on FormatException {
    return null;
  }
}

class AccountOnboarding extends StatefulWidget {
  const AccountOnboarding({
    super.key,
    required this.onReady,
    this.russian = true,
    this.signIn = false,
    this.defaultServer = const String.fromEnvironment('SECUREMESH_API_ORIGIN'),
    this.resumePath,
    this.resumePassphrase,
  }) : assert((resumePath == null) == (resumePassphrase == null));
  final Future<void> Function(String path, String passphrase) onReady;
  final bool russian, signIn;
  final String defaultServer;
  final String? resumePath, resumePassphrase;
  @override
  State<AccountOnboarding> createState() => _AccountOnboardingState();
}

enum _SignupPage { profile, email, security }

class _AccountOnboardingState extends State<AccountOnboarding> {
  final endpoint = TextEditingController();
  bool editingServer = false;
  final username = TextEditingController();
  final displayName = TextEditingController();
  bool legacy = false, remembered = false;
  final revealed = <TextEditingController>{};
  final email = TextEditingController();
  final password = TextEditingController();
  final localPassword = TextEditingController();
  final verification = TextEditingController();
  final form = GlobalKey<FormState>();
  HttpClient? http;
  NativeClient? store;
  AccountSetup? setup;
  Map<String, dynamic>? draft;
  String? storePath, identity;
  ({String ru, String en})? error;
  bool busy = false, ru = true, verifiedRegistrationHere = false;
  bool resuming = false, profileComplete = false;
  bool passkeyOffered = false, choosePasskey = true;
  Timer? capabilityTimer;
  NativePasskeys? registrationKeys;
  // The saved handle is part of the credential derivation on a resumed profile.
  String get setupUsername =>
      draft?['username'] as String? ?? accountUsername(username.text)!;
  Map? get passkeyDraft => draft?['passkeyRegistration'] as Map?;
  bool get withPasskey =>
      passkeyDraft != null ||
      (step == 0 && draft == null && passkeyOffered && choosePasskey);
  void probePasskeys() {
    capabilityTimer?.cancel();
    final base = httpsServerOrigin(endpoint.text);
    if (passkeyOffered) {
      setState(() {
        passkeyOffered = false;
        remembered = false;
      });
    }
    registrationKeys = null;
    if (base == null || resuming || step != 0 || draft != null) return;
    capabilityTimer = Timer(const Duration(milliseconds: 200), () async {
      final keys = keysFor(base);
      final available = await keys.signupAvailable;
      if (mounted && !busy && identical(keys, registrationKeys) && step == 0) {
        setState(() {
          passkeyOffered = available;
          if (password.text.isNotEmpty) choosePasskey = false;
        });
      }
    });
  }

  NativePasskeys keysFor(Uri base) {
    final current = registrationKeys;
    if (current != null && current.endpoint == base) return current;
    http ??= nativeHttpClient();
    return registrationKeys = NativePasskeys(
      base,
      bindLoginRequest(http!, base),
      () {
        if (!mounted || httpsServerOrigin(endpoint.text) != base) {
          throw StateError('Setup closed');
        }
      },
    );
  }

  bool get needsAccountPassword =>
      passkeyDraft == null &&
      !(verifiedRegistrationHere && !legacy) &&
      !(resuming && !legacy) &&
      !profileComplete &&
      draft?['session'] == null;
  _SignupPage signupPage = _SignupPage.profile;
  // Only collect a fresh Android registration in stages. A saved draft owns
  // its fields and retry actions, even when it is still at "register".
  bool get staged =>
      step == 0 &&
      draft == null &&
      !resuming &&
      Theme.of(context).platform == TargetPlatform.android;

  bool get androidSignIn =>
      step == 2 &&
      !resuming &&
      !verifiedRegistrationHere &&
      draft == null &&
      Theme.of(context).platform == TargetPlatform.android;

  int step = 0; // register, email verification, login
  String tr(String a, String b) => ru ? a : b;

  @override
  void initState() {
    super.initState();
    ru = widget.russian;
    final configured =
        Platform.environment['SECUREMESH_API_ORIGIN'] ?? widget.defaultServer;
    endpoint.text = httpsServerOrigin(configured)?.origin ?? '';
    editingServer = endpoint.text.isEmpty;
    if (widget.signIn) step = 2;
    if (widget.resumePath == null) {
      endpoint.addListener(probePasskeys);
      probePasskeys();
    }
    if (widget.resumePath != null) {
      busy = true;
      resuming = true;
      step = 2;
      unawaited(loadResume());
    }
  }

  @override
  void dispose() {
    capabilityTimer?.cancel();
    endpoint.removeListener(probePasskeys);
    for (final c in [
      endpoint,
      username,
      displayName,
      email,
      password,
      localPassword,
      verification,
    ]) {
      c.dispose();
    }
    http?.close(force: true);
    store?.dispose();
    super.dispose();
  }

  Future<void> loadResume() async {
    try {
      await initializeNativeBridge();
      storePath = widget.resumePath!;
      localPassword.text = widget.resumePassphrase!;
      if (!File(storePath!).existsSync()) throw StateError('DRAFT_MISSING');
      final opened = await NativeClient.open(
        path: storePath!,
        passphrase: localPassword.text,
      );
      if (!mounted) {
        opened.dispose();
        return;
      }
      store = opened;
      http ??= nativeHttpClient();
      setup = AccountSetup(store: opened, http: http!);
      final state = await setup!.state();
      draft = state['draft'] as Map<String, dynamic>?;
      if (draft == null) throw StateError('DRAFT_MISSING');
      final version = draft!['credentialVersion'] ?? 1;
      if (version != 1 && version != 2) {
        throw StateError('Unsupported credential version');
      }
      legacy = version == 1;
      if (!legacy && passkeyDraft == null) {
        password.text = widget.resumePassphrase!;
      }
      endpoint.text = draft!['endpoint'] as String;
      username.text = draft!['username'] as String;
      identity = draft!['deviceId'] as String;
      verifiedRegistrationHere = draft!['registeredHere'] == true;
      if (passkeyDraft case final registration?) {
        email.text = registration['email'] as String;
        displayName.text = registration['displayName'] as String;
        remembered = true;
        step = switch (registration['stage']) {
          'register' => 0,
          'verify' => 1,
          _ => 2,
        };
      }
    } catch (_) {
      store?.dispose();
      store = null;
      setup = null;
      error = (
        ru: 'Не удалось открыть незавершённый вход. Вернитесь назад и откройте исходный файл с его паролем хранилища.',
        en: 'Could not open the interrupted sign-in. Go back and unlock the original file with its store passphrase.',
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> passkeyStage(String stage) async {
    await setup!.command('onboarding_passkey_stage', {'stage': stage});
    draft = (await setup!.state())['draft'] as Map<String, dynamic>;
  }

  Future<void> sendRegistration(Uri base) async {
    await meshHttp(
      http!,
      base,
      passkeyDraft == null ? '/v2/auth/register' : '/v2/auth/passkeys/register',
      notFoundCode: 'REGISTRATION_V2_UNAVAILABLE',
      data: {
        'username': setupUsername,
        'email': email.text.trim(),
        'displayName': displayName.text.trim(),
        if (passkeyDraft != null) 'bootstrapOnly': true,
        if (passkeyDraft != null)
          'credential': passkeyDraft!['credential']
        else
          ...await accountCredentialFields(
            version: 2,
            endpoint: base,
            username: setupUsername,
            password: password.text,
          ),
      },
    );
  }

  bool resendRequested = false;

  Future<void> resendVerification({bool registerAgain = false}) async {
    if (busy || step != 1) return;
    setState(() {
      busy = true;
      error = null;
      resendRequested = false;
    });
    try {
      final base = httpsServerOrigin(endpoint.text);
      if (base == null) throw ApiFailure(400, 'TLS_REQUIRED');
      http ??= nativeHttpClient();
      if (registerAgain) {
        await sendRegistration(base);
      } else {
        await meshHttp(
          http!,
          base,
          '/v2/auth/resend-verification',
          data: {
            'username': setupUsername,
            if (passkeyDraft != null)
              'credential': passkeyDraft!['credential']
            else
              ...await accountCredentialFields(
                version: 2,
                endpoint: base,
                username: setupUsername,
                password: password.text,
              ),
          },
        );
      }
      if (mounted) setState(() => resendRequested = true);
    } catch (_) {
      if (mounted) {
        setState(() {
          error = (
            ru: 'Не удалось запросить письмо. Проверьте соединение и повторите.',
            en: 'Could not request a new email. Check the connection and try again.',
          );
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> openAccountRecovery() async {
    final base = httpsServerOrigin(endpoint.text);
    if (base == null) {
      setState(() {
        editingServer = true;
        error = (
          ru: 'Укажите HTTPS-адрес сервера аккаунта.',
          en: 'Enter your account’s HTTPS server address.',
        );
      });
      return;
    }
    http ??= nativeHttpClient();
    final name = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => AccountRecoveryPage(
          endpoint: base,
          request: bindLoginRequest(http!, base),
          russian: ru,
          initialUsername: username.text,
        ),
      ),
    );
    if (!mounted || name == null) return;
    setState(() {
      username.text = name;
      password.clear();
      revealed.clear();
      error = null;
    });
  }

  List<int> _bootstrapBytes() {
    final random = Random.secure();
    return List.generate(32, (_) => random.nextInt(256));
  }

  Future<void> prepareStore(
    Uri base,
    String localKey, {
    bool passkey = false,
  }) async {
    if (!profileComplete && setup == null) {
      if (identity == null) {
        final directory = await localProfileDirectory();
        await directory.create(recursive: true);
        identity = newUuid();
        storePath = '${directory.path}/$identity.db';
      }
      store = await NativeClient.open(path: storePath!, passphrase: localKey);
      http ??= nativeHttpClient();
      final prepared = AccountSetup(store: store!, http: http!);
      try {
        await prepared.prepare(
          device: identity!,
          endpoint: base,
          username: setupUsername,
          registeredHere: verifiedRegistrationHere,
          credentialVersion: legacy ? 1 : 2,
          passkeyRegistration: passkey
              ? {
                  'credential': base64.encode(_bootstrapBytes()),
                  'email': email.text.trim(),
                  'displayName': displayName.text.trim(),
                }
              : null,
        );
      } catch (_) {
        // No login was sent. A rejected initializer must not trap the
        // corrected form on an uninitialized database connection.
        store?.dispose();
        store = null;
        setup = null;
        identity = null;
        storePath = null;
        rethrow;
      }
      setup = prepared;
      draft = (await setup!.state())['draft'] as Map<String, dynamic>;
    }
  }

  Future<void> submit() async {
    if (busy ||
        (step == 0 && !remembered) ||
        (staged && signupPage != _SignupPage.security) ||
        !form.currentState!.validate()) {
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final base = httpsServerOrigin(endpoint.text);
      if (base == null) {
        throw ApiFailure(400, 'TLS_REQUIRED');
      }
      http ??= nativeHttpClient();
      if (step == 0) {
        await initializeNativeBridge();
        if (withPasskey) {
          if (!await keysFor(base).signupAvailable) {
            throw ApiFailure(400, 'PASSKEY_UNAVAILABLE');
          }
          await prepareStore(base, localPassword.text, passkey: true);
        }
        final attempt = passkeyDraft == null
            ? null
            : await setup!.command('onboarding_passkey_register_attempt', {
                'email': email.text.trim(),
                'displayName': displayName.text.trim(),
              });
        try {
          await sendRegistration(base);
        } on ApiFailure catch (failure) {
          if (attempt?['priorUncertain'] == false &&
              failure.status == 400 &&
              failure.code == 'INVALID_REGISTRATION') {
            await setup!.command('onboarding_passkey_register_rejected');
          }
          rethrow;
        }
        if (passkeyDraft != null) await passkeyStage('verify');
        if (mounted) {
          setState(() {
            step = 1;
            resendRequested = false;
            editingServer = false;
          });
        }
        return;
      }
      if (step == 1) {
        if (passkeyDraft != null) await passkeyStage('verifying');
        try {
          await meshHttp(
            http!,
            base,
            '/v1/auth/verify-email',
            data: {'token': verification.text.trim()},
          );
        } on ApiFailure catch (failure) {
          if (passkeyDraft != null && failure.code == 'INVALID_TOKEN') {
            await passkeyStage('verify');
          }
          rethrow;
        }
        if (passkeyDraft != null) await passkeyStage('enroll');
        verification.clear();
        verifiedRegistrationHere = true;
        if (mounted) setState(() => step = 2);
      }
      final localKey = legacy || passkeyDraft != null
          ? localPassword.text
          : password.text;
      await initializeNativeBridge();
      await prepareStore(base, localKey);
      if (!profileComplete) {
        await setup!.finish(
          password: passkeyDraft == null ? password.text : null,
          passkeys: passkeyDraft != null ? keysFor(base) : null,
        );
      }
      profileComplete = true;
      store?.dispose();
      store = null;
      setup = null;
      await widget.onReady(storePath!, localKey);
      password.clear();
      localPassword.clear();
      if (mounted) Navigator.of(context).pop();
    } catch (failure) {
      if (setup != null) {
        try {
          final state = await setup!.state();
          draft = state['draft'] as Map<String, dynamic>?;
          if (passkeyDraft?['stage'] == 'verifying') {
            if (failure is ApiFailure && failure.status == 401) {
              await passkeyStage('verify');
              step = 1;
            } else {
              step = 2;
            }
          }
          if (passkeyDraft == null &&
              failure is ApiFailure &&
              const {400, 401, 403}.contains(failure.status) &&
              draft?['loginUncertain'] == false &&
              draft?['session'] == null) {
            // Only a conclusive rejection with no earlier ambiguous login may
            // release the unused draft. Never discard a potentially live key.
            store?.dispose();
            store = null;
            setup = null;
            identity = null;
            storePath = null;
            draft = null;
            resuming = false;
          }
        } catch (_) {
          // An unreadable journal keeps its identity/path; it cannot authorize
          // a fresh device as an implicit recovery action.
        }
      }
      if (mounted) {
        setState(() {
          error =
              step == 0 &&
                  failure is ApiFailure &&
                  failure.status == 404 &&
                  failure.code == 'REGISTRATION_V2_UNAVAILABLE'
              ? (
                  ru: 'Сервер несовместим с этой версией приложения. Для регистрации укажите сервер с поддержкой SecureMesh API v2.',
                  en: 'This server is incompatible with this app version. To create an account, use a server that supports SecureMesh API v2.',
                )
              : failure is ApiFailure &&
                    failure.code == 'DEVICE_REFRESH_UNAVAILABLE'
              ? (
                  ru: 'Для безопасного входа требуется обновление сервера.',
                  en: 'The server needs an update before you can sign in securely.',
                )
              : failure is ApiFailure &&
                    failure.code == 'DEVICE_CHALLENGE_MISMATCH'
              ? (
                  ru: 'Сервер вернул неподходящий запрос подписи. Проверьте адрес сервера; вход не выполнен.',
                  en: 'The server returned an invalid signing challenge. Check the server address; sign-in was stopped.',
                )
              : passkeyDraft != null &&
                    step == 0 &&
                    failure is ApiFailure &&
                    failure.code == 'INVALID_REGISTRATION'
              ? (
                  ru: 'Проверьте адрес почты и имя в профиле.',
                  en: 'Check your email address and profile name.',
                )
              : passkeyDraft != null && step == 2
              ? (
                  ru: 'Настройка ключа доступа не завершена. Профиль сохранён. Проверьте подключение и продолжите с этого устройства.',
                  en: 'Passkey setup is unfinished. Your profile is saved. Check your connection and continue on this device.',
                )
              : failure is ApiFailure &&
                    failure.code == 'ONBOARDING_SESSION_EXPIRED'
              ? (
                  ru: 'Сеанс истёк. Введите пароль аккаунта, чтобы продолжить с теми же ключами устройства.',
                  en: 'The session expired. Enter your account password to continue with the same device keys.',
                )
              : failure is ApiFailure && failure.status == 401
              ? (
                  ru: 'Не удалось войти. Проверьте имя, пароль и подтверждение почты.',
                  en: 'Could not sign in. Check your username, password and email verification.',
                )
              : failure is ApiFailure && failure.code == 'INVALID_TOKEN'
              ? (
                  ru: 'Код недействителен или уже использован. Проверьте письмо.',
                  en: 'The code is invalid or already used. Check your email.',
                )
              : (
                  ru: 'Действие не завершено. Проверьте соединение и данные, затем повторите.',
                  en: 'The action did not complete. Check the connection and your details, then retry.',
                );
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget field(
    TextEditingController controller,
    String label, {
    String? help,
    String? example,
    bool secret = false,
    int min = 1,
    int max = 256,
    TextInputType? keyboard,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextFormField(
      key: ObjectKey(controller),
      controller: controller,
      enabled: !busy,
      readOnly:
          (verifiedRegistrationHere && controller == username) ||
          (draft != null &&
              ([
                    endpoint,
                    username,
                    localPassword,
                    if (passkeyDraft != null &&
                        (passkeyDraft!['stage'] != 'register' ||
                            passkeyDraft!['uncertain'] == true)) ...[
                      email,
                      displayName,
                    ],
                  ].contains(controller) ||
                  (!legacy && controller == password))),
      obscureText: secret && !revealed.contains(controller),
      autocorrect: false,
      enableSuggestions: !secret,
      autofillHints: controller == password
          ? [step == 0 ? AutofillHints.newPassword : AutofillHints.password]
          : controller == username
          ? const [AutofillHints.username]
          : null,
      keyboardType: keyboard,
      onChanged: !staged && !androidSignIn
          ? null
          : (_) {
              if (controller == endpoint) {
                // A different server needs a fresh choice of credentials.
                password.clear();
                localPassword.clear();
                revealed.clear();
              }
              if (remembered && (controller == endpoint || secret)) {
                setState(() => remembered = false);
              }
            },
      textCapitalization: staged && controller == displayName
          ? TextCapitalization.words
          : TextCapitalization.none,
      textInputAction: staged && controller == displayName
          ? TextInputAction.next
          : null,
      decoration: InputDecoration(
        labelText: label,
        floatingLabelBehavior: staged || androidSignIn
            ? FloatingLabelBehavior.always
            : null,
        prefixIcon: (staged || androidSignIn) && controller == username
            ? Icon(
                Icons.alternate_email,
                color: Theme.of(context).colorScheme.primary,
              )
            : null,
        suffixIcon: secret
            ? IconButton(
                tooltip: revealed.contains(controller)
                    ? tr('Скрыть', 'Hide')
                    : tr('Показать', 'Show'),
                icon: Icon(
                  revealed.contains(controller)
                      ? Icons.visibility_off
                      : Icons.visibility,
                ),
                onPressed: () => setState(() {
                  if (!revealed.remove(controller)) revealed.add(controller);
                }),
              )
            : null,
        helperText: help,
        helperMaxLines: 8,
        errorMaxLines: 5,
        hintText: example,
        border: staged || androidSignIn ? null : const OutlineInputBorder(),
      ),
      validator: (v) {
        if (controller == displayName) {
          return peerDisplayName(v) == null
              ? tr(
                  'Введите имя длиной от 1 до 64 символов в одну строку.',
                  'Enter a name of 1–64 characters on one line.',
                )
              : null;
        }
        final length = legacy && controller == password
            ? v?.length
            : v?.characters.length;
        if (v == null ||
            length == null ||
            length < min ||
            length > max ||
            ((controller == password ||
                    controller == localPassword && withPasskey) &&
                !legacy &&
                (utf8.encode(v).length > 4096 || v.contains('\u0000')))) {
          if (controller == password) {
            return tr(
              'Пароль должен содержать от $min до $max символов.',
              'Password must contain $min–$max characters.',
            );
          }
          return tr(
            'Введите от $min до $max символов.',
            'Enter $min–$max characters.',
          );
        }
        if (controller == localPassword && !withPasskey && v == password.text) {
          return tr(
            'Выберите отдельный пароль хранилища.',
            'Choose a separate local passphrase.',
          );
        }
        if (controller == endpoint) {
          if (httpsServerOrigin(v) == null) {
            return tr(
              'Укажите HTTPS-адрес сервера без пути, например https://chat.example.org.',
              'Enter the HTTPS server address without a path, for example https://chat.example.org.',
            );
          }
        }
        if (controller == email &&
            !RegExp(r'^[^@\s<>]+@[^@\s<>]+$').hasMatch(v.trim())) {
          return tr(
            'Введите адрес почты, например name@example.org.',
            'Enter an email address, such as name@example.org.',
          );
        }
        if (controller == username && accountUsername(v) == null) {
          return tr(
            'Используйте латинские буквы, цифры и знак подчёркивания.',
            'Use Latin letters, digits and underscores.',
          );
        }
        return null;
      },
    ),
  );

  bool get customServer =>
      Platform.environment.containsKey('SECUREMESH_API_ORIGIN') ||
      httpsServerOrigin(widget.defaultServer)?.origin != endpoint.text;

  Widget serverDetails({bool editable = true}) {
    final details = ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(tr('Сервер аккаунта', 'Account server')),
      subtitle: Text(endpoint.text),
      trailing:
          editable &&
              step != 1 &&
              !verifiedRegistrationHere &&
              !resuming &&
              draft == null
          ? IconButton(
              tooltip: tr('Изменить сервер', 'Change server'),
              icon: const Icon(Icons.edit_outlined),
              onPressed: busy
                  ? null
                  : () => setState(() => editingServer = true),
            )
          : null,
    );
    // Always surface manual overrides and the endpoint of a resumed profile.
    if (customServer || draft != null || resuming) {
      return details;
    }
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      leading: staged || androidSignIn ? const Icon(Icons.tune) : null,
      collapsedIconColor: staged || androidSignIn
          ? Theme.of(context).colorScheme.primary
          : null,
      collapsedTextColor: staged || androidSignIn
          ? Theme.of(context).colorScheme.primary
          : null,
      title: Text(tr('Настройки подключения', 'Connection settings')),
      children: [details],
    );
  }

  List<Widget> serverFields() => [
    if (editingServer &&
        step != 1 &&
        !verifiedRegistrationHere &&
        !resuming &&
        draft == null)
      field(
        endpoint,
        tr('Сервер HTTPS', 'HTTPS server'),
        help: tr(
          'Введите адрес, полученный от организатора или администратора сервера.',
          'Enter the address supplied by your organizer or server administrator.',
        ),
        example: 'https://chat.example.org',
        keyboard: TextInputType.url,
      )
    else if (endpoint.text.isNotEmpty)
      serverDetails(),
  ];

  List<Widget> securityFields() => [
    if (step == 0 && passkeyOffered && draft == null)
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: choosePasskey,
        onChanged: busy
            ? null
            : (value) => setState(() {
                choosePasskey = value;
                revealed.clear();
                password.clear();
                localPassword.clear();
                remembered = false;
              }),
        title: Text(
          tr(
            'Создать аккаунт с ключом доступа',
            'Create account with a passkey',
          ),
        ),
      ),
    if (step == 0 || (step == 2 && needsAccountPassword))
      field(
        withPasskey ? localPassword : password,
        withPasskey
            ? tr('Фраза для открытия переписки', 'Local vault passphrase')
            : tr('Пароль аккаунта', 'Account password'),
        help: withPasskey
            ? tr(
                'Фраза из 16–256 символов открывает переписку на этом устройстве. После подтверждения почты вы создадите ключ доступа для входа в аккаунт.',
                'This 16–256 character phrase opens chats on this device. After verifying your email you will create a passkey for your account.',
              )
            : step == 0
            ? tr(
                'Придумайте уникальный пароль из 16–256 символов и сохраните в менеджере паролей. Он также открывает переписку на этом устройстве.',
                'Choose a unique password of 16–256 characters and save it in your password manager. It also unlocks chats on this device.',
              )
            : androidSignIn && !legacy
            ? null
            : tr(
                'Введите пароль, который указали при регистрации.',
                'Enter the password you chose at registration.',
              ),
        secret: true,
        min: legacy ? 12 : 16,
      ),
    if (step == 0)
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        value: remembered,
        onChanged: busy ? null : (v) => setState(() => remembered = v == true),
        title: Text(
          withPasskey
              ? tr(
                  'Я сохранил фразу для переписки',
                  'I saved my local vault passphrase',
                )
              : tr(
                  'Я запомнил или сохранил пароль',
                  'I remember or have saved my password',
                ),
        ),
      ),
  ];

  List<Widget> submitControls() => [
    if (error != null)
      Semantics(
        liveRegion: true,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Text(
            ru ? error!.ru : error!.en,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      ),
    FilledButton(
      onPressed:
          busy ||
              (step == 0 && !remembered) ||
              (resuming && setup == null && !profileComplete)
          ? null
          : submit,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          busy
              ? tr('Выполняем…', 'Working…')
              : step == 0
              ? tr('Создать аккаунт', 'Create account')
              : step == 1
              ? tr('Подтвердить почту', 'Verify email')
              : profileComplete || draft?['session'] != null
              ? tr('Завершить вход', 'Finish signing in')
              : resuming
              ? tr('Продолжить вход', 'Continue sign-in')
              : tr('Войти', 'Sign in'),
        ),
      ),
    ),
  ];

  Widget switchModeButton() => TextButton(
    onPressed: busy
        ? null
        : () {
            FocusScope.of(context).unfocus();
            setState(() {
              password.clear();
              localPassword.clear();
              revealed.clear();
              remembered = false;
              legacy = false;
              step = step == 0 ? 2 : 0;
              signupPage = _SignupPage.profile;
              if (step == 0) verifiedRegistrationHere = false;
              error = null;
            });
            probePasskeys();
          },
    child: Text(
      step == 0
          ? tr('Уже есть аккаунт', 'I have an account')
          : tr('Создать аккаунт', 'Create account'),
    ),
  );

  void showSignupPage(_SignupPage destination) {
    if (busy || destination == signupPage) return;
    if (destination.index > signupPage.index &&
        !form.currentState!.validate()) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      signupPage = destination;
      revealed.clear();
      error = null;
    });
  }

  Widget signupWizard() {
    final theme = Theme.of(context);
    final first = signupPage == _SignupPage.profile;
    final page = signupPage.index + 1;
    final total = _SignupPage.values.length;
    void back() =>
        showSignupPage(page == total ? _SignupPage.email : _SignupPage.profile);
    final (title, description) = switch (signupPage) {
      _SignupPage.profile => (
        tr('Как вас зовут?', 'What’s your name?'),
        tr(
          'Это имя увидят ваши собеседники. Телефон не нужен.',
          'People you chat with will see this name. No phone number is required.',
        ),
      ),
      _SignupPage.email => (
        tr('Ваша почта', 'Your email'),
        tr(
          'После создания аккаунта мы отправим сюда код подтверждения.',
          'We’ll send a verification code here when you create your account.',
        ),
      ),
      _SignupPage.security => (
        tr('Защитите аккаунт', 'Secure your account'),
        tr(
          'Приватные ключи остаются на ваших устройствах.',
          'Private keys stay on your devices.',
        ),
      ),
    };

    final fields = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          spacing: 5,
          children: [
            for (final segment in _SignupPage.values)
              Expanded(
                child: Container(
                  height: 4,
                  decoration: BoxDecoration(
                    color: segment.index < page
                        ? theme.colorScheme.primary
                        : theme.colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 28),
        Semantics(
          header: true,
          liveRegion: true,
          child: Text(
            title,
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          description,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 32),
        if (first) ...[
          field(
            displayName,
            tr('Имя в профиле', 'Name on profile'),
            example: tr('Алексей Морозов', 'Alex Morgan'),
          ),
          const SizedBox(height: 8),
          field(
            username,
            tr('Имя для поиска', 'Username'),
            help: tr(
              'От 3 до 32 символов. Подойдут латинские буквы, цифры и знак _.',
              'Use 3–32 Latin letters, digits or underscores.',
            ),
            example: 'alex_m',
            min: 3,
            max: 32,
          ),
        ] else if (signupPage == _SignupPage.email)
          field(
            email,
            tr('Электронная почта', 'Email'),
            example: 'alex@example.org',
            max: 254,
            keyboard: TextInputType.emailAddress,
          )
        else
          ...securityFields(),
      ],
    );
    final actions = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (first)
          ...serverFields()
        else if (customServer)
          serverDetails(editable: false),
        const SizedBox(height: 8),
        if (signupPage == _SignupPage.security)
          ...submitControls()
        else
          FilledButton(
            onPressed: () => showSignupPage(
              first ? _SignupPage.email : _SignupPage.security,
            ),
            style: FilledButton.styleFrom(minimumSize: const Size(48, 54)),
            child: Text(tr('Продолжить', 'Continue')),
          ),
        const SizedBox(height: 6),
        switchModeButton(),
      ],
    );
    return PopScope(
      canPop: !busy && first,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !first) back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: first ? null : BackButton(onPressed: busy ? null : back),
          title: Text(
            tr('Шаг $page из $total', 'Step $page of $total'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          actions: [languageButton()],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 488),
              child: Form(
                key: form,
                child: AutofillGroup(
                  child: LayoutBuilder(
                    builder: (context, bounds) => SingleChildScrollView(
                      key: ValueKey(signupPage),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: bounds.maxHeight,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [fields, actions],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget legacyModeButton() => TextButton(
    onPressed: busy
        ? null
        : () => setState(() {
            legacy = !legacy;
            password.clear();
            localPassword.clear();
            revealed.clear();
            error = null;
          }),
    child: Text(
      legacy
          ? tr('Вход с единым паролем', 'Use single-password sign-in')
          : tr('Вход в аккаунт старой версии', 'Sign in to a legacy account'),
    ),
  );

  Widget languageButton() => TextButton(
    onPressed: busy ? null : () => setState(() => ru = !ru),
    child: const Text('RU / EN'),
  );

  @override
  Widget build(BuildContext context) => staged ? signupWizard() : accountForm();

  Widget accountForm() => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(
        title: androidSignIn ? null : Text(tr('Аккаунт', 'Account')),
        actions: [languageButton()],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Form(
                key: form,
                child: AutofillGroup(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        step == 0
                            ? tr('Создать аккаунт', 'Create an account')
                            : step == 1
                            ? tr('Подтвердите почту', 'Verify your email')
                            : resuming || draft != null
                            ? tr('Продолжить вход', 'Continue sign-in')
                            : tr(
                                'Войти на этом устройстве',
                                'Sign in on this device',
                              ),
                        style: Theme.of(context).textTheme.headlineMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        step == 1
                            ? tr(
                                'Для нового аккаунта проверьте почту ${email.text.trim()} и папку «Спам». Код действует 30 минут. Если имя или почта уже использовались, новое письмо при регистрации не придёт. Войдите или восстановите доступ.',
                                'For a new account, check ${email.text.trim()} and your spam folder. The code is valid for 30 minutes. If the username or email was used before, registering again will not send another email. Sign in or recover your account.',
                              )
                            : step == 2
                            ? resuming || draft != null
                                  ? tr(
                                      'Ключи этого устройства сохранены. Для завершения входа нужно соединение с сервером. Старая история с других устройств не переносится.',
                                      'This device’s keys are saved. Connect to the server to finish signing in. History from other devices is not transferred.',
                                    )
                                  : tr(
                                      'Подтвердите вход на доверенном устройстве. История не перенесётся автоматически.',
                                      'Approve the sign-in from a trusted device. Earlier chats will not transfer automatically.',
                                    )
                            : tr(
                                'Телефон не нужен. Приватные ключи остаются на ваших устройствах.',
                                'No phone number is required. Private keys stay on your devices.',
                              ),
                      ),
                      if (step == 2 && !resuming && draft == null)
                        TextButton(
                          onPressed: () => showDialog<void>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: Text(
                                tr('Как вернуть доступ', 'Regain access'),
                              ),
                              content: SingleChildScrollView(
                                child: Text(
                                  tr(
                                    'Почта поможет сменить пароль аккаунта. Для подключения нужен доступ к одному из доверенных устройств. Если у вас есть копия профиля и пароль хранилища, вернитесь на начальный экран и выберите «Как вернуть доступ» → «Посмотреть сохранённую историю». Без ключей прочитать прежние сообщения нельзя.',
                                    'Email can reset your account password. Linking requires a trusted device. If you have a profile backup and its passphrase, return to the welcome screen and select Regain access → View saved history. Earlier messages cannot be read without your keys.',
                                  ),
                                ),
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx),
                                  child: Text(tr('Закрыть', 'Close')),
                                ),
                              ],
                            ),
                          ),
                          child: Text(
                            tr(
                              'Нет доступа к старому устройству?',
                              'Lost access to your old device?',
                            ),
                          ),
                        ),
                      const SizedBox(height: 24),
                      ...serverFields(),
                      if (step != 1)
                        field(
                          username,
                          androidSignIn
                              ? tr('Имя для поиска', 'Username')
                              : tr('Уникальный @username', 'Unique @username'),
                          help: androidSignIn
                              ? null
                              : tr(
                                  'От 3 до 32 символов. Подойдут латинские буквы, цифры и знак _. Регистр не важен.',
                                  'Use 3–32 Latin letters, digits or underscores. Case does not matter.',
                                ),
                          example: 'marina_24',
                          min: 3,
                          max: 32,
                        ),
                      if (step == 0)
                        field(
                          displayName,
                          tr('Имя в профиле', 'Name on profile'),
                          help: tr(
                            'От 1 до 64 символов. Имя может совпадать с чужим.',
                            'Use 1–64 characters. Other people can have the same name.',
                          ),
                        ),
                      if (step == 0)
                        field(
                          email,
                          tr('Электронная почта', 'Email'),
                          help: tr(
                            'Укажите почту, на которую придёт код подтверждения.',
                            'Enter the email address where you will receive your verification code.',
                          ),
                          max: 254,
                          keyboard: TextInputType.emailAddress,
                        ),
                      ...securityFields(),
                      if (step == 1)
                        field(
                          verification,
                          tr('Код из письма', 'Email verification code'),
                          help: tr(
                            'Скопируйте код целиком из письма SecureMesh.',
                            'Paste the entire code from the SecureMesh email.',
                          ),
                          secret: true,
                          max: 128,
                        ),
                      if (step == 2 &&
                          !resuming &&
                          !verifiedRegistrationHere &&
                          draft == null &&
                          (!androidSignIn || legacy))
                        legacyModeButton(),
                      if (step == 2 && legacy && !resuming) ...[
                        Text(
                          tr(
                            'Только для старых аккаунтов: их пароль передаётся серверу по HTTPS. Здесь нельзя вводить единый пароль нового аккаунта.',
                            'For legacy accounts only: the old account password is sent to the server over HTTPS. Never enter a new account’s single password here.',
                          ),
                        ),
                        field(
                          localPassword,
                          tr(
                            'Пароль локального хранилища',
                            'Local store passphrase',
                          ),
                          help: tr(
                            'Придумайте отдельную фразу длиной от 16 до 256 символов. Сохраните её, чтобы открывать переписку на этом устройстве.',
                            'Choose a separate passphrase of 16–256 characters. Keep it to unlock your chats on this device.',
                          ),
                          secret: true,
                          min: 16,
                        ),
                      ],
                      ...submitControls(),
                      if (step == 2 &&
                          !legacy &&
                          !resuming &&
                          !profileComplete &&
                          !verifiedRegistrationHere &&
                          draft == null)
                        TextButton(
                          onPressed: busy ? null : openAccountRecovery,
                          child: Text(
                            tr('Забыли пароль?', 'Forgot account password?'),
                          ),
                        ),
                      if (androidSignIn && !legacy) legacyModeButton(),
                      if (step == 1)
                        TextButton(
                          onPressed: busy ? null : resendVerification,
                          child: Text(
                            tr('Запросить новый код', 'Request a new code'),
                          ),
                        ),
                      if (step == 1)
                        TextButton(
                          onPressed: busy
                              ? null
                              : () {
                                  Navigator.of(context)
                                      .pushReplacement<void, void>(
                                        MaterialPageRoute(
                                          builder: (_) => AccountOnboarding(
                                            signIn: true,
                                            russian: ru,
                                            defaultServer: endpoint.text,
                                            onReady: widget.onReady,
                                          ),
                                        ),
                                      );
                                },
                          child: Text(
                            tr(
                              'Уже есть аккаунт? Войти',
                              'Already registered? Sign in',
                            ),
                          ),
                        ),
                      if (step == 1 && resendRequested)
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => resendVerification(registerAgain: true),
                          child: Text(
                            tr('Зарегистрироваться заново', 'Register again'),
                          ),
                        ),
                      if (step == 1 && resendRequested)
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            tr(
                              'Если регистрация ещё действует, проверьте почту. Новый код можно запросить через пять минут. Если аккаунт был удалён, зарегистрируйтесь заново с указанной почтой.',
                              'If registration is still pending, check your email. You can request a new code after five minutes. If the account was deleted, register again with the email shown above.',
                            ),
                          ),
                        ),
                      if (step != 1 &&
                          draft == null &&
                          !resuming &&
                          !profileComplete)
                        switchModeButton(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
