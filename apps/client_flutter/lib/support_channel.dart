import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'attachment_transfer.dart';
import 'delivery_diagnostics.dart';

const supportAdvisoryUrl =
    'https://github.com/Misha1302/SecureMesh/security/advisories/new';
const supportIssuesUrl = 'https://github.com/Misha1302/SecureMesh/issues';
const supportDiscussionsUrl =
    'https://github.com/Misha1302/SecureMesh/discussions';

const _buildName = String.fromEnvironment('FLUTTER_BUILD_NAME');
const _buildNumber = String.fromEnvironment('FLUTTER_BUILD_NUMBER');

String supportPlatform() => Platform.isAndroid
    ? 'Android'
    : Platform.isWindows
    ? 'Windows'
    : Platform.isMacOS
    ? 'macOS'
    : Platform.isIOS
    ? 'iOS'
    : Platform.isLinux
    ? 'Linux'
    : Platform.operatingSystem;

String _versionLabel(bool russian) {
  final unknown = russian ? 'неизвестно' : 'unknown';
  if (_buildName.isEmpty && _buildNumber.isEmpty) return unknown;
  if (_buildNumber.isEmpty) return _buildName;
  if (_buildName.isEmpty) return _buildNumber;
  return '$_buildName ($_buildNumber)';
}

String deliveryEventsText(List<String> events, {required bool russian}) =>
    events.isEmpty ? (russian ? 'нет событий' : 'no events') : events.join('\n');

String supportTemplate({
  required bool russian,
  List<String> events = const [],
  String? version,
  String? platform,
}) {
  final build = version ?? _versionLabel(russian);
  final os = platform ?? supportPlatform();
  final failures = events.isEmpty
      ? (russian ? 'нет' : 'none')
      : events.join('\n');
  if (russian) {
    return 'Не прикладывайте переписку, ключи, пароли и вложения.\n\n'
        'Версия сборки: $build\n'
        'Платформа: $os\n'
        'Последние ошибки доставки:\n$failures\n\n'
        'Что случилось:\n\n'
        'Шаги:\n';
  }
  return 'Do not attach conversations, keys, passwords or attachments.\n\n'
      'Build version: $build\n'
      'Platform: $os\n'
      'Recent delivery failures:\n$failures\n\n'
      'What happened:\n\n'
      'Steps:\n';
}

String diagnosticsExport({
  required bool russian,
  List<String> events = const [],
}) {
  final header = russian
      ? 'Журнал событий доставки SecureMesh'
      : 'SecureMesh delivery event log';
  final body = deliveryEventsText(events, russian: russian);
  return '$header\n\n$body\n';
}

String _textBlock(bool russian) => russian
    ? 'Уязвимости, ключи, пароли, токены и всё, что содержит личные данные, '
          'отправляйте только через приватный GitHub Security Advisory.\n\n'
          'Остальные ошибки и вопросы без чувствительных деталей — в публичные '
          'GitHub Issues или GitHub Discussions.\n\n'
          'Не прикладывайте личную переписку, пароли, ключи, токены, файлы '
          'профиля .db, вложения.\n\n'
          'Проект ведёт владелец без SLA. Ответ в фиксированный срок не '
          'гарантируется.'
    : 'Send vulnerabilities, keys, passwords, tokens and anything containing '
          'personal data only through the private GitHub Security Advisory.\n\n'
          'Other bugs and questions without sensitive details go to the public '
          'GitHub Issues or GitHub Discussions.\n\n'
          'Do not attach conversations, passwords, keys, tokens, profile .db '
          'files or attachments.\n\n'
          'The project is maintained by its owner without an SLA. A reply '
          'within a fixed time is not guaranteed.';

Future<void> _openLink(BuildContext context, String url, bool russian) async {
  try {
    if (await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    )) {
      return;
    }
  } catch (_) {
    // The address stays available as text when no browser is available.
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(russian ? 'Ссылка' : 'Link'),
      content: SelectableText(url),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(russian ? 'Закрыть' : 'Close'),
        ),
      ],
    ),
  );
}

