import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/account_recovery.dart';
import 'package:securemesh_client/transport.dart';

void main() {
  Future<void> checkRecovery(
    WidgetTester tester,
    int credentialVersion, {
    bool lostReply = false,
  }) async {
    final endpoint = Uri.parse('https://chat.example.test:8443');
    final token = List.filled(64, 'a').join();
    const newPassword = 'new recovery passphrase';
    final calls = <(String, Map<String, dynamic>?)>[];
    var accepted = false;
    await tester.pumpWidget(
      MaterialApp(
        home: AccountRecoveryPage(
          endpoint: endpoint,
          initialUsername: '@Alice_42',
          russian: false,
          credentialVersion: credentialVersion,
          request: (path, {data, token, notFoundCode}) async {
            calls.add((path, data));
            if (path.endsWith('/complete') && accepted && lostReply) {
              throw ApiFailure(502, 'HTTP_REJECTED');
            }
            if (path.endsWith('/complete') && !accepted) {
              throw ApiFailure(400, 'INVALID_RECOVERY');
            }
          },
          derive:
              ({
                required version,
                required endpoint,
                required username,
                required password,
              }) async {
                expect(version, credentialVersion);
                expect(endpoint.origin, 'https://chat.example.test:8443');
                expect(username, 'alice_42');
                expect(password, newPassword);
                return version == 1
                    ? {'password': password}
                    : {'credential': 'derived-test-credential'};
              },
        ),
      ),
    );
    Future<void> fill(String label, String value) async {
      final field = find.widgetWithText(TextFormField, label);
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
    }

    Future<void> tap(String label) async {
      final button = find.text(label);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    expect(find.textContaining('does not restore chats'), findsOneWidget);
    expect(find.textContaining('trusted device'), findsOneWidget);
    await fill('Account email', 'alice@example.test');
    await tap('Email me a recovery code');
    expect(calls.single.$1, '/v1/auth/recovery/request');
    expect(calls.single.$2, {'email': 'alice@example.test'});
    await fill('Recovery code', token);
    await fill('New account password', newPassword);
    await fill('Confirm new password', 'mistyped password');
    await tap('Change account password');
    expect(find.text('The passwords do not match.'), findsOneWidget);
    expect(calls.length, 1);
    await fill('Confirm new password', newPassword);
    await tap('Change account password');
    expect(
      find.textContaining('code or username did not match'),
      findsOneWidget,
    );
    accepted = true;
    await tap('Change account password');
    if (lostReply) {
      expect(
        find.textContaining('The server did not confirm the reset'),
        findsOneWidget,
      );
      expect(find.text('Account password changed.'), findsNothing);
      expect(find.byType(TextFormField), findsNothing);
      expect(find.text('Change account password'), findsNothing);
      expect(calls.where((call) => call.$1.endsWith('/complete')).length, 2);
      await tap('Request another code');
      expect(find.text('Account email'), findsOneWidget);
      expect(
        calls.length,
        3,
      ); // Requesting a new code requires an explicit submission.
      await tap('I already have a code');
      for (final field in tester.widgetList<TextFormField>(
        find.byType(TextFormField),
      )) {
        expect(field.controller!.text.isEmpty, isTrue);
      }
      return;
    }
    expect(find.text('Account password changed.'), findsOneWidget);
    expect(find.textContaining('original profile'), findsOneWidget);
    expect(find.byType(TextFormField), findsNothing);
    expect(calls.last.$1, '/v$credentialVersion/auth/recovery/complete');
    expect(calls.last.$2, {
      'username': 'alice_42',
      'token': token,
      if (credentialVersion == 2)
        'credential': 'derived-test-credential'
      else
        'password': newPassword,
    });
    if (credentialVersion == 2) {
      expect(calls.toString(), isNot(contains(newPassword)));
    }
  }

  testWidgets(
    'unconfirmed completion offers sign-in or a fresh code and clears all submitted secrets',
    (tester) => checkRecovery(tester, 2, lostReply: true),
  );

  for (final version in [1, 2]) {
    testWidgets(
      'recovery sends the selected account credential v$version',
      (tester) => checkRecovery(tester, version),
    );
  }
}
