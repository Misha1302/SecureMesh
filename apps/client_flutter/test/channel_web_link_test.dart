import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/channel_web_link.dart';
import 'package:securemesh_client/public_channels.dart';

void main() {
  test('builds an HTTPS channel reader link only for public handles', () {
    expect(
      publicChannelWebLink('https://example.org', 'news_2026'),
      'https://example.org/app/channels.html#/c/news_2026',
    );
    expect(
      publicChannelWebLink('https://example.org/', 'news_2026'),
      'https://example.org/app/channels.html#/c/news_2026',
    );
    for (final origin in [
      'http://example.org',
      'https://example.org:8443',
      'https://user@example.org',
      'https://example.org/path',
      'https://example.org?query',
      'not a url',
      '',
    ]) {
      expect(publicChannelWebLink(origin, 'news_2026'), isNull, reason: origin);
    }
    for (final slug in ['ab', 'Bad!', 'has space', 'a' * 33]) {
      expect(
        publicChannelWebLink('https://example.org', slug),
        isNull,
        reason: slug,
      );
    }
    expect(
      publicChannelWebLink(
        'https://example.org',
        'news_2026',
        pagePath: '/../other',
      ),
      isNull,
    );
  });

  testWidgets('owner copies a browser link for a public channel only', (
    tester,
  ) async {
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

    Future<dynamic> api(
      String route, {
      Map<String, dynamic>? data,
      String? method,
    }) async {
      final uri = Uri.parse(route);
      if (uri.path == '/v1/public-channels') {
        return {
          'items': [
            {
              'id': 'public',
              'slug': 'news_2026',
              'title': 'Новости',
              'owner': true,
              'subscribed': false,
            },
            {
              'id': 'private',
              'slug': 'team_room',
              'title': 'Команда',
              'owner': true,
              'inviteOnly': true,
              'subscribed': false,
            },
          ],
          'next': null,
        };
      }
      if (uri.path.endsWith('/posts')) {
        return {
          'items': [],
          'next': null,
          'pinned': null,
          'pinRevision': 0,
        };
      }
      throw StateError('Unexpected route $route');
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PublicChannels(
            api: api,
            russian: true,
            endpoint: 'https://example.org',
            close: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Новости'));
    await tester.pumpAndSettle();
    expect(
      find.text('https://example.org/app/channels.html#/c/news_2026'),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Скопировать ссылку'));
    await tester.tap(find.text('Скопировать ссылку'));
    await tester.pumpAndSettle();
    expect(copied, 'https://example.org/app/channels.html#/c/news_2026');
    expect(
      find.textContaining('без установки и без аккаунта'),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('Назад'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Команда'));
    await tester.pumpAndSettle();
    expect(find.text('Скопировать ссылку'), findsNothing);
    expect(find.textContaining('channels.html'), findsNothing);
  });
}
