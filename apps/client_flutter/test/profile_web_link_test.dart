import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/owner_profile_header.dart';
import 'package:securemesh_client/profile_link.dart';

void main() {
  test('builds an HTTPS profile link only for valid origins and usernames', () {
    expect(
      profileWebLink('https://example.org', 'news_2026'),
      'https://example.org/app/profile.html#/@news_2026',
    );
    expect(
      profileWebLink('https://example.org/', 'abc'),
      'https://example.org/app/profile.html#/@abc',
    );
    expect(
      profileWebLink('https://example.org:8443', 'a' * 32),
      'https://example.org:8443/app/profile.html#/@${'a' * 32}',
    );
    for (final origin in [
      'http://example.org',
      'https://user@example.org',
      'https://example.org/path',
      'https://example.org?query',
      'https://example.org#frag',
      'not a url',
      '',
      'https://${'a' * 320}.org',
    ]) {
      expect(profileWebLink(origin, 'news_2026'), isNull, reason: origin);
    }
    for (final username in ['ab', 'Bad!', 'has space', 'a' * 33, '']) {
      expect(
        profileWebLink('https://example.org', username),
        isNull,
        reason: username,
      );
    }
  });

  testWidgets('owner copies the browser profile link and sees confirmation', (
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
      String path, {
      Map<String, dynamic>? data,
      String? method,
    }) async {
      return switch (path) {
        '/v1/users/me' => {'displayName': 'Test Robot'},
        '/v1/users/me/photo' => {'pixels': null},
        '/v1/users/me/profile-text' => {
          'bio': 'Synthetic bio',
          'status': 'Test status',
        },
        _ => throw StateError('unexpected path'),
      };
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              OwnerProfileHeader(
                russian: false,
                expanded: true,
                username: 'test_owner',
                endpoint: 'https://example.org',
                trusted: true,
                api: api,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('https://example.org/app/profile.html#/@test_owner'),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Profile link'));
    await tester.tap(find.text('Profile link'));
    await tester.pumpAndSettle();
    expect(copied, 'https://example.org/app/profile.html#/@test_owner');
    expect(find.text('Profile link copied'), findsOneWidget);
  });

  testWidgets('hides the profile link when trust or data is invalid', (
    tester,
  ) async {
    Future<dynamic> api(
      String path, {
      Map<String, dynamic>? data,
      String? method,
    }) async {
      return switch (path) {
        '/v1/users/me' => {'displayName': 'Test Robot'},
        '/v1/users/me/photo' => {'pixels': null},
        '/v1/users/me/profile-text' => {'bio': null, 'status': null},
        _ => throw StateError('unexpected path'),
      };
    }

    Future<void> pump({
      required bool trusted,
      required String username,
      required String endpoint,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                OwnerProfileHeader(
                  russian: false,
                  expanded: true,
                  username: username,
                  endpoint: endpoint,
                  trusted: trusted,
                  api: api,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pump(
      trusted: false,
      username: 'test_owner',
      endpoint: 'https://example.org',
    );
    expect(find.text('Profile link'), findsNothing);
    expect(
      find.text('https://example.org/app/profile.html#/@test_owner'),
      findsNothing,
    );

    await pump(
      trusted: true,
      username: 'Bad name',
      endpoint: 'https://example.org',
    );
    expect(find.text('Profile link'), findsNothing);

    await pump(
      trusted: true,
      username: '',
      endpoint: 'https://example.org',
    );
    expect(find.text('Profile link'), findsNothing);

    await pump(
      trusted: true,
      username: 'test_owner',
      endpoint: 'http://example.org',
    );
    expect(find.text('Profile link'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
