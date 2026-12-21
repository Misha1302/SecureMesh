import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/advanced_settings.dart';
import 'package:securemesh_client/delivery_diagnostics.dart';
import 'package:securemesh_client/native.dart';
import 'package:securemesh_client/official_help.dart';
import 'package:securemesh_client/settings_hierarchy.dart';
import 'package:securemesh_client/support_channel.dart';

void main() {
  const marker = 'synthetic-secret-token@example.invalid';
  final eventPattern = RegExp(
    r'^\+\d+s [a-zA-Z]+( (timeout|network|authentication|service|other))?$',
  );
  final fieldPattern = RegExp(
    r'^\s*(?:[-*]\s*)?(text|sender|attachment|message|body|key|'
    r'текст|отправитель|вложение|сообщение|тело|ключ)\s*[:=]',
    caseSensitive: false,
    multiLine: true,
  );

  test('DeliveryDiagnostics.events is a snapshot of formatted codes only', () {
    final diagnostics = DeliveryDiagnostics();
    diagnostics.record(DeliveryEvent.sendStarted);
    diagnostics.record(DeliveryEvent.sendFailed, DeliveryFailure.timeout);
    final snapshot = diagnostics.events;
    expect(snapshot, hasLength(2));
    expect(snapshot.every(eventPattern.hasMatch), isTrue);
    expect(snapshot.first, endsWith('sendStarted'));
    expect(snapshot.last, endsWith('sendFailed timeout'));
    diagnostics.record(DeliveryEvent.outboxCommitted);
    expect(snapshot, hasLength(2));
    expect(diagnostics.events, hasLength(3));
    diagnostics.close();
    expect(snapshot, hasLength(2));
    expect(diagnostics.events, isEmpty);
  });

  for (final russian in [true, false]) {
    final lang = russian ? 'RU' : 'EN';
    testWidgets('$lang dialog shows the report channel, warnings and links', (
      tester,
    ) async {
      final launched = <String>[];
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'launch');
        launched.add(call.arguments['url'] as String);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SupportChannelTile(russian: russian),
          ),
        ),
      );
      await tester.tap(
        find.text(russian ? 'Как сообщить о проблеме' : 'Report a problem'),
      );
      await tester.pumpAndSettle();

      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining('GitHub Security Advisory'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('GitHub Issues'), findsOneWidget);
      expect(find.textContaining('GitHub Discussions'), findsOneWidget);
      expect(
        find.textContaining(
          russian
              ? 'Не прикладывайте личную переписку, пароли, ключи'
              : 'Do not attach conversations, passwords, keys',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining(russian ? 'без SLA' : 'without an SLA'),
        findsOneWidget,
      );
      for (final hidden in [
        'DeliveryDiagnostics',
        'MethodChannel',
        'native.dart',
      ]) {
        expect(find.textContaining(hidden), findsNothing);
      }
      for (final url in [
        supportAdvisoryUrl,
        supportIssuesUrl,
        supportDiscussionsUrl,
      ]) {
        expect(find.text(url), findsOneWidget);
      }

      final labels = russian
          ? [
              'Приватно сообщить об уязвимости',
              'Публичные Issues',
              'Discussions',
            ]
          : [
              'Report a vulnerability privately',
              'Public issues',
              'Discussions',
            ];
      for (final label in labels) {
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      expect(launched, [
        supportAdvisoryUrl,
        supportIssuesUrl,
        supportDiscussionsUrl,
      ]);
    });

    testWidgets('$lang copy template has safe fields and no secrets', (
      tester,
    ) async {
      final diagnostics = DeliveryDiagnostics();
      diagnostics.record(DeliveryEvent.sendStarted);
      diagnostics.record(DeliveryEvent.sendFailed, DeliveryFailure.network);
      final expectedFailures = diagnostics.lastFailure;
      expect(expectedFailures, hasLength(2));
      expect(expectedFailures.join(), isNot(contains(marker)));

      String? copied;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SupportChannelTile(
              russian: russian,
              diagnostics: diagnostics,
            ),
          ),
        ),
      );
      await tester.tap(
        find.text(russian ? 'Как сообщить о проблеме' : 'Report a problem'),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.text(
          russian ? 'Скопировать шаблон обращения' : 'Copy report template',
        ),
      );
      await tester.pumpAndSettle();
      expect(copied, isNotNull);
      final template = copied!;
      final versionPattern = RegExp(
        r'^(Версия сборки|Build version): \S.*$',
        multiLine: true,
      );
      expect(versionPattern.hasMatch(template), isTrue);
      final platformPattern = RegExp(
        r'^(Платформа|Platform): (Android|Linux|Windows|macOS|iOS)$',
        multiLine: true,
      );
      expect(platformPattern.hasMatch(template), isTrue);
      expect(
        template,
        contains(
          russian ? 'Последние ошибки доставки:' : 'Recent delivery failures:',
        ),
      );
      expect(
        template,
        contains(
          russian
              ? 'Не прикладывайте переписку, ключи, пароли и вложения.'
              : 'Do not attach conversations, keys, passwords or attachments.',
        ),
      );
      expect(
        template,
        contains(russian ? 'Что случилось:' : 'What happened:'),
      );
      expect(template, contains(russian ? 'Шаги:' : 'Steps:'));
      for (final event in expectedFailures) {
        expect(template, contains(event));
      }
      expect(template, isNot(contains(marker)));
      expect(template, isNot(contains('sender')));
      expect(fieldPattern.hasMatch(template), isFalse);
      expect(
        find.text(
          russian ? 'Шаблон обращения скопирован.' : 'Report template copied.',
        ),
        findsOneWidget,
      );
    });
  }

  test('template lists recent failures and falls back to none when empty', () {
    final ru = supportTemplate(
      russian: true,
      events: const ['+1s sendFailed timeout'],
      version: '1.0 (2)',
      platform: 'Linux',
    );
    final en = supportTemplate(
      russian: false,
      events: const ['+1s sendFailed timeout'],
      version: '1.0 (2)',
      platform: 'Linux',
    );
    expect(ru, contains('Версия сборки: 1.0 (2)'));
    expect(en, contains('Build version: 1.0 (2)'));
    expect(ru, contains('+1s sendFailed timeout'));
    expect(en, contains('+1s sendFailed timeout'));
    expect(ru, isNot(contains('нет\n')));
    expect(fieldPattern.hasMatch(ru), isFalse);
    expect(fieldPattern.hasMatch(en), isFalse);
    expect(ru, isNot(contains(marker)));
    expect(en, isNot(contains(marker)));

    final ruEmpty = supportTemplate(
      russian: true,
      events: const [],
      version: '1.0 (2)',
      platform: 'Linux',
    );
    final enEmpty = supportTemplate(
      russian: false,
      events: const [],
      version: '1.0 (2)',
      platform: 'Linux',
    );
    expect(ruEmpty, contains('Последние ошибки доставки:\nнет\n'));
    expect(enEmpty, contains('Recent delivery failures:\nnone\n'));
  });

  test('diagnostics export uses event log, never other text', () {
    final diagnostics = DeliveryDiagnostics();
    diagnostics.record(DeliveryEvent.sendStarted);
    diagnostics.record(DeliveryEvent.syncFailed, DeliveryFailure.service);
    final events = diagnostics.events;
    expect(events.every(eventPattern.hasMatch), isTrue);
    final ru = diagnosticsExport(russian: true, events: events);
    final en = diagnosticsExport(russian: false, events: events);
    for (final exported in [ru, en]) {
      for (final event in events) {
        expect(exported, contains(event));
      }
      expect(exported, isNot(contains(marker)));
      expect(exported, isNot(contains('sender')));
      expect(fieldPattern.hasMatch(exported), isFalse);
    }
    expect(
      diagnosticsExport(russian: true, events: const []),
      contains('нет событий'),
    );
    expect(
      diagnosticsExport(russian: false, events: const []),
      contains('no events'),
    );
  });

  testWidgets('saving diagnostics writes only event codes and timings', (
    tester,
  ) async {
    final diagnostics = DeliveryDiagnostics();
    diagnostics.record(DeliveryEvent.inboxCommitted);
    diagnostics.record(DeliveryEvent.syncFailed, DeliveryFailure.service);
    final expectedEvents = diagnostics.events;
    String? savedName;
    final savedBytes = <int>[];
    Future<bool> save(String name, Uint8List bytes) async {
      savedName = name;
      savedBytes.addAll(bytes);
      return true;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SupportChannelDialog(
            russian: false,
            diagnostics: diagnostics,
            save: save,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save diagnostics'));
    await tester.pumpAndSettle();
    expect(savedName, 'securemesh-diagnostics.txt');
    final exported = utf8.decode(savedBytes);
    for (final event in expectedEvents) {
      expect(exported, contains(event));
    }
    expect(exported, isNot(contains(marker)));
    expect(exported, isNot(contains('sender')));
    expect(fieldPattern.hasMatch(exported), isFalse);
    expect(find.text('Diagnostics saved.'), findsOneWidget);
  });

  testWidgets('a cancelled save offers the diagnostics text for copying', (
    tester,
  ) async {
    final diagnostics = DeliveryDiagnostics();
    diagnostics.record(DeliveryEvent.sendStarted);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SupportChannelDialog(
            russian: true,
            diagnostics: diagnostics,
            save: (_, _) async => false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить диагностику'));
    await tester.pumpAndSettle();
    expect(
      find.text('Файл не выбран. Можно скопировать текст ниже.'),
      findsOneWidget,
    );
    expect(find.textContaining('Не удалось сохранить файл'), findsNothing);
    final selectable = tester.widgetList<SelectableText>(
      find.byType(SelectableText),
    );
    expect(
      selectable.any(
        (widget) =>
            widget.data!.contains('sendStarted') &&
            widget.data!.contains('Журнал событий доставки'),
      ),
      isTrue,
    );
    expect(find.textContaining('securemesh-diagnostics.txt'), findsNothing);
  });

  testWidgets('a failed save reports an error and offers the text', (
    tester,
  ) async {
    final diagnostics = DeliveryDiagnostics();
    diagnostics.record(DeliveryEvent.syncFailed, DeliveryFailure.network);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SupportChannelDialog(
            russian: false,
            diagnostics: diagnostics,
            save: (_, _) async => throw StateError('disk'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save diagnostics'));
    await tester.pumpAndSettle();
    expect(
      find.text('Could not save the file. Copy the text below.'),
      findsOneWidget,
    );
    expect(find.textContaining('disk'), findsNothing);
    final selectable = tester.widgetList<SelectableText>(
      find.byType(SelectableText),
    );
    expect(
      selectable.any((widget) => widget.data!.contains('syncFailed network')),
      isTrue,
    );
  });

  testWidgets('a clipboard error shows the template for manual copying', (
    tester,
  ) async {
    final diagnostics = DeliveryDiagnostics();
    diagnostics.record(DeliveryEvent.sendFailed, DeliveryFailure.timeout);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(code: 'CLIPBOARD_ERROR');
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SupportChannelDialog(russian: false, diagnostics: diagnostics),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy report template'));
    await tester.pumpAndSettle();
    expect(
      find.text('Could not copy. Copy the text below.'),
      findsOneWidget,
    );
    final selectable = tester.widgetList<SelectableText>(
      find.byType(SelectableText),
    );
    expect(
      selectable.any(
        (widget) =>
            widget.data!.contains('Do not attach conversations') &&
            widget.data!.contains('sendFailed timeout'),
      ),
      isTrue,
    );
    expect(find.textContaining('CLIPBOARD_ERROR'), findsNothing);
  });

  testWidgets('narrow screen with large text shows the dialog without errors', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final diagnostics = DeliveryDiagnostics();
    diagnostics.record(DeliveryEvent.sendFailed, DeliveryFailure.other);

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 720),
            textScaler: TextScaler.linear(1.7),
          ),
          child: Scaffold(
            body: SupportChannelDialog(
              russian: true,
              diagnostics: diagnostics,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    for (final label in [
      'Скопировать шаблон обращения',
      'Сохранить диагностику',
      'Закрыть',
    ]) {
      await tester.ensureVisible(find.text(label));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('advanced settings section opens the report channel', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final diagnostics = DeliveryDiagnostics();
    diagnostics.record(DeliveryEvent.sendFailed, DeliveryFailure.timeout);
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(launcher, (_) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsHierarchy(
            russian: true,
            sections: const [SettingsSection.advanced],
            profileHeader: const SizedBox(height: 76),
            summary: (_) => null,
            content: (section) => section == SettingsSection.advanced
                ? [AdvancedSettingsContent(russian: true, diagnostics: diagnostics)]
                : const [],
          ),
        ),
      ),
    );
    await tester.tap(find.text('Дополнительно'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Последняя ошибка доставки'), findsOneWidget);
    final entry = find.text('Как сообщить о проблеме');
    expect(entry, findsOneWidget);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.textContaining('GitHub Security Advisory'),
      findsAtLeastNWidgets(1),
    );
    expect(
      find.textContaining('Не прикладывайте личную переписку'),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Скопировать шаблон обращения'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Скопировать шаблон обращения'));
    await tester.pumpAndSettle();
    expect(find.text('Шаблон обращения скопирован.'), findsOneWidget);
    expect(copied, contains('sendFailed timeout'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('recover dialog at 320 dp reaches the report channel', (
    tester,
  ) async {
    final profiles = Directory.systemTemp.createTempSync('mesh-support-');
    addTearDown(() => profiles.deleteSync(recursive: true));
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => profiles.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    messenger.setMockMethodCallHandler(launcher, (_) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(const ClientApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Как вернуть доступ'));
    await tester.pumpAndSettle();
    final entry = find.text('Как сообщить о проблеме');
    expect(entry, findsOneWidget);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.textContaining('GitHub Security Advisory'),
      findsAtLeastNWidgets(1),
    );
    expect(
      find.textContaining('Не прикладывайте личную переписку'),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Скопировать шаблон обращения'));
    await tester.pumpAndSettle();
    expect(find.text('Скопировать шаблон обращения'), findsOneWidget);
    expect(find.text('Сохранить диагностику'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('help website fallback keeps the report channel and warning', (
    tester,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => false);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: OfficialHelp(russian: true)),
      ),
    );
    await tester.tap(find.text('Помощь на сайте SecureMesh'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(
      find.textContaining('GitHub Security Advisory'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Не прикладывайте личную переписку'),
      findsOneWidget,
    );
    expect(find.text(supportIssuesUrl), findsOneWidget);
  });
}
