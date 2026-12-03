import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import 'attachment_transfer.dart';

class LinkedHistory extends StatefulWidget {
  const LinkedHistory({
    super.key,
    required this.tr,
    required this.run,
    this.readOnly = false,
  });
  final bool readOnly;
  final String Function(String, String) tr;
  final Future<Map<String, dynamic>> Function(String, Map<String, dynamic>) run;

  @override
  State<LinkedHistory> createState() => _LinkedHistoryState();
}

class _LinkedHistoryState extends State<LinkedHistory> {
  final rows = <Map>[];
  bool busy = true, more = false;
  String? notice;

  @override
  void initState() {
    super.initState();
    perform(() => load());
  }

  Future<void> perform(Future<void> Function() body) async {
    if (mounted) {
      setState(() {
        busy = true;
        notice = null;
      });
    }
    try {
      await body();
    } catch (_) {
      if (mounted) {
        notice = widget.tr(
          'Не удалось завершить действие. Проверьте соединение и файл. Оба устройства должны оставаться доверенными.',
          'Could not finish. Check your connection and file. Both devices must still be trusted.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> load({bool next = false}) async {
    final result = await widget.run('list', {
      'after': next ? rows.last['seq'] : 0,
    });
    if (!mounted) return;
    if (!next) rows.clear();
    rows.addAll((result['messages'] as List).cast<Map>());
    more = result['more'] == true;
  }

  Future<Map<String, dynamic>?> pick() async {
    final file = await openFile();
    if (file == null || !mounted) return null;
    const limit = 196608;
    if (await file.length() > limit) throw const FormatException();
    final bytes = BytesBuilder(copy: false);
    await for (final part in file.openRead()) {
      if (part.length + bytes.length > limit) throw const FormatException();
      bytes.add(part);
    }
    return jsonDecode(utf8.decode(bytes.takeBytes())) as Map<String, dynamic>;
  }

  Future<void> transfer(String op) async {
    final tr = widget.tr;
    final input = op == 'request' ? null : await pick();
    if (!mounted || (op != 'request' && input == null)) return;
    final result = await widget.run(op, {
      if (op == 'export') 'request': input,
      if (op == 'import') 'package': input,
    });
    if (!mounted) return;
    if (op == 'import') {
      await load();
      notice = tr('История восстановлена.', 'History restored.');
      return;
    }
    final request = op == 'request';
    final saved = await exportAttachment(
      request ? 'SecureMesh.smrequest' : 'SecureMesh.smhistory',
      Uint8List.fromList(
        utf8.encode(jsonEncode(result[request ? 'request' : 'package'])),
      ),
    );
    if (saved && mounted) notice = tr('Файл сохранён.', 'File saved.');
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    Widget action(String op, String ru, String en) => OutlinedButton(
      onPressed: busy ? null : () => perform(() => transfer(op)),
      child: Text(tr(ru, en)),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.readOnly
              ? tr('Ранняя переписка', 'Earlier messages')
              : tr('Перенос истории', 'History transfer'),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!widget.readOnly) ...[
            Text(
              tr(
                'На новом устройстве сохраните запрос и передайте его лично на устройство, которое подтвердило подключение. Запрос действует сутки. Новый запрос заменяет предыдущий.',
                'On the new device, save a request and share it privately with the device that approved the link. It lasts one day. A new request replaces the previous one.',
              ),
            ),
            action('request', 'Создать запрос', 'Create request'),
            Text(
              tr(
                'На исходном устройстве откройте запрос и сохраните зашифрованную копию обычных текстовых сообщений до подключения.',
                'On the approving device, open the request and save an encrypted copy of plain text messages from before linking.',
              ),
            ),
            action(
              'export',
              'Открыть запрос и сохранить копию',
              'Open request and save copy',
            ),
            Text(
              tr(
                'Верните копию на новое устройство и откройте её здесь.',
                'Return the copy to the new device and open it here.',
              ),
            ),
            action('import', 'Восстановить из файла', 'Restore from file'),
          ],
          if (notice != null) Semantics(liveRegion: true, child: Text(notice!)),
          if (busy) const LinearProgressIndicator(),
          if (rows.isNotEmpty)
            Text(
              tr(
                'Сообщения с вашего устройства',
                'Messages copied from your device',
              ),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          for (final row in rows)
            ListTile(
              title: SelectableText(row['text'] as String),
              subtitle: Text(
                row['own'] == true
                    ? tr('Вы', 'You')
                    : tr('Участник чата', 'Chat member'),
              ),
            ),
          if (more)
            TextButton(
              onPressed: busy ? null : () => perform(() => load(next: true)),
              child: Text(tr('Показать ещё', 'Show more')),
            ),
        ],
      ),
    );
  }
}
