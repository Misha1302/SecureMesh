import 'account_username.dart';
import 'email_code.dart';

import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'account_credentials.dart';
import 'account_setup.dart';
import 'local_client.dart';
import 'transport.dart';

Future<Map<String, String>> _deriveRecoveryCredential({
  required int version,
  required Uri endpoint,
  required String username,
  required String password,
}) async {
  await initializeNativeBridge();
  return accountCredentialFields(
    version: version,
    endpoint: endpoint,
    username: username,
    password: password,
  );
}

class AccountRecoveryPage extends StatefulWidget {
  const AccountRecoveryPage({
    super.key,
    required this.endpoint,
    required this.request,
    required this.russian,
    required this.initialUsername,
    this.credentialVersion = 2,
    this.fixedUsername = false,
    this.derive = _deriveRecoveryCredential,
  });

  final Uri endpoint;
  final DeviceLoginRequest request;
  final bool russian;
  final String initialUsername;
  final int credentialVersion;
  final bool fixedUsername;
  final CredentialDerivation derive;

  @override
  State<AccountRecoveryPage> createState() => _AccountRecoveryPageState();
}

class _AccountRecoveryPageState extends State<AccountRecoveryPage> {
  final identityForm = GlobalKey<FormState>();
  final codeForm = GlobalKey<FormState>();
  final nameField = GlobalKey<FormFieldState<String>>();
  late final username = TextEditingController(text: widget.initialUsername);
  final email = TextEditingController();
  final code = TextEditingController();
  final password = TextEditingController();
  final confirmation = TextEditingController();
  final cooldown = EmailCooldown();
  String? account, error, lastEmail;
  bool get waiting =>
      cooldown.value > 0 && lastEmail == email.text.trim().toLowerCase();
  bool get editingCode => account != null && !completed && !resetUnconfirmed;
  bool busy = false, requestedEmail = false, completed = false;
  bool resetUnconfirmed = false;

  String tr(String ru, String en) => widget.russian ? ru : en;

  @override
  void dispose() {
    cooldown.dispose();
    for (final field in [username, email, code, password, confirmation]) {
      field.dispose();
    }
    super.dispose();
  }

  String? get normalizedUsername =>
      accountUsername(username.text, allowAt: true);

  Future<void> begin({required bool sendEmail}) async {
    if (busy || (sendEmail && waiting)) return;
    final valid = sendEmail
        ? identityForm.currentState!.validate()
        : nameField.currentState!.validate();
    if (!valid) return;
    final name = normalizedUsername;
    if (!sendEmail) {
      setState(() {
        account = name;
        error = null;
      });
      return;
    }
    await run(() async {
      await requestEmail(
        widget.request,
        '/v1/auth/recovery/request',
        active: () => mounted,
        data: {'email': email.text.trim()},
      );
      if (!mounted) return;
      setState(() {
        account = name;
        requestedEmail = true;
        lastEmail = email.text.trim().toLowerCase();
        cooldown.start();
      });
    });
  }

  Future<void> complete() async {
    if (busy || !codeForm.currentState!.validate()) return;
    final name = account!;
    final token = code.text.trim();
    final newPassword = password.text;
    await run(() async {
      final fields = await widget.derive(
        version: widget.credentialVersion,
        endpoint: widget.endpoint,
        username: name,
        password: newPassword,
      );
      try {
        await widget.request(
          '/v${widget.credentialVersion}/auth/recovery/complete',
          data: {'username': name, 'token': token, ...fields},
        );
      } catch (failure) {
        // A proxy error or lost reply can follow an already-committed reset.
        // A definitive client rejection still allows correction and retry.
        if (failure is ApiFailure &&
            failure.status >= 400 &&
            failure.status < 500 &&
            failure.status != 408) {
          rethrow;
        }
        if (!mounted) return;
        setState(() {
          code.clear();
          password.clear();
          confirmation.clear();
          resetUnconfirmed = true;
        });
        return;
      }
      if (!mounted) return;
      setState(() {
        code.clear();
        password.clear();
        confirmation.clear();
        completed = true;
      });
    });
  }

