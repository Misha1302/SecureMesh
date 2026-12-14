// Render the production ClientApp with synthetic API and local-store responses.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/account_hub.dart';
import 'package:securemesh_client/attachment_transfer.dart';
import 'package:securemesh_client/conversation_drafts.dart';
import 'package:securemesh_client/conversation_timeline.dart';
import 'package:securemesh_client/native.dart';
import 'package:securemesh_client/session.dart';
import 'package:securemesh_client/transport.dart' show WriteGuard;
import 'package:securemesh_client/src/rust/api.dart';

import 'messenger_capture_camera.dart';

const userName = 'alex_morozov';
const displayName = 'Алексей Морозов';
const bio = 'Фотографирую города и собираю маршруты для прогулок.';
final contacts = [
  ('alina', 'Алина Соколова', 'Отлично, встречаемся у входа!', 0),
  ('misha', 'Миша Орлов', 'Посмотри, какой свет на набережной', 2),
  ('lera', 'Лера', 'Поставила в календарь', 1),
  ('denis', 'Денис Ким', 'Спасибо, файл получил', 0),
  ('sonya', 'Соня', 'Как прошла поездка?', 0),
  ('pavel', 'Павел Серов', 'Договорились, до завтра', 0),
  ('ira', 'Ира Левина', 'Увидимся в читальном зале', 0),
  ('tema', 'Артём', 'Нашёл маршрут покороче', 3),
  ('vera', 'Вера Литвинова', 'Прислала тебе эскиз', 0),
  ('anton', 'Антон', 'Это было здорово!', 0),
  if (Platform.environment['MESH_CAPTURE_DESKTOP'] == '1') ...[
    ('zoya', 'Зоя Белова', 'Буду у цветочного киоска', 0),
    ('igor', 'Игорь Павлов', 'Нужен снимок в полном размере?', 1),
    ('katya', 'Катя', 'Пришлю маршрут вечером', 0),
    ('tanya', 'Таня Котова', 'Наконец нашла эту книгу', 0),
    ('roma', 'Роман', 'Запомним это место', 0),
  ],
];
const conversation = [
  (false, 'Привет! Ты уже видел программу выставки?'),
  (true, 'Да, там целый зал про городскую фотографию.'),
  (false, 'И ещё фотографии старых дворов. Хочу туда попасть.'),
  (true, 'Я тоже. Давай в выходные?'),
  (false, 'Суббота подойдёт. Билеты ещё есть.'),
  (true, 'Взял два на 15:00.'),
  (false, 'После выставки можно пройтись до набережной.'),
  (true, 'Хорошая идея, возьму фотоаппарат.'),
  (false, 'Отлично, встречаемся у входа!'),
];
int chatTime(int minutes) {
  final today = DateTime.now();
  return DateTime(
    today.year,
    today.month,
    today.day,
    14,
    minutes,
  ).millisecondsSinceEpoch;
}

String fixturePeerKey(int index) =>
    base64Encode(List.generate(32, (n) => (index + n) % 256));

String groupId(int index) =>
    '00000000-0000-4000-8000-${(index + 1).toString().padLeft(12, '0')}';

// Synthetic RGB thumbnails travel through the same endpoint and bitmap decoder
// as uploaded avatars. All pixels are generated from these three small palettes.
String landscape(int variation) {
  const palettes = [
    [0xffc2aa, 0xffe6b7, 0x78667d, 0x43566d],
    [0x95c1ce, 0xf0d2a4, 0x58849a, 0x284f64],
    [0xa6c6b8, 0xf9dd9e, 0x828d70, 0x456457],
  ];
  final colors = palettes[variation % palettes.length];
  final pixels = BytesBuilder();
  for (var y = 0; y < 48; y++) {
    for (var x = 0; x < 48; x++) {
      final sun = (x - 30) * (x - 30) + (y - 14) * (y - 14) < 34;
      final near = 36 - ((x + variation * 5) % 46 - 20).abs() ~/ 3;
      final far = 20 + ((x + variation * 9) % 37 - 18).abs() ~/ 2;
      final color =
          colors[y > near
              ? 3
              : y > far
              ? 2
              : sun
              ? 1
              : 0];
      pixels.add([color >> 16, (color >> 8) & 255, color & 255]);
    }
  }
  return base64Encode(pixels.takeBytes());
}

