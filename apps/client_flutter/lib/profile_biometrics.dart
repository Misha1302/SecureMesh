import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'desktop_profile_keyring.dart';

const profileBiometrics = MethodChannel('securemesh/profile_biometrics');

enum BiometricAction { enable, unlock, forget }

class ProfileBiometricActions extends StatefulWidget {
  const ProfileBiometricActions({
    super.key,
    required this.path,
    required this.disabled,
    this.desktopKeyring = false,
    required this.russian,
    required this.perform,
  });

  final TextEditingController path;
  final bool disabled, russian, desktopKeyring;
  final Future<void> Function(BiometricAction) perform;

  @override
  State<ProfileBiometricActions> createState() =>
      _ProfileBiometricActionsState();
}

class _ProfileBiometricActionsState extends State<ProfileBiometricActions>
    with WidgetsBindingObserver {
  Timer? debounce;
  int request = 0;
  String status = 'unavailable';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.path.addListener(reload);
    reload();
  }

  @override
  void dispose() {
    debounce?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    widget.path.removeListener(reload);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) reload();
  }

  void reload() {
    final epoch = ++request;
    final path = widget.path.text.trim();
    debounce?.cancel();
    if (status != 'unavailable') setState(() => status = 'unavailable');
    if (path.isEmpty) return;
    debounce = Timer(const Duration(milliseconds: 200), () async {
      String? value;
      try {
        value = widget.desktopKeyring
            ? await DesktopProfileKeyring.status(path)
            : await profileBiometrics.invokeMethod<String>('status', {
                'path': path,
              });
      } on PlatformException {
        value = null;
      } on MissingPluginException {
        value = null;
      }
      if (mounted && epoch == request) {
        setState(() => status = value ?? 'unavailable');
      }
    });
  }

  Future<void> run(BiometricAction action) async {
    await widget.perform(action);
    if (mounted) reload();
  }

  @override
  Widget build(BuildContext context) {
    final recovery = status == 'recovery';
    if (status == 'hardwareUnavailable') {
      return Text(
        widget.russian
            ? 'Это устройство не поддерживает защищённую биометрическую разблокировку. Откройте профиль его паролем.'
            : 'This device cannot protect biometric unlock. Open the profile with its passphrase.',
      );
    }
    if (!recovery && status != 'enrolled' && status != 'available') {
      return const SizedBox.shrink();
    }
    final enrolled = status == 'enrolled';
    return Column(
      children: [
        if (widget.desktopKeyring && !enrolled)
          Text(
            widget.russian
                ? 'Пароль профиля будет сохранён в системной связке ключей. В открытом сеансе рабочего стола он может быть доступен другим приложениям.'
                : 'Your profile passphrase will be saved in the system keyring. Other apps in your unlocked desktop session may have access.',
          ),
        if (!widget.desktopKeyring && status == 'available')
          Text(
            widget.russian
                ? 'Для включения биометрии введите пароль этого профиля.'
                : 'Enter this profile’s passphrase to enable biometric unlock.',
          ),
        if (recovery)
          Text(
            widget.russian
                ? 'Биометрический вход недоступен. Откройте профиль паролем хранилища.'
                : 'Biometric unlock is unavailable. Open your profile with its store passphrase.',
          )
        else
          OutlinedButton.icon(
            onPressed: widget.disabled
                ? null
                : () => run(
                    enrolled ? BiometricAction.unlock : BiometricAction.enable,
                  ),
            icon: Icon(widget.desktopKeyring ? Icons.key : Icons.fingerprint),
            label: Text(
              widget.desktopKeyring
                  ? (enrolled
                        ? (widget.russian
                              ? 'Открыть связкой ключей'
                              : 'Unlock with keyring')
                        : (widget.russian
                              ? 'Сохранить пароль в связке ключей'
                              : 'Save passphrase in keyring'))
                  : enrolled
                  ? (widget.russian
                        ? 'Открыть с биометрией'
                        : 'Unlock with biometrics')
                  : (widget.russian
                        ? 'Включить биометрию для этого профиля'
                        : 'Enable biometrics for this profile'),
            ),
          ),
        if (enrolled || recovery)
          TextButton(
            onPressed: widget.disabled
                ? null
                : () => run(BiometricAction.forget),
            child: Text(
              widget.desktopKeyring
                  ? (widget.russian
                        ? 'Удалить пароль из связки ключей'
                        : 'Remove passphrase from keyring')
                  : widget.russian
                  ? 'Отключить вход с биометрией'
                  : 'Forget biometric unlock',
            ),
          ),
      ],
    );
  }
}
