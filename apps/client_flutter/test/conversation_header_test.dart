import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/native.dart';
import 'package:securemesh_client/conversation_composer.dart';
import 'package:securemesh_client/messenger_theme.dart';

void main() {
  testWidgets(
    'desktop window uses flat bars, keeps navigation and moves attachments before the editor',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final actions = <String>[];
      String en(String ru, String en) => en;
      await tester.pumpWidget(
        MaterialApp(
          theme: messengerTheme(Brightness.dark),
          home: Scaffold(
            body: Column(
              children: [
                ConversationHeader(
                  peerName: 'Ada',
                  verified: true,
                  canCall: true,
                  tr: en,
                  onBack: () => actions.add('back'),
                  onDelivery: () => actions.add('delivery'),
                  onCall: (_) => actions.add('call'),
                  onSearch: () => actions.add('search'),
                  onVerify: () => actions.add('verify'),
                ),
                const Spacer(),
                ConversationComposer(
                  controller: controller,
                  tr: en,
                  onSend: () => actions.add('send'),
                  onFile: () => actions.add('file'),
                  onVoice: () => actions.add('voice'),
                  onVideo: null,
                  videoSupported: false,
                ),
              ],
            ),
          ),
        ),
      );
      final header = find.byType(ConversationHeader);
      final composer = find.byType(ConversationComposer);
      final panelColor = messengerTheme(Brightness.dark)
          .colorScheme
          .surfaceContainerLow;
      for (final finder in [header, composer]) {
        final material = tester.widget<Material>(
          find.descendant(of: finder, matching: find.byType(Material)).first,
        );
        expect(material.color, panelColor);
        expect(material.shape, isNull);
      }
      expect(tester.getTopLeft(find.text('Ada')).dx, lessThan(20));
      expect(find.byTooltip('All chats'), findsNothing);
      await tester.tap(find.byTooltip('Search conversation'));
      await tester.tap(find.byTooltip('Chat actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Message delivery'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Chat actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('All chats'));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      expect(
        tester.getCenter(find.byTooltip('Attachments')).dx,
        lessThan(tester.getTopLeft(field).dx),
      );
      expect(
        tester.getCenter(find.byTooltip('Formatting')).dx,
        greaterThan(tester.getCenter(field).dx),
      );
      await tester.tap(find.byTooltip('Record a voice note'));
      await tester.enterText(field, 'draft');
      await tester.pump();
      await tester.tap(find.byTooltip('Queue message'));
      expect(actions, ['search', 'delivery', 'back', 'voice', 'send']);
      await tester.tap(field);
      await tester.pump();
      final editing = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      tester.view.physicalSize = const Size(820, 610);
      await tester.pumpAndSettle();
      expect(find.byTooltip('All chats'), findsNothing);
      expect(tester.getTopLeft(find.text('Ada')).dx, lessThan(20));
      tester.view.physicalSize = const Size(650, 610);
      await tester.pumpAndSettle();
      expect(find.byTooltip('All chats'), findsOneWidget);
      expect(controller.text, 'draft');
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(editing),
      );
      expect(editing.widget.focusNode.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.windows,
      TargetPlatform.macOS,
    }),
  );

  testWidgets(
    'compact chat preserves timeline space and exposes every action',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const name = 'u_3e2450f8489842ec9ad4';
      final actions = <String>[];

      Future<void> render({required bool verified}) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                ConversationHeader(
                  peerName: name,
                  verified: verified,
                  canCall: verified,
                  onTransfer: verified ? () => actions.add('transfer') : null,
                  tr: (ru, en) => ru,
                  onBack: () => actions.add('back'),
                  onCall: (video) => actions.add(video ? 'video' : 'audio'),
                  onSearch: () => actions.add('search'),
                  onVerify: () => actions.add('verify'),
                ),
                const Expanded(child: Placeholder()),
              ],
            ),
          ),
        ),
      );

      await render(verified: true);
      expect(
        tester.getSize(find.byType(ConversationHeader)).height,
        lessThan(105),
      );
      expect(tester.widget<Text>(find.text(name)).maxLines, 1);
      final back = tester.getRect(find.byTooltip('Все чаты'));
      final identity = tester.getRect(
        find.byTooltip('Проверить ключи · $name'),
      );
      final actionsMenu = tester.getRect(find.byTooltip('Действия чата'));
      expect(identity.left, greaterThan(back.right));
      expect(identity.right, lessThan(actionsMenu.left));
      expect(identity.height, greaterThanOrEqualTo(48));
      await tester.tap(find.text(name));
      expect(actions.removeLast(), 'verify');
      expect(find.text('Ключи проверены'), findsOneWidget);
      await tester.tap(find.byTooltip('Все чаты'));
      for (final label in [
        'Перенос истории',
        'Поиск в переписке',
        'Аудиозвонок',
        'Видеозвонок',
        'Проверить ключи',
      ]) {
        await tester.tap(find.byTooltip('Действия чата'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      expect(actions, [
        'back',
        'transfer',
        'search',
        'audio',
        'video',
        'verify',
      ]);

      final beforeUnverified = List.of(actions);
      await render(verified: false);
      await tester.tap(find.byTooltip('Действия чата'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Аудиозвонок'));
      await tester.pumpAndSettle();
      expect(actions, beforeUnverified);
      expect(find.text('Перенос истории'), findsNothing);
      expect(find.text('Проверить ключи'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
