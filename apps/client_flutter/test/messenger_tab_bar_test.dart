import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/messenger_theme.dart';

void main() {
  testWidgets(
    'compact tab bar exposes counts, profile and every destination with large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      var selected = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: const SizedBox.expand(key: ValueKey('inbox')),
            bottomNavigationBar: StatefulBuilder(
              builder: (_, update) => MessengerTabBar(
                selected: selected,
                onSelect: (value) => update(() => selected = value),
                unreadChats: 3,
                unreadLabel: 'Непрочитанные чаты: 3',
                profileAvatar: const CircleAvatar(child: Text('А')),
                destinations: const [
                  (Icons.chat_outlined, Icons.chat, 'Чаты'),
                  (Icons.people_outline, Icons.people, 'Контакты'),
                  (Icons.settings_outlined, Icons.settings, 'Настройки'),
                  (Icons.person_outline, Icons.person, 'Профиль'),
                ],
              ),
            ),
          ),
        ),
      );
      expect(
        find.bySemanticsLabel('Чаты, Непрочитанные чаты: 3'),
        findsOneWidget,
      );
      expect(find.text('3'), findsOneWidget);
      final content = tester.getRect(find.byKey(const ValueKey('inbox')));
      final bar = tester.getRect(find.byType(MessengerTabBar));
      expect(content.bottom, bar.top);
      expect(bar.bottom, 600);
      expect(bar.height, greaterThanOrEqualTo(48));
      for (final (index, label) in [
        'Чаты',
        'Контакты',
        'Настройки',
        'Профиль',
      ].indexed) {
        await tester.tap(
          find.bySemanticsLabel(
            index == 0 ? 'Чаты, Непрочитанные чаты: 3' : label,
          ),
        );
        await tester.pumpAndSettle();
        expect(selected, index);
        expect(find.text(label), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    },
  );
}
