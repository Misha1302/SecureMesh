import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class AccountRemovalDialog extends StatefulWidget {
  const AccountRemovalDialog({
    super.key,
    required this.russian,
    required this.remove,
    this.removeWithPasskey,
    this.passkeyAvailable,
    this.removalReceipt,
  });
  final Future<void> Function()? removeWithPasskey;
  final Future<bool>? passkeyAvailable, removalReceipt;
  final bool russian;
  final Future<void> Function(String password) remove;
  @override
  State<AccountRemovalDialog> createState() => _AccountRemovalDialogState();
}

class _AccountRemovalDialogState extends State<AccountRemovalDialog> {
  final password = TextEditingController();
  bool usePasskey = false, passkeyPresent = false, alreadyRemoved = false;
  bool get needPassword => !usePasskey && !alreadyRemoved;
  @override
  void initState() {
    super.initState();
    widget.removalReceipt?.then((removed) {
      if (!mounted || !removed || working) return;
      setState(() {
        alreadyRemoved = true;
        accepted = false;
        password.clear();
      });
    });
    widget.passkeyAvailable?.then((available) {
      if (!mounted || !available) return;
      setState(() {
        passkeyPresent = true;
        if (!working && !accepted && password.text.isEmpty) usePasskey = true;
      });
    });
  }

  bool visible = false;
  bool accepted = false, working = false, failed = false;
  String tr(String ru, String en) => widget.russian ? ru : en;
  @override
  void dispose() {
    password.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (working || !accepted || (needPassword && password.text.isEmpty)) return;
    setState(() {
      working = true;
      failed = false;
    });
    try {
      if (alreadyRemoved) {
        Navigator.pop(context, true);
        return;
      }
      if (usePasskey) {
        await widget.removeWithPasskey!();
      } else {
        await widget.remove(password.text);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          working = false;
          failed =
              !(error is PlatformException &&
                  error.code == 'PASSKEY_CANCELLED');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !working,
    child: AlertDialog(
      title: Text(tr('Удалить тестовый аккаунт?', 'Delete lab account?')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!alreadyRemoved)
              Text(
                tr(
                  'Сервер удалит аккаунт, устройства, контакты, ваши каналы и загруженные вложения. С этого устройства будет удалён открытый локальный профиль. Собеседники сохранят историю сообщений. Резервные копии, экспортированные файлы и копии на других устройствах сохраняются.',
                  'The server will remove your account, devices, contacts, channels and uploaded attachments. This device will erase the open local profile. Peers keep their message history. Backups, exported files and copies on other devices remain.',
                ),
              ),
            if (alreadyRemoved)
              Text(
                tr(
                  'Сервер подтвердил удаление аккаунта. Подтвердите удаление оставшегося профиля с этого устройства.',
                  'The server confirmed account deletion. Confirm to erase the remaining profile on this device.',
                ),
              ),
            if (!alreadyRemoved && passkeyPresent) ...[
              Text(
                usePasskey
                    ? tr(
                        'Подтвердите удаление ключом доступа.',
                        'Confirm deletion with your passkey.',
                      )
                    : tr(
                        'Подтвердите удаление паролем аккаунта.',
                        'Confirm deletion with your account password.',
                      ),
              ),
              TextButton(
                onPressed: working
                    ? null
                    : () => setState(() {
                        password.clear();
                        failed = false;
                        usePasskey = !usePasskey;
                      }),
                child: Text(
                  usePasskey
                      ? tr('Использовать пароль', 'Use account password')
                      : tr('Использовать ключ доступа', 'Use passkey'),
                ),
              ),
            ],
            if (needPassword)
              TextField(
                controller: password,
                obscureText: !visible,
                enableSuggestions: false,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: tr('Пароль аккаунта', 'Account password'),
                  suffixIcon: IconButton(
                    tooltip: visible
                        ? tr('Скрыть пароль', 'Hide password')
                        : tr('Показать пароль', 'Show password'),
                    onPressed: working
                        ? null
                        : () => setState(() => visible = !visible),
                    icon: Icon(
                      visible
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                    ),
                  ),
                ),
                onChanged: (_) => setState(() {}),
              ),
            CheckboxListTile(
              value: accepted,
              title: Text(
                tr('Подтверждаю удаление', 'Confirm permanent removal'),
              ),
              onChanged: working
                  ? null
                  : (v) => setState(() => accepted = v ?? false),
            ),
            if (failed)
              Text(
                tr(
                  'Удаление не подтверждено. Проверьте подключение и повторите попытку.',
                  'Removal was not confirmed. Check the connection and try again.',
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: working ? null : () => Navigator.pop(context, false),
          child: Text(tr('Отмена', 'Cancel')),
        ),
        FilledButton(
          onPressed:
              working || !accepted || (needPassword && password.text.isEmpty)
              ? null
              : submit,
          child: Text(
            alreadyRemoved
                ? tr('Удалить локальный профиль', 'Erase local profile')
                : tr('Удалить аккаунт', 'Delete account'),
          ),
        ),
      ],
    ),
  );
}
