import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/conversation_timeline.dart';

String en(String ru, String en) => en;
Map<String, dynamic> row({bool own = true}) => {
  'id': 'target',
  'sender': own ? 'self-device' : 'peer-device',
  'group': 'chat',
  'own': own,
  'text': 'Original text',
  'status': own ? 'delivered' : 'received',
};

void main() {
  testWidgets(
    'only own text exposes edit and participant-delete actions with exact target',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final edits = <(String, String, String)>[];
      final deletes = <(String, String)>[];
      Future<void> show(Map<String, dynamic> message, {bool enabled = true}) =>
          tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ConversationTimeline(
                  key: UniqueKey(),
                  messages: [message],
                  scroll: scroll,
                  tr: en,
                  replyPreview: (_, _) => '',
                  attachment: (_, _, _) => const Text('Attachment'),
                  onReply: null,
                  onEdit: enabled
                      ? (id, sender, text) => edits.add((id, sender, text))
                      : null,
                  onDelete: enabled
                      ? (id, sender) => deletes.add((id, sender))
                      : null,
                ),
              ),
            ),
          );
      await show(row());
      await tester.longPress(find.text('Original text'));
      await tester.pumpAndSettle();
      expect(find.text('Edit message'), findsOneWidget);
      expect(find.text('Delete for participants'), findsOneWidget);
      final editBounds = tester.getRect(find.text('Edit message'));
      expect(editBounds.top, greaterThanOrEqualTo(0));
      expect(editBounds.bottom, lessThanOrEqualTo(640));
      await tester.tap(find.text('Edit message'));
      await tester.pumpAndSettle();
      expect(edits, [('target', 'self-device', 'Original text')]);
      await tester.longPress(find.text('Original text'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete for participants'));
      await tester.pumpAndSettle();
      expect(deletes, [('target', 'self-device')]);
      for (final message in [
        row(own: false),
        row()..['status'] = 'held',
        row()..['attachment'] = <String, dynamic>{},
      ]) {
        await show(message);
        await tester.longPress(
          find.text(
            message['attachment'] == null ? 'Original text' : 'Attachment',
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Edit message'), findsNothing);
        expect(find.text('Delete for participants'), findsNothing);
      }
      await show(row(), enabled: false);
      await tester.longPress(find.text('Original text'));
      await tester.pumpAndSettle();
      expect(find.text('Edit message'), findsNothing);
      expect(find.text('Delete for participants'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'deleted placeholder hides stale body reply reactions pin and content actions',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final message = row()
        ..['deleted'] = true
        ..['mutationPending'] = true
        ..['edited'] = true
        ..['replyTo'] = {'id': 'quoted', 'sender': 'peer'}
        ..['reactions'] = [
          {'emoji': '❤️', 'count': 1, 'own': true},
        ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTimeline(
              messages: [message],
              scroll: scroll,
              tr: en,
              pin: {'id': 'target', 'own': true, 'text': 'STALE PIN'},
              replyPreview: (_, _) => 'STALE QUOTE',
              attachment: (_, _, _) => const SizedBox(),
              onReply: (_, _) => fail('deleted reply'),
              onReaction: (_, _, _) => fail('deleted reaction'),
              onEdit: (_, _, _) => fail('deleted edit'),
              onDelete: (_, _) => fail('repeat deletion'),
              onSave: (_) async => fail('deleted save'),
              onPin: (_, _) async => fail('deleted pin'),
            ),
          ),
        ),
      );
      expect(find.text('Message deleted'), findsOneWidget);
      expect(find.text('Deletion queued'), findsOneWidget);
      expect(find.text('Original text'), findsNothing);
      expect(find.text('STALE PIN'), findsNothing);
      expect(find.text('STALE QUOTE'), findsNothing);
      expect(find.text('❤️ 1'), findsNothing);
      expect(find.text('edited'), findsNothing);
      await tester.longPress(find.text('Message deleted'));
      await tester.pumpAndSettle();
      for (final action in [
        'Reply',
        'Edit message',
        'Delete for participants',
        'Copy text',
        'Save message',
        'Pin on this device',
      ]) {
        expect(find.text(action), findsNothing);
      }
      expect(find.byTooltip('React with Heart emoji'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an edited message marks its outstanding mutation separately from original delivery',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTimeline(
              messages: [
                row()
                  ..['edited'] = true
                  ..['mutationPending'] = true,
              ],
              scroll: scroll,
              tr: en,
              replyPreview: (_, _) => '',
              attachment: (_, _, _) => const SizedBox(),
              onReply: null,
            ),
          ),
        ),
      );
      expect(find.text('Original text'), findsOneWidget);
      expect(find.text('edited'), findsOneWidget);
      expect(find.text('Edit queued'), findsOneWidget);
      expect(find.text('Deletion queued'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
