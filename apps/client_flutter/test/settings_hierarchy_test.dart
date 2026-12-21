import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/settings_hierarchy.dart';

void main() {
  test(
    'appearance choices survive reopening, tolerate absent or unknown values',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'mesh-settings-test',
      );
      addTearDown(() => directory.delete(recursive: true));
      AppearancePreferences open() =>
          AppearancePreferences(directory: () async => directory);
      expect(await open().read(), (null, null));
      await open().saveTheme(ThemeMode.dark);
      await open().saveLanguage(false);
      expect(await open().read(), (ThemeMode.dark, false));
      await open().saveLanguage(true);
      expect(await open().read(), (ThemeMode.dark, true));
      await File('${directory.path}/ui-theme').writeAsString('unknown');
      expect(await open().read(), (null, true));
    },
  );

  testWidgets(
    'settings search opens a matching section and restores the filtered menu',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsHierarchy(
              russian: true,
              sections: SettingsSection.values,
              profileHeader: const SizedBox(height: 76),
              summary: (section) =>
                  section == SettingsSection.privacy ? 'Блокировка' : null,
              content: (section) => [Text('detail-${section.name}')],
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('Поиск по настройкам'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'замки');
      await tester.pumpAndSettle();
      expect(find.text('Настроек не найдено'), findsOneWidget);
      await tester.tap(find.byTooltip('Очистить поиск'));
      await tester.pumpAndSettle();
      expect(find.text('Настроек не найдено'), findsNothing);
      expect(find.text('Язык'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      await tester.enterText(find.byType(TextField), 'БЛОК');
      await tester.pumpAndSettle();
      expect(find.text('Язык'), findsNothing);
      await tester.tap(find.text('Конфиденциальность'));
      await tester.pumpAndSettle();
      expect(find.text('detail-privacy'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'БЛОК',
      );
      expect(find.text('Язык'), findsNothing);
      expect(find.text('Конфиденциальность'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Поиск по настройкам'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('own profile edits reload public fields on the current session', (
    tester,
  ) async {
    final routes = <String>[];
    var name = 'Test Robot';
    Future<dynamic> api(
      String path, {
      Map<String, dynamic>? data,
      String? method,
    }) async {
      routes.add(path);
      return switch (path) {
        '/v1/users/me' => {'displayName': name},
        '/v1/users/me/profile-text' => {
          'bio': 'Synthetic bio',
          'status': 'Test status',
        },
        '/v1/users/me/photo' => {'pixels': null},
        '/v1/users/me/display-name' when method == 'PUT' => {
          'displayName': name = data!['displayName'] as String,
        },
        _ => throw StateError('unexpected path'),
      };
    }

    Widget page(bool trusted) => MaterialApp(
      home: Scaffold(
        body: ListView(
          children: [
            OwnerProfileHeader(
              russian: false,
              expanded: true,
              username: 'test_owner',
              endpoint: 'https://qa.invalid',
              trusted: trusted,
              api: api,
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(page(false));
    await tester.pumpAndSettle();
    expect(routes, isEmpty);
    expect(find.text('Edit name'), findsNothing);
    expect(find.byTooltip('Profile QR code'), findsNothing);
    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    expect(find.text('Test Robot'), findsOneWidget);
    expect(find.text('Synthetic bio'), findsOneWidget);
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
    await tester.tap(find.byTooltip('Copy username'));
    await tester.pumpAndSettle();
    expect(copied, '@test_owner');
    expect(find.text('Username copied'), findsOneWidget);
    await tester.tap(find.byTooltip('Profile QR code'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit name'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Renamed Robot');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Renamed Robot'), findsOneWidget);
    expect(routes, everyElement(startsWith('/v1/users/me')));
    await tester.pumpWidget(page(false));
    await tester.pumpAndSettle();
    expect(find.text('Renamed Robot'), findsNothing);
    expect(find.text('Test status'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'phone settings open one section, react to changes and return to the menu',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      var russian = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, update) => SettingsHierarchy(
                russian: russian,
                sections: SettingsSection.values,
                summary: (_) => null,
                content: (section) => [
                  if (section == SettingsSection.language)
                    ListTile(
                      title: const Text('English'),
                      onTap: () => update(() => russian = false),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(find.text('English'), findsNothing);
      await tester.drag(find.byType(ListView), const Offset(0, -480));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Язык'));
      await tester.pumpAndSettle();
      expect(find.text('Мой профиль'), findsNothing);
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      expect(find.text('Language'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.byType(BackButton), findsNothing);
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('English'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
