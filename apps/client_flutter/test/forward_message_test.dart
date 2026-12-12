import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/conversation_timeline.dart';

/// The forward entry point must exist for ordinary messages, must not appear for
/// a held or deleted one, and must hand the owner only the source coordinates --
/// never the body, because the core re-reads it from its own store.
void main() {
  Future<void> openMenu(
    WidgetTester tester, {
    required Map<String, dynamic> message,
    void Function(String id, String sender)? onForward,
    String Function(String sender)? senderLabel,
  }) async {
    tester.view.physicalSize = const Size(412, 732);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: Scaffold(
          body: ConversationTimeline(
            messages: [message],
            scroll: scroll,
            tr: (_, en) => en,
            replyPreview: (_, _) => '',
            attachment: (_, _, _) => const SizedBox(),
            onReply: (_, _) {},
            onForward: onForward,
            senderLabel: senderLabel,
            onEdit: (_, _, _) {},
            onDelete: (_, _) {},
            onSave: (_) async {},
          ),
        ),
      ),
    );
    final text = message['text'] as String?;
    await tester.tap(
      text != null
          ? find.text(text)
          : find.text('Message deleted').first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('forward reports only id and sender, never the body', (
    tester,
  ) async {
    final calls = <(String, String)>[];
    await openMenu(
      tester,
      message: {
        'id': 'origin',
        'sender': 'alice',
        'group': 'chat',
        'own': false,
        'text': 'Original body that must not be re-sent by the client',
        'status': 'received',
        'localTimeMs': 1000000,
      },
      onForward: (id, sender) => calls.add((id, sender)),
    );
    expect(find.text('Forward'), findsOneWidget);
    await tester.tap(find.text('Forward'));
    await tester.pumpAndSettle();
    expect(calls, [('origin', 'alice')]);
  });

  testWidgets('forward is hidden for a deleted message', (tester) async {
    await openMenu(
      tester,
      message: {
        'id': 'gone',
        'sender': 'alice',
        'group': 'chat',
        'own': false,
        'text': 'Message deleted',
        'deleted': true,
        'status': 'received',
        'localTimeMs': 1000000,
      },
      onForward: (_, _) {},
    );
    expect(find.text('Forward'), findsNothing);
  });

  testWidgets('forward is hidden when the owner offers no handler', (
    tester,
  ) async {
    await openMenu(
      tester,
      message: {
        'id': 'plain',
        'sender': 'alice',
        'group': 'chat',
        'own': false,
        'text': 'Visible body',
        'status': 'received',
        'localTimeMs': 1000000,
      },
    );
    expect(find.text('Forward'), findsNothing);
  });

  testWidgets('a forwarded message names its original author', (tester) async {
    tester.view.physicalSize = const Size(412, 732);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: Scaffold(
          body: ConversationTimeline(
            messages: [
              {
                'id': 'fwd',
                'sender': 'bob',
                'group': 'target',
                'own': false,
                'text': 'Forwarded body',
                'status': 'received',
                'forwardFrom': {'id': 'origin', 'sender': 'alice'},
                'localTimeMs': 1000000,
              },
            ],
            scroll: scroll,
            tr: (_, en) => en,
            replyPreview: (_, _) => '',
            attachment: (_, _, _) => const SizedBox(),
            onReply: (_, _) {},
            onForward: (_, _) {},
            senderLabel: (sender) => sender == 'alice' ? 'Alice' : sender,
            onSave: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Forwarded from Alice'), findsOneWidget);
    // The person who pressed forward is not presented as the author.
    expect(find.text('Forwarded from bob'), findsNothing);
  });
}
