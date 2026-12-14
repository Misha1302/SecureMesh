import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/account_hub.dart';
import 'package:securemesh_client/chat_folders.dart';
import 'package:securemesh_client/profile_photo.dart';

void main() {
  for (final revokeWhileReading in [false, true]) {
    testWidgets(
      'cached chat reads during startup and honors trust withdrawal (pending read: $revokeWhileReading)',
      (tester) async {
        final me = Completer<Map>();
        final local = Completer<Map<String, dynamic>>();
        final calls = <String>[];
        Future<void> build(String trust) => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AccountHub(
                russian: false,
                profile: {
                  'trustState': trust,
                  'verifiedChats': {
                    'dm': {'name': 'Alice', 'key': 'key', 'device': 'device'},
                  },
                },
                api: (route, {data}) async {
                  expect(route, '/v1/users/me');
                  return me.future;
                },
                crypto: (op, [args = const {}]) {
                  calls.add(op);
                  expect(args['group'], 'dm');
                  return local.future;
                },
                saveProfile: (_) async {},
                openChat: (_, _, _, _) async =>
                    fail('this is a read-only history'),
              ),
            ),
          ),
        );
        await build('DEVICE_TRUSTED');
        await tester.tap(find.text('Local history · read only'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(calls, ['timeline']);
        final data = {
          'messages': [
            {'text': 'cached text', 'own': true},
          ],
        };
        if (!revokeWhileReading) {
          local.complete(data);
          await tester.pump();
          expect(find.text('cached text'), findsOneWidget);
        }
        if (revokeWhileReading) await build('DEVICE_PENDING_TRUST');
        me.complete({
          'trustState': revokeWhileReading
              ? 'DEVICE_TRUSTED'
              : 'DEVICE_PENDING_TRUST',
          'userId': 'self',
        });
        await tester.pumpAndSettle();
        if (revokeWhileReading) {
          local.complete(data);
          await tester.pump();
        }
        expect(find.text('Local history · read only'), findsNothing);
        expect(find.text('cached text'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets(
    'mobile inbox shows only local previews with matching identities',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final chats = [
        for (final name in ['bob', 'alice', 'eve'])
          {'id': name, 'peerName': name, 'peerKey': name, 'peerDevice': name},
      ];
      var contactsOpened = 0, unreadFromDirectory = 0;
      final profile = {
        'trustState': 'DEVICE_TRUSTED',
        'group': 'bob',
        'verifiedChats': {
          for (final name in ['bob', 'alice', 'eve'])
            name: {
              'name': name,
              'key': name == 'eve' ? 'old' : name,
              'device': name,
            },
        },
      };
      final calls = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountHub(
              russian: false,
              profile: profile,
              crypto: (op, [args = const {}]) async {
                calls.add(op);
                return {
                  'previews': {
                    for (final (i, name) in ['bob', 'alice', 'eve'].indexed)
                      name: {
                        'text': [
                          'hello',
                          'hidden ||spoiler||',
                          'wrong identity',
                        ][i],
                        'own': i == 0,
                        'localTimeMs': 1000000000 + i * 40,
                        'unread': i,
                      },
                  },
                };
              },
              api: (route, {data}) async => switch (route) {
                '/v1/users/me' => {
                  'trustState': 'DEVICE_TRUSTED',
                  'userId': 'me',
                },
                '/v1/conversations' => chats,
                _ => [],
              },
              onShowContacts: () => contactsOpened++,
              onUnreadChats: (count) => unreadFromDirectory = count,
              saveProfile: (_) async {},
              openChat: (_, _, _, _) async => throw StateError('unexpected'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Chats'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(tester.getTopLeft(find.byTooltip('New chat')).dy, lessThan(56));
      final alice = find.byKey(const ValueKey('chat-alice'));
      expect(tester.getSize(alice).height, 72);
      expect(
        tester.getSize(
          find.descendant(of: alice, matching: find.byType(CircleAvatar)),
        ),
        const Size.square(52),
      );
      await tester.tap(find.byTooltip('Chats menu'));
      await tester.pumpAndSettle();
      final shortcut = find.byTooltip('Open contacts');
      final faces = tester.widgetList<PeerAvatar>(
        find.descendant(of: shortcut, matching: find.byType(PeerAvatar)),
      );
      expect(faces.map((a) => a.username), unorderedEquals(['alice', 'bob']));
      await tester.tap(shortcut);
      await tester.pumpAndSettle();
      expect(contactsOpened, 1);
      expect(unreadFromDirectory, 1);
      expect(calls, ['conversation_previews']);
      expect(find.text('You: hello'), findsOneWidget);
      expect(find.text('Message with a spoiler'), findsOneWidget);
      expect(find.textContaining('hidden'), findsNothing);
      expect(find.text('wrong identity'), findsNothing);
      expect(find.text('@eve'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('Unread messages: 1')),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(find.text('alice')).dy,
        lessThan(tester.getTopLeft(find.text('bob')).dy),
      );
      expect(
        tester
            .widget<ListTile>(find.byKey(const ValueKey('chat-bob')))
            .selected,
        isTrue,
      );
      final unreadTab = find.widgetWithText(InboxFolderTab, 'Unread');
      expect(tester.widget<InboxFolderTab>(unreadTab).count, 1);
      expect(
        tester
            .widget<InboxFolderTab>(find.widgetWithText(InboxFolderTab, 'All'))
            .count,
        3,
      );
      await tester.tap(unreadTab);
      await tester.pumpAndSettle();
      expect(find.text('alice'), findsOneWidget);
      expect(find.text('bob'), findsNothing);
      expect(find.text('eve'), findsNothing);
      expect(find.text('Verify device'), findsNothing);
      await tester.tap(find.byTooltip('Chats menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Link devices'));
      await tester.pumpAndSettle();
      expect(find.text('Verify device'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'desktop pane keeps search, folders and the verified active row independent',
    (tester) async {
      var trusted = true, desktop = true, activeKey = 'key-a';
      late StateSetter update;
      final calls = <String>[];
      final chats = [
        for (final name in ['a', 'b'])
          {
            'id': name,
            'peerName': name == 'a' ? 'alice' : 'bob',
            'peerDevice': 'device-$name',
            'peerKey': 'key-$name',
          },
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            drawer: const Drawer(child: Text('Menu destinations')),
            body: StatefulBuilder(
              builder: (_, rebuild) {
                update = rebuild;
                return Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 350,
                    child: AccountHub(
                      desktopPane: desktop,
                      russian: false,
                      profile: {
                        'trustState': 'DEVICE_TRUSTED',
                        'group': 'a',
                        'peerName': 'alice',
                        'peerDevice': 'device-a',
                        'peerKey': activeKey,
                        'chatFolders': {
                          'Team': ['b'],
                        },
                      },
                      api: (route, {data}) async {
                        calls.add(route);
                        return switch (route) {
                          '/v1/users/me' => {
                            'trustState': trusted
                                ? 'DEVICE_TRUSTED'
                                : 'DEVICE_PENDING_TRUST',
                            'userId': 'u',
                          },
                          '/v1/conversations' => chats,
                          _ => [],
                        };
                      },
                      crypto: (_, [args = const {}]) async => {},
                      openChat: (_, _, _, _) async =>
                          fail('Filtering cannot open a chat'),
                      saveProfile: (_) async {},
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('search-chats'));
      final active = find.byKey(const ValueKey('chat-a'));
      expect(find.byType(InboxFolderTab), findsNothing);
      expect(tester.widget<ListTile>(active).selected, isTrue);
      expect(tester.getSize(active).height, lessThan(61));
      expect(
        tester.getCenter(find.text('Team')).dx,
        lessThan(tester.getTopLeft(search).dx),
      );
      final initial = calls.length;
      await tester.enterText(search, 'no_match');
      await tester.pumpAndSettle();
      expect(find.text('No matching chats'), findsOneWidget);
      await tester.enterText(search, '@BOB');
      await tester.pumpAndSettle();
      expect(active, findsNothing);
      expect(find.text('bob'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(active).selected, isTrue);
      await tester.tap(find.text('Team'));
      await tester.pumpAndSettle();
      expect(active, findsNothing);
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      update(() => activeKey = 'changed');
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(active).selected, isFalse);
      expect(calls.length, initial);
      await tester.tap(find.byTooltip('Chats menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New chat'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Main menu'));
      await tester.pumpAndSettle();
      expect(find.text('Menu destinations'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.enterText(search, 'bob');
      update(() => desktop = false);
      await tester.pumpAndSettle();
      expect(search, findsNothing);
      expect(find.text('alice'), findsOneWidget);
      update(() => desktop = true);
      await tester.pumpAndSettle();
      trusted = false;
      await tester.tap(find.byTooltip('Chats menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Main menu'), findsOneWidget);
      expect(find.text('Team'), findsNothing);
      expect(search, findsNothing);
      expect(find.text('alice'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'narrow folder overflow lists names and filters with large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const folder = 'Совместный проект';
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.7)),
            child: child!,
          ),
          home: Scaffold(
            body: AccountHub(
              profile: {
                'trustState': 'DEVICE_TRUSTED',
                'chatFolders': {
                  'Личные': ['a'],
                  folder: ['b'],
                },
              },
              api: (route, {data}) async => switch (route) {
                '/v1/users/me' => {'trustState': 'DEVICE_TRUSTED'},
                '/v1/conversations' => [
                  {'id': 'a', 'peerName': 'alice'},
                  {'id': 'b', 'peerName': 'bob'},
                ],
                _ => [],
              },
              crypto: (_, [args = const {}]) async => {},
              saveProfile: (_) async {},
              openChat: (_, _, _, _) async =>
                  fail('Filtering cannot open a chat'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final menu = find.byTooltip('Другие папки');
      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.text('Непрочитанные'), findsOneWidget);
      await tester.tap(find.text(folder));
      await tester.pumpAndSettle();
      final selected = tester.widget<InboxFolderTab>(
        find.widgetWithText(InboxFolderTab, folder),
      );
      expect(selected.selected, isTrue);
      expect(selected.count, 1);
      expect(find.text('alice'), findsNothing);
      expect(find.text('bob'), findsOneWidget);
      await tester.tap(find.text('Все'));
      await tester.pumpAndSettle();
      expect(find.text('alice'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('narrow inbox supports large text and system back from search', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const name = 'Александра Сергеевна Иванова';
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.7)),
          child: child!,
        ),
        home: Scaffold(
          body: AccountHub(
            profile: {'trustState': 'DEVICE_TRUSTED'},
            crypto: (_, [args = const {}]) async => {},
            api: (route, {data}) async => switch (route) {
              '/v1/users/me' => {
                'trustState': 'DEVICE_TRUSTED',
                'userId': 'me',
              },
              '/v1/conversations' => [
                {'id': 'g', 'peerName': 'alice', 'peerDisplayName': name},
              ],
              _ => [],
            },
            onMute: (_, _) async {},
            saveProfile: (_) async {},
            openChat: (_, _, _, _) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text(name));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Отключить уведомления'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    expect(find.text(name), findsOneWidget);
    expect(
      tester.getSize(find.byType(CircleAvatar)).width,
      greaterThanOrEqualTo(48),
    );
    await tester.tap(find.byTooltip('Поиск по чатам'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('search-chats')),
      'нет совпадений',
    );
    await tester.pump();
    expect(find.text('Чатов не найдено'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(name), findsOneWidget);
    expect(find.byTooltip('Новый чат'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'contacts include archived peers, sort, filter and verify the peer before opening',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final opened = <String>[];
      final cryptoCalls = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountHub(
              russian: false,
              contactsOnly: true,
              profile: {
                'trustState': 'DEVICE_TRUSTED',
                'archivedChats': ['a'],
                'verifiedChats': {
                  'a': {'device': 'd', 'key': 'k', 'name': 'alina'},
                },
              },
              api: (route, {data}) async => switch (route) {
                '/v1/users/me' => {
                  'trustState': 'DEVICE_TRUSTED',
                  'userId': 'me',
                },
                '/v1/conversations' => [
                  {
                    'id': 's',
                    'peerName': 'sasha',
                    'peerDisplayName': 'Саша',
                    'peerKey': 's1',
                    'peerDevice': 'sd',
                  },
                  {
                    'id': 'a',
                    'peerName': 'alina',
                    'peerDisplayName': 'Алина',
                    'peerKey': 'k',
                    'peerDevice': 'd',
                  },
                ],
                _ => [],
              },
              crypto: (op, [args = const {}]) async {
                cryptoCalls.add(op);
                return op == 'peer_key_status' ? {'status': 'matches'} : {};
              },
              saveProfile: (_) async {},
              openChat: (group, device, name, key) async {
                opened.add([group, device, name, key].join('/'));
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Алина')).dy,
        lessThan(tester.getTopLeft(find.text('Саша')).dy),
      );
      expect(find.text('Add contact'), findsOneWidget);
      await tester.tap(find.byTooltip('Search contacts'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('search-chats')),
        '@alin',
      );
      await tester.pump();
      expect(find.text('Саша'), findsNothing);
      await tester.tap(find.text('@alina'));
      await tester.pumpAndSettle();
      expect(opened, ['a/d/alina/k']);
      expect(cryptoCalls, contains('peer_key_status'));
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add contact'));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(TextField, 'Contact username'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('block hides avatar through failed refresh and unblock', (
    tester,
  ) async {
    const group = '00000000-0000-0000-0000-000000000001';
    const version = '00000000-0000-0000-0000-000000000002';
    var blocked = false;
    var directoryReads = 0;
    var failRefresh = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AccountHub(
            russian: false,
            profile: {'trustState': 'DEVICE_TRUSTED'},
            crypto: (_, [args = const {}]) async => {},
            api: (route, {data}) async {
              if (route == '/v1/users/me') {
                return {'trustState': 'DEVICE_TRUSTED', 'userId': 'me'};
              }
              if (route == '/v1/conversations') {
                directoryReads++;
                if (failRefresh) throw StateError('offline');
                return [
                  {
                    'id': group,
                    'peerName': 'alice',
                    'peerKey': 'key',
                    'peerDevice': 'device',
                    'peerPhotoVersion': blocked ? null : version,
                  },
                ];
              }
              if (route == '/v1/chat-requests') {
                return blocked
                    ? []
                    : [
                        {
                          'id': 'request',
                          'username': 'alice',
                          'outgoing': false,
                          'accepted': false,
                        },
                      ];
              }
              if (route.contains('/photo/')) {
                return {'pixels': base64Encode(Uint8List(6912))};
              }
              return [];
            },
            channelApi: (route, {data, method}) async {
              if (method == 'PUT') {
                blocked = true;
                failRefresh = true;
                return null;
              }
              if (method == 'DELETE') {
                blocked = false;
                return null;
              }
              return {'items': <String>[]};
            },
            saveProfile: (_) async {},
            openChat: (_, _, _, _) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CircleAvatar>(find.byType(CircleAvatar).first)
          .foregroundImage,
      isNotNull,
    );
    await tester.ensureVisible(find.byTooltip('Block invitations'));
    await tester.tap(find.byTooltip('Block invitations'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Block invitations').last);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CircleAvatar>(find.byType(CircleAvatar).first)
          .foregroundImage,
      isNull,
    );
    await tester.tap(find.text('Unblock'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CircleAvatar>(find.byType(CircleAvatar).first)
          .foregroundImage,
      isNull,
    );
    await tester.tap(find.text('Close').last);
    await tester.pumpAndSettle();
    expect(directoryReads, greaterThanOrEqualTo(2));
    expect(
      tester
          .widget<CircleAvatar>(find.byType(CircleAvatar).first)
          .foregroundImage,
      isNull,
    );
    expect(find.byKey(const ValueKey('chat-$group')), findsOneWidget);
    failRefresh = false;
    await tester.tap(find.byTooltip('Chats menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CircleAvatar>(find.byType(CircleAvatar).first)
          .foregroundImage,
      isNotNull,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'new chat resolves a normalized username once and retries the same account',
    (tester) async {
      final writes = <Map<String, dynamic>>[];
      final lookups = <Map<String, dynamic>>[];
      final patches = <Map<String, dynamic>>[];
      final removals = <Set<String>>[];
      final savedProfile = <String, dynamic>{'trustState': 'DEVICE_TRUSTED'};
      var owner = '1209225d-58ec-451f-8db5-31a5ff911127';
      final me = Completer<Map>();
      Future<void> build(String active) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AccountHub(
                russian: false,
                profile: {...savedProfile, 'group': active},
                crypto: (_, [args = const {}]) async => {},
                api: (route, {data}) async {
                  if (route == '/v1/users/me') return me.future;
                  if (route == '/v1/chat-requests/resolve' && data != null) {
                    lookups.add(data);
                    return {'recipientAccountId': owner};
                  }
                  if (route == '/v1/chat-requests' && data != null) {
                    writes.add(data);
                    if (writes.length == 1) throw StateError('offline');
                  }
                  return [];
                },
                saveProfile: (_) async => throw StateError('expected delta'),
                saveChanges: (change, removed) async {
                  patches.add(change);
                  removals.add(removed);
                  savedProfile.addAll(change);
                  savedProfile.removeWhere((key, _) => removed.contains(key));
                },
                openChat: (_, _, _, _) async {},
              ),
            ),
          ),
        );
      }

      await build('old-chat');
      await build('new-chat');
      me.complete({'trustState': 'DEVICE_TRUSTED', 'userId': 'me'});
      await tester.pumpAndSettle();
      expect(patches.single, {'userId': 'me'});
      await tester.tap(find.byTooltip('Search chats'));
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('search-chats'));
      await tester.enterText(search, 'not a handle');
      await tester.pumpAndSettle();
      expect(find.textContaining('New chat with'), findsNothing);
      await tester.enterText(search, '@ALICE');
      await tester.pumpAndSettle();
      await tester.tap(find.text('New chat with @alice'));
      await tester.pumpAndSettle();
      expect(find.text('@alice'), findsOneWidget);
      expect(lookups, isEmpty);
      expect(writes, isEmpty);
      await tester.tap(find.text('Send chat request'));
      await tester.pumpAndSettle();
      final originalOwner = owner;
      owner = 'b228eda3-b694-4d07-a70c-eceb000a7c12';
      expect(savedProfile['outgoingRequest'], {
        ...writes.single,
        'username': 'alice',
      });
      await tester.pumpWidget(const SizedBox());
      await build('new-chat');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('New chat'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Contact username'),
        '@ALICE',
      );
      await tester.tap(find.text('Send chat request'));
      await tester.pumpAndSettle();
      expect(lookups, [
        {'username': 'alice'},
      ]);
      expect(writes.first, {
        'id': isA<String>(),
        'recipientAccountId': originalOwner,
      });
      expect(writes.last, writes.first);
      expect(patches.any((patch) => patch.containsKey('group')), isFalse);
      expect(removals.last, {'outgoingRequest'});
      expect(find.widgetWithText(TextField, 'Contact username'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
