import 'package:material_ui/material_ui.dart';

import 'session.dart';
import 'transport.dart';

Future<String?> askPasskeyName(BuildContext context, {required bool russian}) {
  final fallback = russian ? 'Мой ключ доступа' : 'My passkey';
  var value = '';
  return showDialog<String>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(russian ? 'Название ключа' : 'Passkey name'),
      content: TextField(
        autofocus: true,
        maxLength: 64,
        decoration: InputDecoration(hintText: fallback),
        onChanged: (text) => value = text.trim(),
        onSubmitted: (_) =>
            Navigator.pop(dialog, value.isEmpty ? fallback : value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: Text(russian ? 'Отмена' : 'Cancel'),
        ),
        TextButton(
          onPressed: () =>
              Navigator.pop(dialog, value.isEmpty ? fallback : value),
          child: Text(russian ? 'Продолжить' : 'Continue'),
        ),
      ],
    ),
  );
}

class AccountPasskeyList extends StatefulWidget {
  const AccountPasskeyList({
    super.key,
    required this.session,
    required this.russian,
    required this.reauthenticate,
  });

  final AccountSession session;
  final bool russian;
  final Future<bool> Function() reauthenticate;

  @override
  State<AccountPasskeyList> createState() => _AccountPasskeyListState();
}

class _AccountPasskeyListState extends State<AccountPasskeyList> {
  List<({String id, String name, DateTime created})> keys = [];
  String? confirming;
  bool busy = false, failed = false;
  String tr(String ru, String en) => widget.russian ? ru : en;

  Future<void> refresh({String? revoke}) async {
    if (busy) return;
    setState(() {
      busy = true;
      failed = false;
      confirming = null;
    });
    final owner = widget.session;
    try {
      if (revoke != null) {
        final path = '/v2/auth/passkeys/${Uri.encodeComponent(revoke)}';
        try {
          await owner.request(path, method: 'DELETE');
        } on ApiFailure catch (error) {
          if (error.code != 'REAUTHENTICATION_REQUIRED') rethrow;
          if (!mounted || !await widget.reauthenticate() || !mounted) return;
          await owner.request(path, method: 'DELETE');
        }
      }
      if (!mounted) return;
      final response = await owner.request('/v2/auth/passkeys');
      final rows = [
        for (final item in response['passkeys'] as List)
          (
            id: item['id'] as String,
            name: item['name'] as String,
            created: DateTime.parse(item['createdAt'] as String).toLocal(),
          ),
      ];
      if (mounted) setState(() => keys = rows);
    } catch (_) {
      if (mounted) {
        setState(() {
          keys = [];
          failed = true;
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: Text(tr('Управление ключами доступа', 'Manage passkeys')),
    onExpansionChanged: (expanded) {
      if (expanded) refresh();
      if (!expanded) setState(() => confirming = null);
    },
    children: [
      if (busy) const LinearProgressIndicator(),
      if (failed)
        ListTile(
          title: Text(
            tr(
              'Не удалось проверить список ключей.',
              'Could not check your passkeys.',
            ),
          ),
          trailing: TextButton(
            onPressed: refresh,
            child: Text(tr('Повторить', 'Retry')),
          ),
        )
      else if (!busy && keys.isEmpty)
        ListTile(
          title: Text(tr('Сохранённых ключей нет.', 'No saved passkeys.')),
        )
      else
        for (final key in keys)
          ListTile(
            title: Text(key.name),
            subtitle: Text(
              confirming == key.id
                  ? tr(
                      'Ключ перестанет работать для входа. Связанные с ним сеансы завершатся.',
                      'This passkey will stop working and its sessions will end.',
                    )
                  : MaterialLocalizations.of(context)
                        .formatMediumDate(key.created),
            ),
            trailing: confirming == key.id
                ? Wrap(
                    children: [
                      IconButton(
                        tooltip: tr('Отмена', 'Cancel'),
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() => confirming = null),
                      ),
                      IconButton(
                        tooltip: tr('Подтвердить отзыв', 'Confirm revocation'),
                        icon: const Icon(Icons.check),
                        onPressed: () => refresh(revoke: key.id),
                      ),
                    ],
                  )
                : IconButton(
                    tooltip: tr('Отозвать ключ', 'Revoke passkey'),
                    icon: const Icon(Icons.delete_outline),
                    onPressed: busy
                        ? null
                        : () => setState(() => confirming = key.id),
                  ),
          ),
    ],
  );
}