class FixtureStore extends Fake implements NativeClient {
  @override
  Future<String> execute({required String request}) async {
    final op = jsonDecode(request)['op'];
    if (op == 'conversation_previews') {
      return jsonEncode({
        'previews': {
          for (final (index, contact) in contacts.indexed)
            groupId(index): {
              'text': contact.$3,
              'own': index == 2,
              'localTimeMs': chatTime(38 - index * 6),
              'unread': contact.$4,
            },
        },
      });
    }
    if (op == 'peer_key_status') return jsonEncode({'status': 'matches'});
    // The client pushes the directory's message-block state on every refresh; the core
    // answers {} whenever there is no trusted handoff owner (nearby.rs). The fixture has
    // no such owner, so it must answer the same way instead of throwing, otherwise every
    // refresh fails and the capture renders the offline banner and usernames.
    if (op == 'observe_message_blocks') return '{}';
    if (op == 'lock' || op == 'profile_put' || op == 'mark_seen') return '{}';
    throw StateError('Unexpected fixture command $op');
  }

  @override
  void dispose() {}
}

class FixtureSession extends Fake implements AccountSession {
  @override
  Future<dynamic> request(
    String route, {
    Map<String, dynamic>? data,
    String? method,
    String? notFoundCode,
    Future<void> Function()? beforeWrite,
    WriteGuard? guard,
    bool retried = false,
  }) async {
    if (beforeWrite != null) await beforeWrite();
    if (route ==
        '/v1/conversations/${groupId(0)}/profile-text/${groupId(100)}') {
      return {'bio': 'Люблю пешие прогулки и выставки.'};
    }
    if (route.contains('/photo/')) {
      final group = route.split('/')[3];
      final index = contacts.indexed
          .firstWhere((e) => groupId(e.$1) == group)
          .$1;
      return {'pixels': landscape(index)};
    }
    return switch (route) {
      '/v1/users/me' => {
        'trustState': 'DEVICE_TRUSTED',
        'userId': 'self',
        'deviceId': 'local',
        'username': userName,
        'displayName': displayName,
      },
      '/v1/users/me/photo' => {'pixels': landscape(1)},
      '/v1/users/me/profile-text' => {
        'revision': 1,
        'bio': bio,
        'status': '',
        'visibleToPeers': true,
      },
      '/v1/devices' => [
        {
          'id': 'local',
          'name': 'Мой Android',
          'trustState': 'DEVICE_TRUSTED',
          'isCurrent': true,
        },
      ],
      '/v1/conversations' => [
        for (final (i, c) in contacts.indexed)
          {
            'id': groupId(i),
            if (i == 0 || i == 2 || i == 4) 'peerPhotoVersion': groupId(20 + i),
            'peerName': c.$1,
            'peerDisplayName': c.$2,
            'peerKey': fixturePeerKey(i),
            'peerDevice': groupId(100 + i),
          },
      ],
      '/v1/chat-requests' => [
        if (Platform.environment['MESH_CAPTURE_REQUESTS'] == '1') ...[
          {
            'id': 'outgoing',
            'username': 'katya',
            'outgoing': true,
            'accepted': true,
          },
          {
            'id': 'incoming',
            'username': 'roma',
            'outgoing': false,
            'accepted': true,
            'recipientDevice': 'local',
          },
        ],
      ],
      '/v1/crypto/welcomes' || '/v1/roster/welcomes' => [],
      _ => throw StateError('Unexpected fixture route $route'),
    };
  }

  @override
  void close() {}
}

class UnusedBlobTransport extends Fake implements BlobTransport {
  @override
  void close() {}
}

class CaptureBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get disableShadows => false;
}

