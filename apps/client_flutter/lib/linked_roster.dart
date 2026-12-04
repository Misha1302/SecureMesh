import 'package:material_ui/material_ui.dart';

import 'device_tile.dart';
import 'display_name.dart';
import 'identity_comparison.dart';
import 'transport.dart' show ApiFailure, uuidBytes;

typedef RosterTranslate = String Function(String, String);

String? rosterFailureText(Object failure, RosterTranslate tr) {
  final code = switch (failure) {
    StateError() => failure.message,
    ApiFailure() => failure.code,
    _ => null,
  };
  return switch (code) {
    'DEVICE_KEY_MISMATCH' || 'ACTIVATED_ENROLLMENT_REQUIRED' => tr(
      'Данные выбранного устройства не совпали с подтверждением. Проверьте устройство перед повторной попыткой.',
      'The selected device does not match its approval. Verify the device before trying again.',
    ),
    'ONLY_ONE_EXTRA_DEVICE_SUPPORTED' => tr(
      'В этом чате уже есть дополнительное устройство.',
      'This chat already has an additional device.',
    ),
    'DIFFERENT_PENDING_TRANSITION' => tr(
      'Состав чата обновляется. После синхронизации выберите устройство ещё раз.',
      'Chat membership is updating. Once sync finishes, select the device again.',
    ),
    _ => null,
  };
}

String rosterDeviceLabel(Map device, RosterTranslate tr) =>
    peerDisplayName(device['name']) ??
    devicePlatform(device['clientOs']).$1 ??
    tr('Устройство аккаунта', 'Account device');

Future<({Map device, String? enrollment})?> chooseRosterDevice(
  BuildContext context, {
  required List devices,
  required Set<String> members,
  required String own,
  required bool adding,
  required RosterTranslate tr,
}) async {
  final eligible = devices.whereType<Map>().where((d) {
    final id = d['id'];
    if (id is! String || id == own) return false;
    if (!adding) return d['revoked'] == true && members.contains(id);
    return d['revoked'] == false &&
        d['trustState'] == 'DEVICE_TRUSTED' &&
        !members.contains(id) &&
        (!d.containsKey('rosterEnrollmentId') ||
            d['rosterEnrollmentId'] is String);
  }).toList();
  final labels = <String>{};
  final repeatedLabels = <String>{};
  for (final item in eligible) {
    final label = rosterDeviceLabel(item, tr);
    if (!labels.add(label)) repeatedLabels.add(label);
  }
  String? comparisonSuffix(Map item) {
    final key = item['publicKey'];
    final code = key is String ? deviceFingerprint(key) : null;
    return code?.substring(code.length - 9);
  }

  final device = await showDialog<Map>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(
        adding
            ? tr(
                'Какое устройство добавить?',
                'Which device would you like to add?',
              )
            : tr(
                'Какое устройство убрать?',
                'Which device would you like to remove?',
              ),
      ),
      children: [
        if (eligible.isEmpty)
          Padding(
            padding: const EdgeInsets.all(20),
            child: Text(
              adding
                  ? tr(
                      'Подходящих устройств нет. Добавить устройство в чат можно сразу после того, как вы подтвердили его подключение здесь.',
                      'No eligible devices. Add a device to this chat immediately after approving its enrollment on this device.',
                    )
                  : tr(
                      'В этом чате нет ваших отозванных устройств.',
                      'None of your revoked devices belong to this chat.',
                    ),
            ),
          ),
        for (final item in eligible)
          ListTile(
            leading: Icon(devicePlatform(item['clientOs']).$2),
            title: Text(rosterDeviceLabel(item, tr)),
            subtitle:
                repeatedLabels.contains(rosterDeviceLabel(item, tr)) &&
                    comparisonSuffix(item) != null
                ? Text(
                    tr(
                      'Код устройства · ${comparisonSuffix(item)}',
                      'Device code · ${comparisonSuffix(item)}',
                    ),
                  )
                : null,
            onTap: () => Navigator.pop(ctx, item),
          ),
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(tr('Отмена', 'Cancel')),
        ),
      ],
    ),
  );
  if (device == null || !context.mounted) return null;
  if (!adding || device.containsKey('rosterEnrollmentId')) {
    return (
      device: device,
      enrollment: device['rosterEnrollmentId'] as String?,
    );
  }
  // Old servers lack the approver-scoped enrollment lookup. Manual input
  // locates a certificate; the caller must still bind it to this exact device.
  String? valid;
  final id = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => AlertDialog(
        title: Text(rosterDeviceLabel(device, tr)),
        content: TextField(
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: tr(
              'Номер заявки на подключение',
              'Device enrollment code',
            ),
            helperText: tr(
              'Указан на подключаемом устройстве',
              'Shown on the device being linked',
            ),
          ),
          onChanged: (text) {
            final value = text.trim();
            try {
              uuidBytes(value);
              update(() => valid = value);
            } on FormatException {
              update(() => valid = null);
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: valid == null ? null : () => Navigator.pop(ctx, valid),
            child: Text(tr('Далее', 'Continue')),
          ),
        ],
      ),
    ),
  );
  return id == null ? null : (device: device, enrollment: id);
}

