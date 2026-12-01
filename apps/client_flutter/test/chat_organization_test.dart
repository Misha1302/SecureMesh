import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/account_hub.dart';

void main() {
  const platforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.linux,
  });
  testWidgets('search, pin, archive and restore survive reopening the hub', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var profile = <String, dynamic>{'trustState': 'DEVICE_TRUSTED'};

    Future<void> open() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountHub(
              russian: false,
              profile: profile,
              crypto: (_, [args = const {}]) async =>
                  throw StateError('unexpected'),
              api: (route, {data}) async => switch (route) {
                '/v1/users/me' => {
                  'trustState': 'DEVICE_TRUSTED',
                  'userId': 'u',
                },
                '/v1/conversations' => [
                  {'id': 'a', 'peerName': 'Alice'},
                  {'id': 'b', 'peerName': 'Bob'},
                ],
                _ => [],
              },
              saveProfile: (value) async => profile = Map.of(value),
              openChat: (_, _, _, _) async => throw StateError('unexpected'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> choose(String peer, String label) async {
      final row = find.ancestor(
        of: find.text(peer),
        matching: find.byType(ListTile),
      );
      await tester.tap(
        find.descendant(of: row, matching: find.byTooltip('Chat actions')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await open();
    await choose('Bob', 'Chat folders');
    await tester.enterText(
      find.widgetWithText(TextField, 'New folder'),
      'Друзья',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Друзья'));
    await tester.pump();
    expect(find.text('Alice'), findsNothing);
    expect(find.text('Bob'), findsOneWidget);
    await tester.tap(find.text('All'));
    await tester.pump();
    await choose('Bob', 'Pin');
    expect(
      tester.getTopLeft(find.text('Bob')).dy,
      lessThan(tester.getTopLeft(find.text('Alice')).dy),
    );
    await tester.tap(find.byTooltip('Search chats'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('search-chats')), 'ali');
    await tester.pump();
    expect(find.text('Bob'), findsNothing);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ali',
        composing: TextRange(start: 0, end: 3),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.text('Bob'), findsNothing);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(text: 'ali'),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    final search = tester.widget<TextField>(
      find.byKey(const ValueKey('search-chats')),
    );
    expect(search.controller!.text, isEmpty);
    expect(tester.testTextInput.hasAnyClients, isTrue);
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Bob'));
    await tester.pumpAndSettle();
    Finder selectedCount() =>
        find.byKey(const ValueKey('inbox-selected-count'));
    expect(tester.widget<Text>(selectedCount()).data, '1');
    expect(find.byTooltip('New chat'), findsNothing);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(selectedCount()).data, '2');
    expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(selectedCount(), findsNothing);
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    await tester.longPress(find.text('Bob'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Pin'));
    await tester.pumpAndSettle();
    expect((profile['pinnedChats'] as List).toSet(), {'a', 'b'});
    expect(selectedCount(), findsNothing);
    await tester.longPress(find.text('Alice'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Unpin'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Bob'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Archive chat'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await open();
    expect(find.text('Bob'), findsNothing);
    await tester.tap(find.text('Archive'));
    await tester.pump();
    expect(find.text('Alice'), findsNothing);
    await choose('Bob', 'Unarchive');
    await tester.tap(find.text('All chats'));
    await tester.pump();
    expect(find.text('Bob'), findsOneWidget);
    expect(profile['pinnedChats'], ['b']);
    await tester.pumpWidget(const SizedBox());
  }, variant: platforms);
}
