import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/conversation_composer.dart';
import 'package:securemesh_client/conversation_timeline.dart';

String en(String ru, String en) => en;

Map<String, dynamic> message(int i, {DateTime? time, bool own = false}) => {
  'id': 'id$i',
  'group': 'chat',
  'sender': own ? 'me' : 'peer',
  'own': own,
  'text': 'message $i',
  'status': own ? 'delivered' : 'received',
  if (time != null) 'localTimeMs': time.millisecondsSinceEpoch,
};

void main() {
  testWidgets('a hidden draft cannot be sent during recovery', (tester) async {
    final controller = TextEditingController(text: 'unfinished');
    addTearDown(controller.dispose);
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationComposer(
            controller: controller,
            tr: en,
            editor: Focus(
              focusNode: focus,
              autofocus: true,
              child: const Text('Recovering'),
            ),
            onSend: () => fail('hidden draft sent'),
            onFile: null,
            onVoice: null,
            onVideo: null,
            videoSupported: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(find.byTooltip('Queue message'), findsNothing);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(controller.text, 'unfinished');
  });

  final reducedMotion = ValueVariant<bool>({false, true});
  testWidgets('quote opens its exact sender in the lazy timeline', (
    tester,
  ) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(
          disableAnimations: reducedMotion.currentValue!,
        );
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final rows = List.generate(120, (i) => message(i));
    for (var i = 0; i < 80; i += 4) {
      rows[i]['text'] = 'line\n' * (2 + i % 7);
    }
    rows[8].addAll({'id': 'shared', 'sender': 'another'});
    rows[45].addAll({'id': 'shared', 'sender': 'first'});
    rows[116].addAll({'id': 'shared', 'sender': 'second'});
    rows.last['replyTo'] = {'id': 'shared', 'sender': 'first'};
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationTimeline(
            tr: en,
            scroll: scroll,
            messages: rows,
            pin: {
              'own': rows[90]['own'],
              'id': rows[90]['id'],
              'text': '||private spoiler||',
            },
            replyPreview: (_, _) => 'preview',
            attachment: (_, _, _) => const SizedBox(),
            onReply: null,
          ),
        ),
      ),
    );
    for (var i = 0; i < 3; i++) {
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
    }
    expect(find.text('message 45'), findsNothing);
    final quote = find.byTooltip('Show original message');
    await tester.tap(quote);
    await tester.pumpAndSettle();
    final original = find.text('message 45').hitTestable();
    expect(original, findsOneWidget);
    expect(find.text('message 116').hitTestable(), findsNothing);
    final bubble = find
        .ancestor(of: original, matching: find.byType(Material))
        .first;
    final colors = Theme.of(tester.element(original)).colorScheme;
    expect(tester.widget<Material>(bubble).color, colors.tertiaryContainer);
    await tester.pump(const Duration(seconds: 2));
    expect(
      tester.widget<Material>(bubble).color,
      colors.surfaceContainerLowest,
    );
    expect(find.text('Message with a spoiler'), findsOneWidget);
    expect(find.textContaining('private spoiler'), findsNothing);
    await tester.tap(find.text('Pinned on this device'));
    await tester.pumpAndSettle();
    expect(find.text('message 90').hitTestable(), findsOneWidget);
  }, variant: reducedMotion);

  testWidgets('unavailable quote preserves selection and reading position', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final rows = List.generate(24, (i) => message(i));
    rows.last['replyTo'] = {'id': 'id1', 'sender': 'other'};
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationTimeline(
            tr: en,
            scroll: scroll,
            messages: rows,
            replyPreview: (_, _) => 'unavailable',
            attachment: (_, _, _) => const SizedBox(),
            onReply: null,
          ),
        ),
      ),
    );
    for (var i = 0; i < 3; i++) {
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
    }
    final quote = find.byTooltip('Show original message');
    await tester.tap(find.byTooltip('Message actions').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select'));
    await tester.pumpAndSettle();
    final selectedOffset = scroll.offset;
    await tester.tap(quote);
    await tester.pumpAndSettle();
    expect(find.text('Selected: 1'), findsOneWidget);
    expect(scroll.offset, selectedOffset);
    expect(find.byType(SnackBar), findsNothing);
    await tester.tap(find.byTooltip('Clear selection'));
    await tester.pumpAndSettle();
    final offset = scroll.offset;
    await tester.tap(quote);
    await tester.pumpAndSettle();
    expect(
      find.text('Original unavailable in the loaded history on this device.'),
      findsOneWidget,
    );
    expect(scroll.offset, offset);
    expect(find.text('message 1').hitTestable(), findsNothing);
  });

  testWidgets(
    'touch swipe stages a reply only after deliberate leftward release',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final replies = <(String, String)>[];
      Future<void> timeline({bool enabled = true}) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTimeline(
              tr: en,
              scroll: scroll,
              messages: [message(1), message(2, own: true)],
              replyPreview: (_, _) => '',
              attachment: (_, _, _) => const SizedBox(),
              onReply: enabled
                  ? (id, sender) => replies.add((id, sender))
                  : null,
            ),
          ),
        ),
      );
      await timeline();
      final first = find.text('message 1');
      await tester.drag(first, const Offset(95, 0));
      await tester.drag(first, const Offset(-24, 0));
      await tester.drag(first, const Offset(0, -90));
      expect(replies, isEmpty);
      final backtrack = await tester.startGesture(tester.getCenter(first));
      await backtrack.moveBy(const Offset(-74, 0));
      await backtrack.moveBy(const Offset(60, 0));
      await backtrack.up();
      await tester.drag(
        first,
        const Offset(-95, 0),
        kind: PointerDeviceKind.mouse,
      );
      expect(replies, isEmpty);
      final gesture = await tester.startGesture(tester.getCenter(first));
      await gesture.moveBy(const Offset(-95, 0));
      await tester.pump();
      expect(replies, isEmpty);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(replies, [('id1', 'peer')]);

      final own = find.text('message 2');
      final cancelled = await tester.startGesture(tester.getCenter(own));
      await cancelled.moveBy(const Offset(-95, 0));
      await cancelled.cancel();
      await tester.drag(own, const Offset(-95, 0));
      expect(replies, [('id1', 'peer'), ('id2', 'me')]);
      await timeline(enabled: false);
      await tester.drag(first, const Offset(-95, 0));
      await timeline();
      await tester.tap(find.byTooltip('Message actions').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select'));
      await tester.pumpAndSettle();
      await tester.drag(own, const Offset(-95, 0));
      expect(replies, hasLength(2));
    },
  );

  testWidgets(
    'keyboard enters and dismisses the focused message menu',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      String? replied;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTimeline(
              tr: en,
              scroll: scroll,
              messages: [message(1), message(2)],
              replyPreview: (_, _) => '',
              attachment: (_, _, _) => const SizedBox(),
              onReply: (id, _) => replied = id,
            ),
          ),
        ),
      );
      Future<void> hit(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      await hit(LogicalKeyboardKey.tab);
      await hit(LogicalKeyboardKey.tab);
      await hit(LogicalKeyboardKey.enter);
      expect(find.text('Reply'), findsOneWidget);
      await hit(LogicalKeyboardKey.arrowDown);
      await hit(LogicalKeyboardKey.escape);
      expect(find.text('Reply'), findsNothing);
      await hit(LogicalKeyboardKey.enter);
      expect(find.text('Reply'), findsOneWidget);
      await hit(LogicalKeyboardKey.enter);
      expect(replied, 'id1');
      expect(find.text('Reply'), findsNothing);
      await hit(LogicalKeyboardKey.tab);
      await hit(LogicalKeyboardKey.tab);
      await hit(LogicalKeyboardKey.enter);
      await hit(LogicalKeyboardKey.enter);
      expect(replied, 'id2');
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.windows,
    }),
  );

  testWidgets('long press opens reactions and sends the selected emoji once', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final replies = <(String, String, String)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationTimeline(
            messages: [message(1), message(2, own: true)],
            scroll: scroll,
            replyPreview: (_, _) => '',
            attachment: (_, _, _) => const SizedBox(),
            tr: en,
            onReply: null,
            onReaction: (id, sender, emoji) => replies.add((id, sender, emoji)),
          ),
        ),
      ),
    );
    final bubble = find.text('message 1');
    await tester.longPress(bubble);
    await tester.pumpAndSettle();
    final heart = find.byTooltip('React with Heart emoji');
    final shade = find.byKey(const ValueKey('message-menu-shade'));
    expect(tester.getSize(shade), const Size(320, 640));
    expect(heart, findsOneWidget);
    expect(tester.getRect(heart).left, inInclusiveRange(0, 320));
    expect(
      tester.getRect(find.text('Select')).bottom,
      lessThanOrEqualTo(tester.getRect(bubble).top),
    );
    await tester.tap(find.byTooltip('More reactions'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('React with Thanks emoji'));
    await tester.pumpAndSettle();
    expect(replies, [('id1', 'peer', '🙏')]);
    expect(heart, findsNothing);
    expect(shade, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reaction chips toggle only this device and respect disabled trust',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final changes = <(String, String, String)>[];
      final row = message(1)
        ..['reactionsPending'] = true
        ..['reactions'] = [
          {'emoji': '👍', 'count': 2, 'own': true},
          {'emoji': '❤️', 'count': 1, 'own': false},
        ];
      Future<void> show(bool enabled) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTimeline(
              messages: [row],
              scroll: scroll,
              replyPreview: (_, _) => '',
              attachment: (_, _, _) => const SizedBox(),
              tr: en,
              onReply: null,
              onReaction: enabled
                  ? (id, sender, emoji) => changes.add((id, sender, emoji))
                  : null,
            ),
          ),
        ),
      );
      await show(true);
      expect(find.text('👍 2'), findsOneWidget);
      expect(find.byTooltip('Reaction change queued'), findsOneWidget);
      expect(find.text('❤️ 1'), findsOneWidget);
      await tester.tap(find.byTooltip('Remove your reaction 👍'));
      await tester.pump();
      await tester.tap(find.byTooltip('React with ❤️'));
      await tester.pump();
      expect(changes, [('id1', 'peer', ''), ('id1', 'peer', '❤️')]);
      await show(false);
      await tester.tap(find.text('👍 2'));
      await tester.pump();
      expect(changes.length, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'secondary click on message text opens its actions',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTimeline(
              messages: [message(1)],
              scroll: scroll,
              replyPreview: (_, _) => '',
              attachment: (_, _, _) => const SizedBox(),
              tr: en,
              onReply: (_, _) {},
            ),
          ),
        ),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('message 1')),
        kind: PointerDeviceKind.mouse,
        buttons: 2,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('Reply'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.windows,
    }),
  );

  testWidgets('local day groups, delivery evidence, reply and selection', (
    tester,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final first = DateTime(2026, 11, 26, 13, 21);
    final second = DateTime(2026, 11, 27, 9, 42);
    final rows = [
      message(0),
      message(1, time: first),
      message(2, time: first, own: true),
      message(3, time: second),
    ];
    String? replied;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationTimeline(
            tr: en,
            scroll: scroll,
            messages: rows,
            replyPreview: (_, _) => '',
            attachment: (_, _, _) => const SizedBox(),
            onReply: (id, _) => replied = id,
          ),
        ),
      ),
    );
    final context = tester.element(find.byType(ConversationTimeline));
    final fmt = MaterialLocalizations.of(context);
    expect(find.text(fmt.formatMediumDate(first)), findsOneWidget);
    expect(find.text(fmt.formatMediumDate(second)), findsOneWidget);
    expect(
      find.text(fmt.formatTimeOfDay(TimeOfDay.fromDateTime(first))),
      findsNWidgets(2),
    );
    expect(find.byIcon(Icons.done_all), findsNothing);
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('Device delivery is unconfirmed')),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Message actions').at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reply'));
    await tester.pumpAndSettle();
    expect(replied, 'id1');
    await tester.tap(find.byTooltip('Message actions').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Message actions').at(2));
    await tester.pumpAndSettle();
    expect(find.text('Selected: 2'), findsOneWidget);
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
    await tester.tap(find.byTooltip('Copy selected text'));
    await tester.pumpAndSettle();
    expect(copied, 'message 0\nmessage 2');
    expect(find.text('Selected: 2'), findsNothing);
  });

  testWidgets(
    'retry acts on the durable queue and disappears after server ACK',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      var retries = 0;
      String? copied;
      Future<void> render(String status) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTimeline(
              tr: en,
              scroll: scroll,
              messages: [message(1, own: true)..['status'] = status],
              replyPreview: (_, _) => '',
              attachment: (_, _, _) => const SizedBox(),
              onReply: null,
              onCopyToDraft: (group, text) {
                expect(group, 'chat');
                copied = text;
              },
              onRetryQueue: () {
                retries++;
              },
            ),
          ),
        ),
      );
      await render('queued');
      expect(
        find.bySemanticsLabel(RegExp('Queued on this device')),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Message actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Retry sending queued messages'));
      await tester.pumpAndSettle();
      expect(retries, 1);
      expect(find.byIcon(Icons.schedule), findsOneWidget);
      await render('local_pending');
      expect(find.byIcon(Icons.hourglass_empty), findsOneWidget);
      expect(
        find.textContaining('Waiting for a secure chat update'),
        findsOneWidget,
      );
      expect(find.text('Copy to draft'), findsNothing);
      await render('held');
      expect(copied, isNull);
      expect(find.byIcon(Icons.pause_circle_outline), findsOneWidget);
      expect(find.textContaining('Sending paused'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Copy to draft'));
      await tester.pumpAndSettle();
      expect(copied, 'message 1');
      copied = null;
      expect(
        find.bySemanticsLabel(
          RegExp('Sending paused. Check the chat members before resending'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Message actions'));
      await tester.pumpAndSettle();
      expect(find.text('Retry sending queued messages'), findsNothing);
      await tester.tap(find.widgetWithText(MenuItemButton, 'Copy to draft'));
      await tester.pumpAndSettle();
      expect(copied, message(1, own: true)['text']);
      expect(retries, 1);
      await render('device_confirmed');
      expect(
        find.bySemanticsLabel(RegExp('Received on the other device')),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.done_all), findsOneWidget);
      await render('saved');
      expect(
        find.bySemanticsLabel(RegExp('Accepted by server')),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Message actions'));
      await tester.pumpAndSettle();
      expect(find.text('Retry sending queued messages'), findsNothing);
    },
  );

  testWidgets(
    'new incoming messages preserve the reader position and supply a jump target',
    (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final rows = List.generate(46, (i) => message(i));
      Future<void> render(List<dynamic> messages) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTimeline(
              tr: en,
              messages: messages,
              scroll: scroll,
              onReply: null,
              replyPreview: (_, _) => '',
              attachment: (_, _, _) => const SizedBox(),
            ),
          ),
        ),
      );
      await render(rows);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -310));
      await tester.pumpAndSettle();
      final previous = scroll.offset;
      await render([...rows, message(46), message(47)]);
      await tester.pumpAndSettle();
      expect(scroll.offset, previous);
      await tester.tap(find.text('First new'));
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(previous));
      expect(find.text('message 46').hitTestable(), findsOneWidget);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Latest message'));
      await tester.pumpAndSettle();
      expect(find.text('message 47').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'narrowing a conversation keeps its bottom or the reader’s own scroll position',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      Future<void> switchTabs() async {
        visible.value = false;
        await tester.pumpAndSettle();
        expect(scroll.hasClients, isFalse);
        visible.value = true;
        await tester.pumpAndSettle();
      }

      final rows = List.generate(
        14,
        (i) => message(i)
          ..['text'] =
              'Message $i. ${'Wide lines wrap differently in a narrow chat column. ' * 3}',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                const SizedBox(width: 440),
                Expanded(
                  child: ValueListenableBuilder<bool>(
                    valueListenable: visible,
                    builder: (_, shown, chat) =>
                        shown ? chat! : const SizedBox(),
                    child: ConversationTimeline(
                      key: const PageStorageKey((1, 'this-chat')),
                      messages: rows,
                      scroll: scroll,
                      onReply: null,
                      tr: en,
                      replyPreview: (_, _) => '',
                      attachment: (_, _, _) => const SizedBox(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      Future<void> resize(double width) async {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
      }

      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      final oldEnd = scroll.position.maxScrollExtent;
      await resize(760);
      expect(scroll.position.maxScrollExtent, greaterThan(oldEnd + 100));
      expect(scroll.position.extentAfter, lessThanOrEqualTo(1));
      expect(find.text(rows.last['text']).hitTestable(), findsOneWidget);
      await switchTabs();
      expect(scroll.position.extentAfter, lessThanOrEqualTo(1));
      await resize(1280);
      scroll.jumpTo(scroll.position.maxScrollExtent - 40);
      await tester.pumpAndSettle();
      final readerOffset = scroll.offset;
      await resize(760);
      expect(scroll.offset, readerOffset);
      await switchTabs();
      expect(scroll.offset, readerOffset);
      expect(scroll.position.extentAfter, greaterThan(100));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.windows,
    }),
  );

  testWidgets(
    'dragging a split divider keeps the newest lazily built message in view',
    (tester) async {
      final scroll = ScrollController();
      final paneWidth = ValueNotifier<double>(680);
      addTearDown(scroll.dispose);
      addTearDown(paneWidth.dispose);
      final rows = List.generate(
        85,
        (i) => message(i)
          ..['text'] =
              'Row $i. ${'Long message with wrapping text. ' * (1 + i % 4)}',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: ValueListenableBuilder<double>(
                valueListenable: paneWidth,
                builder: (_, width, child) =>
                    SizedBox(width: width, child: child),
                child: ConversationTimeline(
                  messages: rows,
                  scroll: scroll,
                  onReply: null,
                  tr: en,
                  replyPreview: (_, _) => '',
                  attachment: (_, _, _) => const SizedBox(),
                ),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 4 && scroll.position.extentAfter > 0; i++) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      expect(scroll.position.extentAfter, lessThanOrEqualTo(1));
      for (final width in [530.0, 420.0, 310.0]) {
        paneWidth.value = width;
        await tester.pumpAndSettle();
        expect(scroll.position.extentAfter, lessThanOrEqualTo(1));
        expect(find.text(rows.last['text']).hitTestable(), findsOneWidget);
      }
    },
  );

  testWidgets('wrapped messages share only a free last line with the time', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final start = DateTime(2026, 12, 12, 14, 30);
    const shortEnd = 'ABCDEFGHIJKLM X';
    const fullEnd = 'ABCDEFGHIJKLM ABCDEFGHIJKLM';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationTimeline(
            tr: (ru, _) => ru,
            scroll: scroll,
            messages: [
              message(0, time: start, own: true)..['text'] = shortEnd,
              message(1, time: start.add(const Duration(minutes: 1)), own: true)
                ..['text'] = fullEnd,
              message(2, time: start.add(const Duration(hours: 1)), own: true),
            ],
            replyPreview: (_, _) => '',
            attachment: (_, _, _) => const SizedBox(),
            onReply: null,
          ),
        ),
      ),
    );
    final first = tester.getRect(find.text(shortEnd));
    final second = tester.getRect(find.text(fullEnd));
    final time = tester.getRect(find.text('14:30'));
    expect(first.height, greaterThan(32));
    expect(time.bottom, closeTo(first.bottom, 1));
    expect(time.left, greaterThan(first.left + 16));
    expect(
      tester.getRect(find.text('14:31')).top,
      greaterThanOrEqualTo(second.bottom),
    );
    Rect bubble(String text) => tester.getRect(
      find.ancestor(of: find.text(text), matching: find.byType(Material)).first,
    );
    expect(
      bubble(fullEnd).top - bubble(shortEnd).bottom,
      lessThan(bubble('message 2').top - bubble(fullEnd).bottom),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'paused sending at 320dp keeps enlarged status and recovery separate',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(tester.view.reset);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      String? copied;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationTimeline(
              tr: (ru, _) => ru,
              scroll: scroll,
              messages: [message(1, own: true)..['status'] = 'held'],
              replyPreview: (_, _) => '',
              attachment: (_, _, _) => const SizedBox(),
              onCopyToDraft: (_, text) => copied = text,
              onReply: null,
            ),
          ),
        ),
      );
      final notice = find.textContaining('Отправка приостановлена');
      final button = find.widgetWithText(TextButton, 'Скопировать в черновик');
      final body = find.text('message 1');
      expect(
        tester.getRect(notice).top,
        greaterThan(tester.getRect(body).bottom),
      );
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      await tester.tap(button);
      expect(copied, 'message 1');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('short histories sit above the composer in light and dark', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final today = DateTime.now();
    final yesterday = DateTime(today.year, today.month, today.day - 1, 12);
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: ConversationTimeline(
                    tr: en,
                    scroll: scroll,
                    messages: [
                      message(1, time: yesterday),
                      message(2, time: today, own: true),
                    ],
                    replyPreview: (_, _) => '',
                    attachment: (_, _, _) => const SizedBox(),
                    onReply: null,
                  ),
                ),
                const SizedBox(height: 52, key: ValueKey('input')),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Yesterday'), findsOneWidget);
      final incoming = tester.getRect(find.text('message 1'));
      final outgoing = tester.getRect(find.text('message 2'));
      final input = tester.getRect(find.byKey(const ValueKey('input')));
      expect(incoming.left, lessThan(outgoing.left));
      expect(input.top - outgoing.bottom, inInclusiveRange(0, 30));
    }
  });

  testWidgets(
    '320dp leaves room for multiline input, attachment actions and keyboard send',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final actions = <String>[];
      Future<void> render() => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ConversationComposer(
                controller: controller,
                tr: en,
                onSend: () => actions.add('send'),
                onFile: () => actions.add('file'),
                onVoice: () => actions.add('voice'),
                onVideo: () => actions.add('video'),
                videoSupported: true,
              ),
            ),
          ),
        ),
      );
      await render();
      final field = find.byType(TextField);
      expect(tester.getSize(field).width, greaterThan(195));
      final mike = tester.getCenter(find.byTooltip('Record a voice note'));
      final clip = tester.getCenter(find.byTooltip('Attachments'));
      final camera = tester.getCenter(find.byTooltip('Record video message'));
      expect(camera.dx, lessThan(tester.getCenter(field).dx));
      expect(clip.dx, greaterThan(tester.getCenter(field).dx));
      expect(mike.dx, greaterThan(clip.dx));
      for (final name in [
        'Attach file (up to 4 MiB)',
        'Record a voice note',
        'Record video message',
      ]) {
        if (name == 'Record a voice note') {
          await tester.tap(find.byTooltip(name));
        } else {
          await tester.tap(find.byTooltip('Attachments'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(name));
          await tester.pumpAndSettle();
        }
      }
      expect(find.byTooltip('Formatting'), findsNothing);
      await tester.tap(find.byTooltip('Record video message'));
      expect(find.byTooltip('Queue message'), findsNothing);
      await tester.enterText(field, 'line one\nline two');
      await tester.pump();
      expect(controller.text, 'line one\nline two');
      expect(find.byTooltip('Record video message'), findsNothing);
      expect(find.byTooltip('Formatting'), findsOneWidget);
      expect(find.byTooltip('Queue message'), findsOneWidget);
      expect(tester.getCenter(find.byTooltip('Queue message')).dx, mike.dx);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(actions, ['file', 'voice', 'video', 'video', 'send', 'file']);
      await tester.tap(field);
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      expect(editable.widget.focusNode.hasFocus, isTrue);
      tester.view.viewInsets = const FakeViewPadding(bottom: 240);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(editable),
      );
      expect(editable.widget.focusNode.hasFocus, isTrue);
      tester.testTextInput.enterText('still typing');
      expect(controller.text, 'still typing');
      await tester.tap(find.byTooltip('Attachments'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Record video message'));
      await tester.pumpAndSettle();
      expect(actions.last, 'video');
      expect(tester.takeException(), isNull);
    },
  );
}