/// Consent is distinct from a prior account enrollment or peer key pin.
Future<bool> confirmRosterChange(
  BuildContext context, {
  required String group,
  required String description,
  required bool adding,
  required String chatName,
  required String deviceName,
  required RosterTranslate tr,
}) async {
  var checked = false;
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            title: Text(
              adding
                  ? tr('Добавить устройство в чат?', 'Add device to chat?')
                  : tr(
                      'Убрать устройство из чата?',
                      'Remove device from chat?',
                    ),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('Чат: $chatName', 'Chat: $chatName')),
                  Text(tr('Устройство: $deviceName', 'Device: $deviceName')),
                  const SizedBox(height: 8),
                  Text(
                    adding
                        ? tr(
                            'Устройство сможет получать новые сообщения. Для передачи старой переписки нужно отдельное решение.',
                            'The device will receive future messages. Sharing earlier history requires a separate action.',
                          )
                        : tr(
                            'После подтверждения изменения устройство перестанет получать новые сообщения. Уже сохранённая на нём переписка останется доступной.',
                            'Once the change is confirmed, the device will stop receiving new messages. Messages already saved on it will remain available.',
                          ),
                  ),
                  ExpansionTile(
                    title: Text(tr('Данные для сверки', 'Comparison details')),
                    children: [
                      SelectableText(group),
                      SelectableText(description),
                    ],
                  ),
                  CheckboxListTile(
                    value: checked,
                    onChanged: (value) => update(() => checked = value == true),
                    title: Text(
                      tr(
                        'Я независимо проверил устройства и согласен изменить состав этого чата.',
                        'I independently verified the devices and consent to this conversation’s membership change.',
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('Отмена', 'Cancel')),
              ),
              FilledButton(
                onPressed: checked ? () => Navigator.pop(ctx, true) : null,
                child: Text(tr('Подтвердить', 'Confirm')),
              ),
            ],
          ),
        ),
      ) ==
      true;
}

/// Queued in the peer's encrypted inbox only after its approved MLS removal commits.
class PeerRevocationNotice extends StatelessWidget {
  const PeerRevocationNotice({
    super.key,
    required this.count,
    required this.tr,
    required this.onSeen,
  });

  final int count;
  final RosterTranslate tr;
  final VoidCallback onSeen;

  @override
  Widget build(BuildContext context) => MaterialBanner(
    leading: const Icon(Icons.devices_other),
    content: Semantics(
      liveRegion: true,
      child: Text(
        count == 1
            ? tr(
                'Одно устройство отключено от этого чата. Оно больше не может читать новые сообщения.',
                'A device was removed from this chat. It can no longer read new messages.',
              )
            : tr(
                'Отключено устройств: $count. Они больше не могут читать новые сообщения в этом чате.',
                '$count devices were removed from this chat. They can no longer read new messages.',
              ),
      ),
    ),
    actions: [
      TextButton(onPressed: onSeen, child: Text(tr('Понятно', 'Got it'))),
    ],
  );
}