class SupportChannelInfo extends StatelessWidget {
  const SupportChannelInfo({super.key, required this.russian});
  final bool russian;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(_textBlock(russian)),
      for (final (label, url) in [
        (
          russian
              ? 'Приватно сообщить об уязвимости'
              : 'Report a vulnerability privately',
          supportAdvisoryUrl,
        ),
        (russian ? 'Публичные Issues' : 'Public issues', supportIssuesUrl),
        ('Discussions', supportDiscussionsUrl),
      ]) ...[
        TextButton(
          onPressed: () => _openLink(context, url, russian),
          child: Text(label),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 8, bottom: 4),
          child: SelectableText(url),
        ),
      ],
    ],
  );
}

class SupportChannelTile extends StatelessWidget {
  const SupportChannelTile({
    super.key,
    required this.russian,
    this.diagnostics,
    this.save,
  });
  final bool russian;
  final DeliveryDiagnostics? diagnostics;
  final SupportExport? save;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.support_agent_outlined),
    title: Text(russian ? 'Как сообщить о проблеме' : 'Report a problem'),
    onTap: () => showDialog<void>(
      context: context,
      builder: (_) => SupportChannelDialog(
        russian: russian,
        diagnostics: diagnostics,
        save: save,
      ),
    ),
  );
}

typedef SupportExport = Future<bool> Function(String name, Uint8List bytes);

class SupportChannelDialog extends StatefulWidget {
  const SupportChannelDialog({
    super.key,
    required this.russian,
    this.diagnostics,
    this.save,
  });
  final bool russian;
  final DeliveryDiagnostics? diagnostics;
  final SupportExport? save;

  @override
  State<SupportChannelDialog> createState() => _SupportChannelDialogState();
}

class _SupportChannelDialogState extends State<SupportChannelDialog> {
  String? _status;
  String? _fallbackMessage;
  String? _fallbackText;

  String _text(String ru, String en) => widget.russian ? ru : en;

  Future<void> _copyTemplate() async {
    final template = supportTemplate(
      russian: widget.russian,
      events: widget.diagnostics?.lastFailure ?? const [],
    );
    var copied = true;
    try {
      await Clipboard.setData(ClipboardData(text: template));
    } catch (_) {
      copied = false;
    }
    if (!mounted) return;
    setState(() {
      if (copied) {
        _status = _text('Шаблон обращения скопирован.', 'Report template copied.');
        _fallbackMessage = null;
        _fallbackText = null;
      } else {
        _status = null;
        _fallbackMessage = _text(
          'Не удалось скопировать. Скопируйте текст ниже.',
          'Could not copy. Copy the text below.',
        );
        _fallbackText = template;
      }
    });
  }

  Future<void> _saveDiagnostics() async {
    final text = diagnosticsExport(
      russian: widget.russian,
      events: widget.diagnostics?.events ?? const [],
    );
    bool? saved;
    try {
      saved = await (widget.save ?? exportAttachment)(
        'securemesh-diagnostics.txt',
        Uint8List.fromList(utf8.encode(text)),
      );
    } catch (_) {
      saved = null;
    }
    if (!mounted) return;
    setState(() {
      if (saved == true) {
        _status = _text('Диагностика сохранена.', 'Diagnostics saved.');
        _fallbackMessage = null;
        _fallbackText = null;
      } else {
        _status = null;
        _fallbackMessage = saved == false
            ? _text(
                'Файл не выбран. Можно скопировать текст ниже.',
                'No file selected. You can copy the text below.',
              )
            : _text(
                'Не удалось сохранить файл. Скопируйте текст ниже.',
                'Could not save the file. Copy the text below.',
              );
        _fallbackText = text;
      }
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_text('Как сообщить о проблеме', 'Report a problem')),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SupportChannelInfo(russian: widget.russian),
          if (_status case final status?) ...[
            const SizedBox(height: 8),
            Semantics(liveRegion: true, child: Text(status)),
          ],
          if (_fallbackText case final fallback?) ...[
            const SizedBox(height: 8),
            if (_fallbackMessage case final message?)
              Text(message),
            const SizedBox(height: 8),
            SelectableText(fallback),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _copyTemplate,
        child: Text(
          _text('Скопировать шаблон обращения', 'Copy report template'),
        ),
      ),
      TextButton(
        onPressed: _saveDiagnostics,
        child: Text(_text('Сохранить диагностику', 'Save diagnostics')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(_text('Закрыть', 'Close')),
      ),
    ],
  );
}
