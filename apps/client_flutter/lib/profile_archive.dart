import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'earlier_history.dart';
import 'local_client.dart' show initializeNativeBridge;
import 'src/rust/api.dart' as rust;
import 'vault_lifecycle.dart';

enum ArchiveEvent { activity, lock }

// A privacy lock can arrive while a manual Back is already in progress.
class _ArchiveRoute extends MaterialPageRoute<void> {
  _ArchiveRoute({required super.builder});

  @override
  Duration get reverseTransitionDuration => Duration.zero;
}

class ProfileArchiveAction extends StatelessWidget {
  const ProfileArchiveAction({
    super.key,
    required this.russian,
    required this.events,
  });
  final bool russian;
  final Stream<ArchiveEvent> events;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.history),
    label: Text(
      russian ? 'Посмотреть сохранённую историю' : 'View saved history',
    ),
    onPressed: () => Navigator.push<void>(
      context,
      _ArchiveRoute(
        builder: (_) => _ArchivePage(russian: russian, events: events),
      ),
    ),
  );
}

class _ArchivePage extends StatefulWidget {
  const _ArchivePage({required this.russian, required this.events});
  final bool russian;
  final Stream<ArchiveEvent> events;
  @override
  State<_ArchivePage> createState() => _ArchivePageState();
}