  Future<void> run(Future<void> Function() request) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await request();
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        error =
            failure is ApiFailure && failure.status == 429 && account == null
            ? tr(emailQueueBusy.ru, emailQueueBusy.en)
            : failure is ApiFailure && failure.code == 'INVALID_RECOVERY'
            ? tr(
                'Код или имя аккаунта не подошли. Проверьте их и при необходимости запросите новый код.',
                'The code or username did not match. Check them and request a new code if needed.',
              )
            : tr(
                'Не удалось выполнить запрос. Проверьте подключение и повторите.',
                'Could not complete the request. Check your connection and try again.',
              );
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String? validatePassword(String? value) {
    if (value == null ||
        value.characters.length < 16 ||
        value.characters.length > 256 ||
        utf8.encode(value).length > 4096 ||
        value.contains('\u0000')) {
      return tr(
        'Пароль должен содержать от 16 до 256 символов.',
        'Use 16–256 characters.',
      );
    }
    return null;
  }

  InputDecoration label(String text) => InputDecoration(
    labelText: text,
    border: const OutlineInputBorder(),
    errorMaxLines: 3,
  );

  Widget secret(
    TextEditingController controller,
    String title,
    String? Function(String?) validate, {
    Iterable<String>? autofill,
  }) => TextFormField(
    controller: controller,
    enabled: !busy,
    obscureText: true,
    autocorrect: false,
    enableSuggestions: false,
    textInputAction: controller == confirmation
        ? TextInputAction.done
        : TextInputAction.next,
    onFieldSubmitted: (_) {
      if (controller == confirmation) complete();
    },
    autofillHints: autofill,
    decoration: label(title),
    validator: validate,
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy && !editingCode,
    onPopInvokedWithResult: (popped, _) {
      if (!popped && !busy && editingCode) backToRequest();
    },
    child: Scaffold(
      appBar: AppBar(
        leading: editingCode
            ? BackButton(onPressed: busy ? null : backToRequest)
            : null,
        title: Text(tr('Восстановление', 'Recover account')),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            key: ValueKey((account, completed, resetUnconfirmed)),
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(widget.endpoint.origin),
                  const SizedBox(height: 16),
                  if (resetUnconfirmed) ...[
                    Text(
                      tr(
                        'Подтверждение от сервера не получено. Пароль мог уже измениться. Попробуйте войти с новым паролем. Если он не подойдёт, запросите новый код.',
                        'The server did not confirm the reset. Your password may already have changed. Try the new password. If it does not work, request another code.',
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => Navigator.of(context).pop(account),
                      child: Text(
                        tr('Перейти ко входу', 'Continue to sign-in'),
                      ),
                    ),
                    TextButton(
                      onPressed: busy ? null : backToRequest,
                      child: Text(
                        tr('Запросить другой код', 'Request another code'),
                      ),
                    ),
                  ] else if (completed) ...[
                    Text(
                      tr(
                        'Пароль аккаунта изменён.',
                        'Account password changed.',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      tr(
                        'Чтобы открыть сохранённые чаты, разблокируйте прежний профиль его паролем хранилища. Затем выполните повторный вход с новым паролем аккаунта.',
                        'To open saved chats, unlock the original profile with its store passphrase. Then sign in again with the new account password.',
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => Navigator.of(context).pop(account),
                      child: Text(tr('Вернуться ко входу', 'Back to sign-in')),
                    ),
                  ] else ...[
                    Text(
                      tr(
                        'Код из почты меняет пароль аккаунта. Он не возвращает переписку. Для подключения нового устройства понадобится подтверждение на доверенном устройстве.',
                        'The email code changes your account password. It does not restore chats. Linking a new device requires approval from a trusted device.',
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (widget.credentialVersion == 1)
                      Text(
                        tr(
                          'В этом старом аккаунте новый пароль будет отправлен серверу. Используйте отдельный пароль аккаунта.',
                          'This legacy account sends the new password to the server. Use a separate account password.',
                        ),
                      ),
                    if (account == null) identityFields() else codeFields(),
                  ],
                  if (busy) const LinearProgressIndicator(),
                  if (error != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget identityFields() => Form(
    key: identityForm,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextFormField(
          key: nameField,
          controller: username,
          readOnly: widget.fixedUsername,
          enabled: !busy,
          autocorrect: false,
          textInputAction: TextInputAction.next,
          decoration: label(tr('Имя аккаунта', 'Account username')),
          validator: (_) => normalizedUsername != null
              ? null
              : tr(
                  'Введите от 3 до 32 символов. Подойдут латинские буквы, цифры и знак _.',
                  'Use 3–32 Latin letters, digits or underscores.',
                ),
        ),
        const SizedBox(height: 16),
        TextFormField(
          controller: email,
          enabled: !busy,
          keyboardType: TextInputType.emailAddress,
          autofillHints: const [AutofillHints.email],
          autocorrect: false,
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) => begin(sendEmail: true),
          decoration: label(tr('Почта аккаунта', 'Account email')),
          validator: (value) =>
              value != null &&
                  value.length <= 254 &&
                  RegExp(r'^[^@\s<>]+@[^@\s<>]+$').hasMatch(value.trim())
              ? null
              : tr('Проверьте адрес почты.', 'Check the email address.'),
        ),
        const SizedBox(height: 16),
        ListenableBuilder(
          listenable: Listenable.merge([email, cooldown]),
          builder: (_, _) => FilledButton(
            onPressed: busy || waiting ? null : () => begin(sendEmail: true),
            style: FilledButton.styleFrom(
              disabledForegroundColor: Theme.of(context)
                  .colorScheme
                  .onSurfaceVariant,
            ),
            child: Text(
              waiting
                  ? tr(
                      'Новый запрос через ${cooldown.remaining}',
                      'Request again in ${cooldown.remaining}',
                    )
                  : tr('Отправить код на почту', 'Email me a recovery code'),
            ),
          ),
        ),
        TextButton(
          onPressed: busy ? null : () => begin(sendEmail: false),
          child: Text(tr('У меня уже есть код', 'I already have a code')),
        ),
      ],
    ),
  );

  void backToRequest() {
    FocusScope.of(context).unfocus();
    setState(() {
      account = null;
      requestedEmail = false;
      resetUnconfirmed = false;
      error = null;
      code.clear();
      password.clear();
      confirmation.clear();
    });
  }

  Widget codeFields() => Form(
    key: codeForm,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('@$account'),
        if (requestedEmail) ...[
          Text(
            email.text.trim(),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Text(
            tr(
              'Письмо придёт только на подтверждённый адрес. Проверьте «Спам». Код действует 30 минут.',
              'Only verified addresses can receive a code. Check spam. The code is valid for 30 minutes.',
            ),
          ),
        ],
        const SizedBox(height: 16),
        EmailCodeField(
          controller: code,
          russian: widget.russian,
          enabled: !busy,
          label: tr('Код восстановления', 'Recovery code'),
          onChanged: () {
            if (error != null) setState(() => error = null);
          },
        ),
        const SizedBox(height: 16),
        secret(
          password,
          tr('Новый пароль аккаунта', 'New account password'),
          validatePassword,
          autofill: const [AutofillHints.newPassword],
        ),
        const SizedBox(height: 16),
        secret(
          confirmation,
          tr('Повторите новый пароль', 'Confirm new password'),
          (value) => value == password.text
              ? null
              : tr('Пароли не совпадают.', 'The passwords do not match.'),
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: busy ? null : complete,
          child: Text(tr('Изменить пароль', 'Change account password')),
        ),
        TextButton(
          onPressed: busy ? null : backToRequest,
          child: Text(tr('Вернуться к запросу кода', 'Back to code request')),
        ),
      ],
    ),
  );
}
