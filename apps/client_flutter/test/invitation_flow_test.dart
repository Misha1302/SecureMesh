import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/account_hub.dart';

void main() {
  testWidgets(
    'multiple requests expand without accepting and stay searchable',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountHub(
              profile: {'trustState': 'DEVICE_TRUSTED', 'deviceId': 'mine'},
              api: (route, {data}) async {
                expect(data, isNull);
                return switch (route) {
                  '/v1/users/me' => {'trustState': 'DEVICE_TRUSTED'},
                  '/v1/chat-requests' => [
                    for (final name in ['roma', 'katya', 'ira'])
                      {
                        'id': name,
                        'username': name,
                        'recipientDevice': 'mine',
                        'outgoing': name == 'katya',
                        'accepted': name != 'ira',
                      },
                    {
                      'id': 'established',
                      'username': 'old',
                      'established': true,
                    },
                  ],
                  '/v1/conversations' => [
                    {'id': 'dm', 'peerName': 'alice'},
                  ],
                  _ => [],
                };
              },
              crypto: (_, [args = const {}]) async => {},
              saveProfile: (_) async {},
              openChat: (_, _, _, _) async => fail('must not join on expand'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final summary = find.byKey(const ValueKey('chat-request-summary'));
      expect(find.text('Запросы на чат · 3'), findsOneWidget);
      expect(find.text('@katya ждёт создания чата'), findsOneWidget);
      // Allow the wide test font to wrap both lines.
      expect(tester.getSize(summary).height, inInclusiveRange(76, 96));
      expect(find.text('Создать чат'), findsNothing);
      expect(find.text('alice').hitTestable(), findsOneWidget);
      await tester.tap(summary);
      await tester.pumpAndSettle();
      expect(find.text('Создать чат'), findsOneWidget);
      expect(find.byTooltip('Принять'), findsOneWidget);
      expect(find.text('Мой код'), findsOneWidget);
      await tester.tap(find.byTooltip('Свернуть'));
      await tester.pumpAndSettle();
      expect(summary, findsOneWidget);
      await tester.tap(find.byTooltip('Поиск по чатам'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('search-chats')), '@a');
      await tester.pumpAndSettle();
      expect(summary, findsNothing);
      expect(find.text('@katya'), findsOneWidget);
      expect(find.text('@roma'), findsOneWidget);
      expect(find.text('Создать чат'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'invitations precede chats, track acceptance and remain searchable',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final key = base64Encode(List.filled(32, 4));
      final request = <String, dynamic>{
        'id': 'invite',
        'username': 'alice',
        'senderKey': key,
        'senderDevice': 'other',
        'recipientDevice': 'mine',
        'outgoing': false,
        'accepted': false,
      };
      var ready = false;
      final writes = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountHub(
              russian: false,
              profile: {'trustState': 'DEVICE_TRUSTED', 'deviceId': 'mine'},
              api: (route, {data}) async {
                if (data != null) writes.add(route);
                if (route == '/v1/chat-requests/invite/accept') {
                  request['accepted'] = true;
                }
                return switch (route) {
                  '/v1/users/me' => {'trustState': 'DEVICE_TRUSTED'},
                  '/v1/chat-requests' => [
                    {...request},
                  ],
                  '/v1/crypto/welcomes' => [
                    if (ready)
                      {
                        'invitation': 'invite',
                        'sender': 'other',
                        'recipient': 'mine',
                        'senderKey': key,
                      },
                  ],
                  '/v1/conversations' => [
                    for (var i = 0; i < 20; i++)
                      {
                        'id': '$i',
                        'peerName': 'bob$i',
                        'peerKey': 'key',
                        'peerDevice': 'device',
                      },
                  ],
                  _ => [],
                };
              },
              crypto: (op, [args = const {}]) async => switch (op) {
                'peer_key_status' => {'status': 'unknown'},
                'identity' => {'public_key': base64Encode(List.filled(32, 3))},
                'directory_consent_package' => {'keypackage': 'package'},
                _ => {},
              },
              saveProfile: (_) async {},
              openChat: (_, _, _, _) async =>
                  fail('should not join automatically'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Incoming request'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Incoming request')).dy,
        lessThan(tester.getTopLeft(find.byKey(const ValueKey('chat-0'))).dy),
      );
      await tester.tap(find.text('My code'));
      await tester.pumpAndSettle();
      expect(find.text('This device’s code'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(writes, isEmpty);
      await tester.tap(find.byTooltip('Accept'));
      await tester.pumpAndSettle();
      expect(writes, isEmpty);
      await tester.enterText(
        find.widgetWithText(TextField, 'Contact’s device code'),
        key,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(writes, [
        '/v1/crypto/keypackages',
        '/v1/chat-requests/invite/accept',
      ]);
      expect(find.text('Incoming request'), findsNothing);
      expect(find.textContaining('Waiting for @alice'), findsOneWidget);
      await tester.tap(find.byTooltip('Search chats'));
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('search-chats'));
      await tester.enterText(search, '@ALIce');
      await tester.pumpAndSettle();
      expect(find.textContaining('Waiting for @alice'), findsOneWidget);
      ready = true;
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
      expect(find.textContaining('Waiting for @alice'), findsNothing);
      expect(find.text('Secure conversation is ready'), findsOneWidget);
      await tester.enterText(search, 'unrelated');
      await tester.pumpAndSettle();
      expect(find.text('Secure conversation is ready'), findsNothing);
      expect(find.text('No matching chats'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