class _ArchivePageState extends State<_ArchivePage>
    with WidgetsBindingObserver {
  final password = TextEditingController();
  late final vault = VaultLifecycle(lock);
  late final StreamSubscription<ArchiveEvent> subscription;
  ModalRoute<void>? archiveRoute;
  bool revoked = false, unlocking = false;
  Directory? scratch;
  String? snapshot, failure, account, archivePassword;
  List<dynamic>? chats;
  bool busy = false, reveal = false;
  String tr(String ru, String en) => widget.russian ? ru : en;
  static const limit = 512 * 1024 * 1024;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    subscription = widget.events.listen((event) {
      if (event == ArchiveEvent.lock) {
        lock();
      } else {
        vault.activity();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    archiveRoute = ModalRoute.of<void>(context);
  }

  bool get active => mounted && !revoked && archiveRoute?.isActive == true;

  void lock() {
    if (revoked) return;
    revoked = true;
    vault.close();
    archivePassword = account = null;
    chats = null;
    password.clear();
    final archive = archiveRoute;
    if (archive != null && archive.isActive) {
      final navigator = archive.navigator!;
      navigator.popUntil((r) => r == archive || r.isFirst);
      if (archive.isActive) navigator.removeRoute(archive);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      vault.resume();
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (unlocking || archivePassword != null || password.text.isNotEmpty) {
        lock();
      }
    }
  }

  @override
  void dispose() {
    revoked = true;
    vault.close();
    unawaited(subscription.cancel());
    WidgetsBinding.instance.removeObserver(this);
    archivePassword = null;
    password.dispose();
    final directory = scratch;
    if (directory != null) _discard(directory);
    super.dispose();
  }

  Future<void> choose() async {
    if (busy || !active) return;
    setState(() {
      busy = true;
      failure = null;
    });
    Directory? work;
    XFile? picked;
    try {
      late final File copy;
      if (Platform.isAndroid) {
        const channel = MethodChannel('securemesh/profile-archive');
        final staged = await channel.invokeMethod<String>('pick');
        if (staged == null) return;
        copy = File(staged);
        work = copy.parent;
      } else {
        picked = await openFile(
          acceptedTypeGroups: [
            const XTypeGroup(
              label: 'SecureMesh (.db)',
              extensions: ['db'],
              mimeTypes: ['*/*'],
              uniformTypeIdentifiers: ['public.data'],
            ),
          ],
        );
        if (picked == null || !active) return;
        if (!picked.name.toLowerCase().endsWith('.db')) {
          throw const FormatException('extension');
        }
        for (final suffix in ['-wal', '-shm', '-journal']) {
          if (await File('${picked.path}$suffix').exists()) {
            throw const FormatException('sidecar');
          }
        }
        final length = await picked.length();
        if (length < 4096 || length > limit) {
          throw const FormatException('size');
        }
        work = await Directory.systemTemp.createTemp('securemesh-archive-');
        copy = File('${work.path}/snapshot.db');
        final output = copy.openWrite();
        var copied = 0;
        try {
          await for (final data in picked.openRead()) {
            copied += data.length;
            if (copied > length) throw const FormatException('size');
            await output.addStream(Stream.value(data));
          }
        } finally {
          await output.close();
        }
        if (copied != length) throw const FormatException('size');
      }
      if (!active) return;
      final previous = scratch;
      scratch = work;
      work = null;
      setState(() {
        snapshot = copy.path;
        password.clear();
        reveal = false;
      });
      if (previous != null) await _discard(previous);
    } catch (e) {
      if (active) {
        final previous = scratch;
        scratch = null;
        snapshot = null;
        password.clear();
        reveal = false;
        if (previous != null) await _discard(previous);
        if (!active) return;
        setState(
          () => failure = e is FormatException && e.message == 'sidecar'
              ? tr(
                  'Рядом с базой найден журнал. Закройте приложение-источник и сделайте новую копию.',
                  'A journal exists beside this database. Close the source application and make a fresh copy.',
                )
              : tr(
                  'Не удалось прочитать файл. Выберите автономный файл .db размером до 512 МиБ.',
                  'Could not read this file. Select a standalone .db file up to 512 MiB.',
                ),
        );
      }
    } finally {
      if (work != null) await _discard(work);
      // UIDocumentPicker delivers an imported copy on iOS.
      // Desktop pickers return the original document, which must be preserved.
      if (picked != null && Platform.isIOS) {
        await _discard(File(picked.path));
      }
      if (active) setState(() => busy = false);
    }
  }

  Future<void> _discard(FileSystemEntity item) async {
    try {
      await item.delete(recursive: item is Directory);
    } on FileSystemException {
      // Application-private temporary storage is also eligible for OS cleanup.
    }
  }

  void requireAccess() {
    vault.resume(); // Observe an expired deadline even when timers were suspended.
    if (!active ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      throw StateError('archive locked');
    }
  }

  Future<Map<String, dynamic>> read([HistoryCursor? cursor]) async {
    requireAccess();
    final path = snapshot!;
    final request = jsonEncode({
      'op': 'archive_read',
      'passphrase': archivePassword ?? password.text,
      if (cursor != null) ...{'group': cursor['group'], 'cursor': cursor},
    });
    await initializeNativeBridge();
    requireAccess();
    final result = await rust.command(path: path, request: request);
    requireAccess();
    return jsonDecode(result) as Map<String, dynamic>;
  }

  Future<void> unlock() async {
    if (busy || snapshot == null || !active) return;
    unlocking = true;
    vault.open();
    setState(() {
      busy = true;
      failure = null;
      reveal = false;
    });
    try {
      final result = await read();
      if (active) {
        setState(() {
          chats = result['chats'] as List;
          account = result['username'] as String?;
          archivePassword = password.text;
          password.clear();
        });
      }
    } catch (_) {
      vault.close();
      if (active) {
        setState(
          () => failure = tr(
            'Проверьте пароль и целостность файла SecureMesh.',
            'Check the password and the integrity of the SecureMesh file.',
          ),
        );
      }
    } finally {
      unlocking = false;
      if (active) setState(() => busy = false);
    }
  }

  void openHistory(HistoryCursor cursor, String name) {
    if (!active || archiveRoute?.isCurrent != true) return;
    Navigator.of(context).push(
      _ArchiveRoute(
        builder: (_) => EarlierHistory(
          initial: cursor,
          peer: name,
          title: name,
          read: read,
          tr: tr,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = chats;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Архив переписки', 'Conversation archive')),
      ),
      body: SafeArea(
        child: entries == null
            ? ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Text(
                    tr(
                      'Выберите резервную копию чата (.db) и введите её отдельный ключ. Можно также открыть старую копию стандартного профиля с его паролем. Такую копию следует делать после закрытия приложения, иначе она может оказаться неполной.',
                      'Choose a chat backup (.db) and enter its recovery key. You can also open an older Standard profile copy with its store passphrase. Make profile copies after closing the app or recent messages may be missing.',
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: busy ? null : choose,
                    icon: const Icon(Icons.folder_open),
                    label: Text(tr('Выбрать файл .db', 'Choose .db file')),
                  ),
                  if (snapshot != null) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: password,
                      enabled: !busy,
                      obscureText: !reveal,
                      autocorrect: false,
                      enableSuggestions: false,
                      onSubmitted: (_) => unlock(),
                      decoration: InputDecoration(
                        labelText: tr(
                          'Ключ копии или пароль хранилища',
                          'Backup key or store passphrase',
                        ),
                        suffixIcon: IconButton(
                          tooltip: reveal
                              ? tr('Скрыть пароль', 'Hide password')
                              : tr('Показать пароль', 'Show password'),
                          icon: Icon(
                            reveal ? Icons.visibility_off : Icons.visibility,
                          ),
                          onPressed: () => setState(() => reveal = !reveal),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: busy ? null : unlock,
                      child: Text(tr('Открыть для чтения', 'Open read-only')),
                    ),
                  ],
                  if (busy) const LinearProgressIndicator(),
                  if (failure != null)
                    Text(
                      failure!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
              )
            : ListView.builder(
                itemCount: entries.length + 1,
                itemBuilder: (ctx, i) {
                  if (i == 0) {
                    return ListTile(
                      title: Text(
                        account ?? tr('Локальный профиль', 'Local profile'),
                      ),
                      subtitle: Text(
                        entries.isEmpty
                            ? tr(
                                'В снимке нет сохранённых сообщений.',
                                'This snapshot contains no saved messages.',
                              )
                            : tr(
                                'История на момент копирования · только чтение',
                                'History at the time of copying · read-only',
                              ),
                      ),
                    );
                  }
                  final entry = entries[i - 1] as Map;
                  final name =
                      entry['name'] as String? ??
                      tr('Переписка $i', 'Conversation $i');
                  return ListTile(
                    leading: const Icon(Icons.chat_bubble_outline),
                    title: Text(name),
                    onTap: () =>
                        openHistory(entry['cursor'] as HistoryCursor, name),
                  );
                },
              ),
      ),
    );
  }
}
