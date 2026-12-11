import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/conversation_timeline.dart';

void main() {
  testWidgets(
    'Android message tap exposes reaction menu above retained composer',
    (tester) async {
      tester.view.physicalSize = const Size(412, 732);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final scroll = ScrollController();
      final draft = TextEditingController(text: 'Unsent draft');
      addTearDown(scroll.dispose);
      addTearDown(draft.dispose);
      final reactions = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: ConversationTimeline(
                    messages: const [
                      {
                        'id': 'target',
                        'sender': 'self',
                        'group': 'chat',
                        'own': true,
                        'text': 'Original text',
                        'status': 'delivered',
                        'localTimeMs': 1000000,
                      },
                    ],
                    scroll: scroll,
                    tr: (_, en) => en,
                    replyPreview: (_, _) => '',
                    attachment: (_, _, _) => const SizedBox(),
                    onReply: (_, _) {},
                    onReaction: (_, _, emoji) => reactions.add(emoji),
                    onEdit: (_, _, _) {},
                    onDelete: (_, _) {},
                  ),
                ),
                TextField(controller: draft),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Original text'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('React with Fire emoji'), findsOneWidget);
      expect(find.text('Edit message'), findsOneWidget);
      await tester.tap(find.byTooltip('React with Fire emoji'));
      await tester.pumpAndSettle();
      expect(reactions, ['🔥']);
      expect(draft.text, 'Unsent draft');
      expect(tester.takeException(), isNull);
    },
  );
}
