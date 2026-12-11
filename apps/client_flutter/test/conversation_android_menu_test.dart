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
      final messages = ValueNotifier<List<Map<String, dynamic>>>([
        {
          'id': 'target',
          'sender': 'self',
          'group': 'chat',
          'own': true,
          'text': 'Original text with a longer body',
          'status': 'delivered',
          'localTimeMs': 1000000,
        },
      ]);
      addTearDown(messages.dispose);
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.android),
            home: Scaffold(
              body: Column(
                children: [
                  Expanded(
                    child: ValueListenableBuilder<List<Map<String, dynamic>>>(
                      valueListenable: messages,
                      builder: (_, rows, __) => ConversationTimeline(
                        messages: rows,
                        scroll: scroll,
                        tr: (_, en) => en,
                        replyPreview: (_, _) => '',
                        attachment: (_, _, _) => const SizedBox(),
                        onReply: (_, _) {},
                        onReaction: (_, _, emoji) {
                          reactions.add(emoji);
                          messages.value = [
                            {
                              ...messages.value.single,
                              'reactions': [
                                {'emoji': emoji, 'count': 1, 'own': true},
                              ],
                            },
                          ];
                        },
                        onEdit: (_, _, _) {},
                        onDelete: (_, _) {},
                        onPin: (_, _) async {},
                        onSave: (_) async {},
                      ),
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
        await tester.tap(find.text('Original text with a longer body'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('React with Fire emoji'), findsOneWidget);
        final tree = tester
            .binding
            .renderViews
            .single
            .owner!
            .semanticsOwner!
            .rootSemanticsNode!
            .toStringDeep();
        expect(tree, contains('React with Fire emoji'));
        expect(tree, contains('Edit message'));
        expect(find.text('Edit message'), findsOneWidget);
        await tester.tap(find.byTooltip('React with Fire emoji'));
        await tester.pumpAndSettle();
        expect(reactions, ['🔥']);
        expect(
          find.text('Edit message'),
          findsNothing,
          reason: 'Choosing a reaction must dismiss its action menu',
        );
        expect(draft.text, 'Unsent draft');
        final bubble = find.byWidgetPredicate(
          (widget) =>
              widget is GestureDetector &&
              widget.onLongPress != null &&
              widget.onSecondaryTapUp != null,
        );
        expect(bubble, findsOneWidget);
        // Android exposes the whole bubble as a clickable node. Its centre may
        // be empty space after adding a reaction, but must still open actions.
        await tester.tap(bubble);
        await tester.pumpAndSettle();
        expect(find.text('Edit message'), findsOneWidget);
        expect(
          tester
              .binding
              .renderViews
              .single
              .owner!
              .semanticsOwner!
              .rootSemanticsNode!
              .toStringDeep(),
          contains('Edit message'),
        );
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );
}
