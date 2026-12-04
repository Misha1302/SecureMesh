import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import 'attachment_transfer.dart';

class LinkedHistory extends StatefulWidget {
  const LinkedHistory({
    super.key,
    required this.tr,
    required this.run,
    required this.vaultLocks,
    this.readOnly = false,
  });
  final bool readOnly;
  final Stream<void> vaultLocks;
  final String Function(String, String) tr;
  final Future<Map<String, dynamic>> Function(String, Map<String, dynamic>) run;

  @override
  State<LinkedHistory> createState() => _LinkedHistoryState();
}

class _LinkedHistoryState extends State<LinkedHistory>
    with WidgetsBindingObserver {
  final rows = <Map>[];
  bool busy = true, more = false;
  String? notice;
  late final StreamSubscription<void> lockSubscription;
  int backupGeneration = 0;
  DialogRoute<bool>? keyPrompt;

  void cancelBackup() {
    backupGeneration++;
    final prompt = keyPrompt;
    keyPrompt = null;
    if (prompt?.isActive == true) prompt!.navigator!.removeRoute(prompt);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      // The app obscures its entire navigator while in the background. Allow a
      // user to record an already-visible key in their password manager during
      // the vault's grace period. A real lock always revokes the prompt.
      if (keyPrompt == null || state == AppLifecycleState.detached) {
        cancelBackup();
      }
    }
  }

  @override
  void dispose() {
    backupGeneration++;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(lockSubscription.cancel());
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    lockSubscription = widget.vaultLocks.listen((_) => cancelBackup());
    perform(() => load());
  }

  Future<void> perform(
    Future<void> Function() body, {
    bool makingBackup = false,
  }) async {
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
        notice = makingBackup
            ? widget.tr(
                'Не удалось сохранить копию. Проверьте соединение и свободное место. Нужны синхронизированные обычные сообщения, которые можно сохранить в файл до 4 МиБ.',
                'Could not save this copy. Check your connection and free space. You need synced plain text messages that fit in a backup up to 4 MiB.',
              )
            : widget.tr(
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

  Future<void> backup() async {
    final generation = backupGeneration;
    bool available() =>
        mounted &&
        generation == backupGeneration &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent == true;
    final tr = widget.tr;
    final scratch = await Directory.systemTemp.createTemp(
      'securemesh-history-',
    );
    try {
      final file = File('${scratch.path}/recovery.db');
      if (!available()) return;
      final result = await widget.run('backup', {'path': file.path});
      if (!mounted || !available()) return;
      final key = result['recoveryKey'] as String;
      final count = result['count'] as int;
      final prompt = DialogRoute<bool>(
        context: context,
        animationStyle: AnimationStyle.noAnimation,
        builder: (ctx) => AlertDialog(
          title: Text(
            tr('Сохраните ключ восстановления', 'Save the recovery key'),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr(
                    'Сохраните ключ отдельно от файла. Любой, у кого есть оба, сможет прочитать сообщения. Для каждой копии создаётся новый ключ.',
                    'Keep this key separately from the file. Anyone with both can read the messages. Each copy has its own key.',
                  ),
                ),
                const SizedBox(height: 12),
                SelectableText(key),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Отмена', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Я сохранил ключ', 'I saved the key')),
            ),
          ],
        ),
      );
      keyPrompt = prompt;
      final confirmed = await Navigator.of(context).push(prompt);
      keyPrompt = null;
      if (!available() || confirmed != true) return;
      final bytes = await file.readAsBytes();
      if (!available()) return;
      final saved = await exportAttachment(
        'SecureMesh-${DateTime.now().toUtc().millisecondsSinceEpoch}.db',
        bytes,
      );
      if (mounted && saved) {
        notice = tr(
          'Копия сохранена. Текстовых сообщений: $count.',
          'Backup saved. Text messages: $count.',
        );
      }
    } finally {
      await scratch.delete(recursive: true);
    }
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
            const Divider(),
            Text(
              tr(
                'На случай потери всех устройств сохраните копию синхронизированных обычных текстовых сообщений этого чата. Вложения, ответы, ранее перенесённая история и ожидающие отправки сообщения в неё не входят. Открыть копию для чтения можно на экране «Как вернуть доступ».',
                'If you lose all devices, you can still read a saved copy of this chat’s synced plain text messages. Attachments, replies, previously transferred history and pending messages are excluded. Open the copy from Regain access.',
              ),
            ),
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () => perform(backup, makingBackup: true),
              child: Text(
                tr(
                  'Сохранить копию с отдельным ключом',
                  'Back up with a separate key',
                ),
              ),
            ),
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
