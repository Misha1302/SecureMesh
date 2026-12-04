import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/local_client.dart';
import 'package:securemesh_client/native.dart';
import 'package:securemesh_client/src/rust/api.dart';

void main() {
  const pass = 'synthetic archive store password';
  const user = 'archive-person-fixture';
  const message = 'private archive message fixture';
  const group = '00000000-0000-4000-8000-000000000005';
  late Directory dir;
  late String source;
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp(
      'securemesh-archive-lock-test-',
    );
    source = '${dir.path}/snapshot.db';
    await initializeNativeBridge();
    final db = await NativeClient.open(path: source, passphrase: pass);
    try {
      for (final request in [
        {'op': 'init', 'identity': 'archive-device'},
        {
          'op': 'profile_put',
          'profile': {
            'username': user,
            'group': group,
            'peerName': 'Archive contact',
          },
        },
        {'op': 'create', 'group': group},
        {
          'op': 'queue',
          'group': group,
          'id': '00000000-0000-4000-8000-000000000006',
          'text': message,
        },
      ]) {
        await db.execute(request: jsonEncode(request));
      }
    } finally {
      db.dispose();
    }
  });
  tearDownAll(() => dir.delete(recursive: true));

  Future<void> waitFor(WidgetTester t, Finder f) async {
    for (var i = 0; i < 250; i++) {
      if (f.evaluate().isNotEmpty) return;
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump(const Duration(milliseconds: 20));
    }
    fail('Missing widget: $f');
  }

  Finder label(String english, String russian, {bool skipOffstage = true}) =>
      find.byWidgetPredicate(
        (w) => w is Text && (w.data == english || w.data == russian),
        skipOffstage: skipOffstage,
      );

  for (final scenario in [
    'idle in history',
    'OS lock in history',
    'OS lock during back navigation',
    'hidden during unlock',
  ]) {
    testWidgets('archive closes on $scenario', (t) async {
      const picker = MethodChannel('plugins.flutter.io/file_selector');
      final messenger = t.binding.defaultBinaryMessenger;
      List<String> selection = [source];
      messenger.setMockMethodCallHandler(picker, (call) async {
        expect(call.method, 'openFile');
        return selection;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
      t.view.physicalSize = const Size(1100, 1550);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(const ClientApp());
      await t.pumpAndSettle();
      await t.tap(label('Profile file and label', 'Файл и метка профиля'));
      await t.pumpAndSettle();
      await t.tap(
        label('View saved history', 'Посмотреть сохранённую историю'),
      );
      await t.pumpAndSettle();
      await t.tap(label('Choose .db file', 'Выбрать файл .db'));
      final password = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            [
              'Backup key or store passphrase',
              'Ключ копии или пароль хранилища',
            ].contains(w.decoration?.labelText),
      );
      await waitFor(t, label('Open read-only', 'Открыть для чтения'));
      if (scenario == 'idle in history') {
        // A failed replacement must not leave the previous copy available to unlock.
        selection = ['${dir.path}/missing.db'];
        await t.tap(label('Choose .db file', 'Выбрать файл .db'));
        await waitFor(t, find.textContaining(RegExp('Could not read|Не удалось прочитать')));
        expect(password, findsNothing);
        expect(label('Open read-only', 'Открыть для чтения'), findsNothing);
        selection = [source];
        await t.tap(label('Choose .db file', 'Выбрать файл .db'));
        await waitFor(t, password);
      }
      await t.enterText(password, pass);
      final open = label('Open read-only', 'Открыть для чтения');
      if (scenario == 'hidden during unlock') {
        // Keep the actual button operation so its asynchronous result must settle
        // before checking that the resumed application exposes no archive.
        final button = t.widget<FilledButton>(
          find.ancestor(of: open, matching: find.byType(FilledButton)),
        );
        var completed = false;
        final unlock = button.onPressed! as Future<void> Function();
        final pending = unlock().whenComplete(() => completed = true);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        for (var i = 0; i < 250 && !completed; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await t.pump(const Duration(milliseconds: 20));
        }
        expect(completed, isTrue);
        await pending;
      } else {
        await t.tap(open);
        await waitFor(t, find.text(user));
        await t.tap(find.text('Archive contact'));
        await waitFor(t, find.text(message));
        if (scenario == 'idle in history') {
          await t.pump(const Duration(minutes: 4));
          await t.tap(find.text(message));
          await t.pump(const Duration(minutes: 4));
          expect(find.text(message), findsOneWidget);
          await t.pump(const Duration(minutes: 1));
        } else {
          if (scenario == 'OS lock during back navigation') {
            await t.pumpAndSettle();
            await t.pageBack();
            await t.pump(const Duration(milliseconds: 20));
          }
          await messenger.handlePlatformMessage(
            'securemesh/vault-events',
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('lock'),
            ),
            null,
          );
        }
      }
      await t.pump();
      expect(find.text(message, skipOffstage: false), findsNothing);
      expect(find.text(user, skipOffstage: false), findsNothing);
      expect(
        label('Conversation archive', 'Архив переписки', skipOffstage: false),
        findsNothing,
      );
      await t.pumpAndSettle();
      expect(label('Conversation archive', 'Архив переписки'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }
}
