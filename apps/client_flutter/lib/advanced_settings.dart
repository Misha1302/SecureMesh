import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'delivery_diagnostics.dart';
import 'nearby_support.dart';
import 'official_help.dart';
import 'support_channel.dart';

/// Contents of the "Advanced" settings section. Kept apart from the client
/// state so the section can be checked through the real settings hierarchy.
class AdvancedSettingsContent extends StatelessWidget {
  const AdvancedSettingsContent({
    super.key,
    required this.russian,
    this.diagnostics,
    this.showLabRemoval = false,
    this.onRemoveLabAccount,
  });

  final bool russian;
  final DeliveryDiagnostics? diagnostics;
  final bool showLabRemoval;
  final VoidCallback? onRemoveLabAccount;

  String _tr(String ru, String en) => russian ? ru : en;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (Platform.isAndroid) NearbySupport(russian: russian),
      OfficialHelp(russian: russian),
      SupportChannelTile(russian: russian, diagnostics: diagnostics),
      if (diagnostics?.lastFailure case final events? when events.isNotEmpty)
        ExpansionTile(
          leading: const Icon(Icons.info_outline),
          title: Text(_tr('Последняя ошибка доставки', 'Last delivery failure')),
          subtitle: Text(
            _tr(
              'Локальный журнал до блокировки профиля',
              'Local history until profile lock',
            ),
          ),
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: SelectableText(events.join('\n')),
            ),
          ],
        ),
      ListTile(
        title: const Text('SecureMesh'),
        subtitle: Text(
          _tr(
            'Экспериментальная версия. Независимый аудит безопасности ещё не завершён.',
            'Experimental release. The independent security audit is pending.',
          ),
        ),
      ),
      ListTile(
        leading: const Icon(Icons.description_outlined),
        title: Text(_tr('Лицензии', 'Licenses')),
        onTap: () => showLicensePage(
          context: context,
          applicationName: 'SecureMesh',
        ),
      ),
      if (showLabRemoval && onRemoveLabAccount != null)
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: Text(_tr('Удалить тестовый аккаунт', 'Delete lab account')),
          onTap: onRemoveLabAccount,
        ),
    ],
  );
}