void main() {
  CaptureBinding();
  final desktop = Platform.environment['MESH_CAPTURE_DESKTOP'] == '1';
  final testName = desktop
      ? 'desktop search and conversation coexist'
      : 'capture Russian inbox and conversation';
  final variant = desktop
      ? const TargetPlatformVariant({
          TargetPlatform.linux,
          TargetPlatform.windows,
        })
      : TargetPlatformVariant.only(TargetPlatform.android);
  testWidgets(testName, (tester) async {
    final env = Platform.environment;
    final target = Directory(env['MESH_CAPTURE_DIR']!);
    final fonts = Directory(
      '${env['FLUTTER_ROOT']!}/bin/cache/artifacts/material_fonts',
    );
    tester.view.physicalSize = desktop
        ? const Size(1280, 800)
        : const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.alwaysUse24HourFormatTestValue = true;
    addTearDown(tester.platformDispatcher.clearAlwaysUse24HourTestValue);

    await tester.runAsync(() async {
      await target.create(recursive: true);
      if (env['MESH_CAPTURE_SECTIONS'] == '1') {
        for (final (family, variable) in [
          ('Noto Color Emoji', 'MESH_CAPTURE_EMOJI_FONT'),
          ('monospace', 'MESH_CAPTURE_MONO_FONT'),
        ]) {
          final path = env[variable];
          if (path == null) throw StateError('Set $variable to a font file');
          final bytes = await File(path).readAsBytes();
          await (FontLoader(
            family,
          )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
        }
      }
      for (final family in [
        'Roboto',
        'Ahem',
        if (desktop && defaultTargetPlatform == TargetPlatform.windows)
          'Segoe UI',
        'MaterialIcons',
      ]) {
        final loader = FontLoader(family);
        for (final name
            in family == 'MaterialIcons'
                ? ['MaterialIcons-Regular.otf']
                : [
                    'Roboto-Regular.ttf',
                    'Roboto-Medium.ttf',
                    'Roboto-Bold.ttf',
                  ]) {
          final data = await File('${fonts.path}/$name').readAsBytes();
          loader.addFont(Future.value(ByteData.sublistView(data)));
        }
        await loader.load();
      }
    });

    final captureKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: captureKey,
        child: ClientApp(videoCaptureAvailable: !desktop),
      ),
    );
    final dynamic state = tester.state(find.byType(ClientApp));
    Future<void> save(String name) async {
      expect(tester.takeException(), isNull);
      final boundary =
          captureKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: desktop ? 1 : 2);
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('${target.path}/$name.png').writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
        image.dispose();
      });
    }

    final theme = env['MESH_CAPTURE_LIGHT'] == '1'
        ? ThemeMode.light
        : ThemeMode.dark;
    if (!desktop && env['MESH_CAPTURE_ENTRY'] == '1') {
      state.setState(() {
        state.theme = theme;
        state.ru = true;
      });
      await tester.pumpAndSettle();
      await save('welcome');
      await tester.tap(find.text('Создать аккаунт'));
      await tester.pumpAndSettle();
      expect(find.text('Шаг 1 из 3'), findsOneWidget);
      await save('create');
      if (const String.fromEnvironment('SECUREMESH_API_ORIGIN').isNotEmpty) {
        Future<void> enter(String label, String example) => tester.enterText(
          find.widgetWithText(TextFormField, label),
          example,
        );
        Future<void> next(int step) async {
          await tester.tap(find.text('Продолжить'));
          await tester.pumpAndSettle();
          expect(find.text('Шаг $step из 3'), findsOneWidget);
        }

        await enter('Имя в профиле', displayName);
        await enter('Имя для поиска', userName);
        await next(2);
        await save('signup-email');
        await enter('Электронная почта', 'alex@example.test');
        await next(3);
        await save('signup-security');
        await tester.tap(find.text('Уже есть аккаунт'));
        await tester.pumpAndSettle();
        await save('login');
      }
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      return;
    }
    final profile = <String, dynamic>{
      'username': userName,
      'displayName': displayName,
      'bio': bio,
      'endpoint': 'https://mesh.example.test',
      'deviceId': 'local',
      'userId': 'self',
      'trustState': 'DEVICE_TRUSTED',
      'verifiedChats': {
        for (final (i, c) in contacts.indexed)
          groupId(i): {
            'name': c.$1,
            'key': fixturePeerKey(i),
            'device': groupId(100 + i),
          },
      },
      'pinnedChats': [groupId(0)],
      'chatFolders': {
        'Личные': [groupId(0), groupId(2), groupId(4)],
        'Работа': [groupId(3), groupId(5)],
      },
    };
    state.setState(() {
      state.store = FixtureStore();
      state.session = FixtureSession();
      state.profile = profile;
      state.theme = theme;
      state.ru = true;
      state.online = true;
      state.connectionState = 'connected';
    });
    await tester.pumpAndSettle();
    expect(find.text(contacts.first.$2), findsOneWidget);
    Future<void> waitForAvatars() async {
      final faces = <ImageProvider>[
        for (final avatar in tester.widgetList<CircleAvatar>(
          find.byType(CircleAvatar),
        )) ...[?avatar.foregroundImage, ?avatar.backgroundImage],
      ];
      await tester.runAsync(() async {
        final context = tester.element(find.byType(Scaffold).first);
        await Future.wait(faces.map((image) => precacheImage(image, context)))
            .timeout(const Duration(seconds: 10));
      });
      await tester.pumpAndSettle();
    }

    if (env['MESH_CAPTURE_REQUESTS'] == '1') {
      final summary = find.byKey(const ValueKey('chat-request-summary'));
      expect(summary, findsOneWidget);
      expect(find.textContaining('@katya'), findsOneWidget);
      await waitForAvatars();
      await save('requests-collapsed');
      await tester.tap(summary);
      await tester.pumpAndSettle();
      expect(find.text('Создать чат'), findsOneWidget);
      expect(find.textContaining('пока @roma'), findsOneWidget);
      await save('requests');
      await tester.pumpWidget(const SizedBox());
      return;
    }
    final rowAvatars = find.descendant(
      of: find.byType(ListTile),
      matching: find.byType(CircleAvatar),
    );
    expect(
      tester
          .widgetList<CircleAvatar>(rowAvatars)
          .where((avatar) => avatar.foregroundImage != null),
      hasLength(3),
    );
    await waitForAvatars();
    if (!desktop) await save('inbox');
    if (!desktop && env['MESH_CAPTURE_SECTIONS'] == '1') {
      await tester.tap(find.byTooltip('Профиль · ${contacts.first.$2}'));
      await tester.pumpAndSettle();
      expect(find.text('Профиль собеседника'), findsOneWidget);
      expect(find.text('Ключ устройства проверен'), findsOneWidget);
      await waitForAvatars();
      await save('contact-profile');
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.longPress(find.text(contacts.first.$2));
      await tester.pumpAndSettle();
      await tester.tap(find.text(contacts[1].$2));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Отменить выбор'), findsOneWidget);
      await save('inbox-selection');
      await tester.tap(find.byTooltip('Отменить выбор'));
      await tester.pumpAndSettle();
      for (final (label, filename, index) in [
        ('Контакты', 'contacts', 1),
        ('Настройки', 'settings', 2),
        ('Профиль', 'profile', 3),
        ('Чаты', 'inbox', 0),
      ]) {
        final destination = find.text(label).hitTestable().last;
        await tester.tap(destination);
        await tester.pumpAndSettle();
        expect(state.tab, index);
        if (index == 0) continue;
        expect(
          find.text(index == 1 ? contacts.first.$2 : displayName),
          findsOneWidget,
        );
        if (index == 3) expect(find.text(bio), findsOneWidget);
        await waitForAvatars();
        await save(filename);
      }
    }

    final drafts = ConversationDrafts(
      state.composer,
      (_, _) async => {'text': ''},
      () {},
    );
    await drafts.select(groupId(0));
    state.setState(() {
      state.drafts = drafts;
      state.profile = <String, dynamic>{
        ...profile,
        'group': groupId(0),
        'peerDevice': groupId(100),
        'peerKey': fixturePeerKey(0),
        'peerName': contacts.first.$1,
        'trustConfirmed': true,
      };
      state.attachments = PrivateAttachments(
        groupId(0),
        (_, _) async => {},
        UnusedBlobTransport(),
        () {},
      );
      state.pinnedMessage = <String, dynamic>{
        'group': groupId(0),
        'id': 'message-5',
        'own': true,
        'text': conversation[5].$2,
      };
      state.messages = [
        if (desktop)
          for (final (i, text) in [
            'В прошлом году мы пропустили эту выставку.',
            'Помню. Тогда мы как раз были в поездке.',
            'На этот раз уже есть афиша. В субботу после обеда будет открыта и мастерская во втором корпусе.',
            'Посмотрю завтра, спасибо!',
          ].indexed)
            {
              'id': 'earlier-$i',
              'sender': i.isOdd ? 'local' : groupId(100),
              'own': i.isOdd,
              'text': text,
              'status': i.isOdd ? 'delivered' : 'received',
              'localTimeMs':
                  chatTime(20 + i) - const Duration(days: 1).inMilliseconds,
            },
        for (final (i, m) in conversation.indexed)
          <String, dynamic>{
            'id': 'message-$i',
            'sender': m.$1 ? 'local' : groupId(100),
            'own': m.$1,
            'text': m.$2,
            if (i == 7) 'replyTo': {'id': 'message-6', 'sender': groupId(100)},
            'status': m.$1 ? 'delivered' : 'received',
            'localTimeMs': chatTime(30 + i),
          },
      ];
    });
    await tester.pumpAndSettle();
    final ScrollController scroll = state.chatScroll;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    await waitForAvatars();
    final lastBubble = find.descendant(
      of: find.byType(ConversationTimeline),
      matching: find.text(conversation.last.$2),
    );
    expect(lastBubble.hitTestable(), findsOneWidget);
    if (desktop) {
      final sidebar = find.byType(AccountHub);
      final search = find.byKey(const ValueKey('search-chats'));
      final folder = find.descendant(
        of: sidebar,
        matching: find.text('Работа'),
      );
      final visiblePeer = find.descendant(
        of: sidebar,
        matching: find.text(contacts[1].$2),
      );
      final otherPeer = find.descendant(
        of: sidebar,
        matching: find.text(contacts[3].$2),
      );
      for (final width in [1280.0, 760.0]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
        expect(search.hitTestable(), findsOneWidget);
        expect(folder.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(folder).center.dx,
          lessThan(tester.getRect(search).left),
        );
        expect(
          tester.getRect(search).right,
          lessThanOrEqualTo(
            tester.getRect(find.byType(ConversationTimeline)).left,
          ),
        );
        expect(
          lastBubble.hitTestable(),
          findsOneWidget,
          reason:
              '${defaultTargetPlatform.name} at $width, offset ${scroll.offset}/${scroll.position.maxScrollExtent}',
        );
        if (defaultTargetPlatform == TargetPlatform.linux) {
          await save(width == 1280 ? 'desktop-linux' : 'desktop-linux-760');
        }
        await tester.enterText(search, 'Миша');
        await tester.pumpAndSettle();
        expect(visiblePeer.hitTestable(), findsOneWidget);
        expect(otherPeer, findsNothing);
        expect(lastBubble.hitTestable(), findsOneWidget);
        await tester.enterText(search, '');
        await tester.pumpAndSettle();
        expect(otherPeer.hitTestable(), findsOneWidget);
        await tester.tap(folder);
        await tester.pumpAndSettle();
        expect(visiblePeer, findsNothing);
        expect(otherPeer.hitTestable(), findsOneWidget);
        expect(lastBubble.hitTestable(), findsOneWidget);
        await tester.tap(
          find.descendant(of: sidebar, matching: find.text('Все')),
        );
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('Главное меню'));
      await tester.pumpAndSettle();
      final contactsDestination = find.descendant(
        of: find.byType(Drawer),
        matching: find.text('Контакты'),
      );
      await tester.tap(contactsDestination);
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsNothing);
      final globalRail = find.byType(NavigationRail);
      expect(globalRail, findsOneWidget);
      await tester.tap(
        find.descendant(of: globalRail, matching: find.text('Чаты')),
      );
      await tester.pumpAndSettle();
      expect(state.tab, 0);
      expect(
        lastBubble.hitTestable(),
        findsOneWidget,
        reason:
            'after returning from Contacts, group=${state.profile['group']}, offset=${scroll.hasClients ? '${scroll.offset}/${scroll.position.maxScrollExtent}' : 'detached'}',
      );
      await tester.pumpWidget(const SizedBox());
      return;
    }
    await save('conversation');
    state.setState(() {
      state.messages[7]['status'] = 'held';
      state.messages[7]['group'] = groupId(0);
    });
    await tester.pumpAndSettle();
    const draftAction = 'Скопировать в черновик';
    expect(
      find.widgetWithText(TextButton, draftAction).hitTestable(),
      findsOneWidget,
    );
    await save('held-inline');
    await tester.longPress(find.text(conversation[7].$2));
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(MenuItemButton, draftAction).hitTestable(),
      findsOneWidget,
    );
    expect(find.text('Повторить отправку очереди'), findsNothing);
    expect(find.text('Ответить'), findsNothing);
    await save('held-message');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    state.setState(() => state.messages[7]['status'] = 'delivered');
    await tester.pumpAndSettle();
    if (env['MESH_CAPTURE_SECTIONS'] == '1') {
      await captureVideoStates(tester, save);
      await tester.longPress(find.text(conversation.last.$2));
      await tester.pumpAndSettle();
      expect(find.text('Выделить').hitTestable(), findsOneWidget);
      // The committed frame silently stopped matching the product once forward
      // shipped: the menu gained a row and nothing here noticed. Assert the row
      // that the capture is supposed to prove, not only a row that predates it.
      expect(find.text('Переслать').hitTestable(), findsOneWidget);
      await save('message-menu');
    }
    await tester.pumpWidget(const SizedBox());
  }, variant: variant);
}
