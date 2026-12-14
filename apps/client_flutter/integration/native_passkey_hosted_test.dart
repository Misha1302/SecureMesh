// Flutter-hosted test. The Python fixture supplies a real CTAP2 authenticator via stdio.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';

import 'account_recovery_hosted_test.dart' show recoveryCode;

import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/native.dart';
import 'package:securemesh_client/native_passkeys.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  final fresh = Platform.environment.containsKey('SECUREMESH_TEST_SIGNUP');
  testWidgets(
    fresh
        ? 'create an account with a passkey and resume interrupted registration'
        : 'enroll in Settings and return to the same vault with a passkey',
    (tester) async {
      final env = Platform.environment;
      final previous = HttpOverrides.current;
      HttpOverrides.global = _LocalHttp();
      addTearDown(() => HttpOverrides.global = previous);
      final authenticator = (await tester.runAsync(
        () => Process.start(
          env['SECUREMESH_TEST_PLAYWRIGHT_PYTHON'] ?? 'python3',
          [env['SECUREMESH_AUTHENTICATOR_SCRIPT']!, '--authenticator'],
        ),
      ))!;
      final responses = StreamIterator(
        authenticator.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter()),
      );
      addTearDown(() {
        authenticator.kill();
      });
      final methods = <String>[];
      var cancelRemoval = false;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(nativePasskeyChannel, (call) async {
        if (call.method == 'origin') return env['SECUREMESH_API_ORIGIN'];
        methods.add(call.method);
        if (cancelRemoval || (fresh && methods.length == 1)) {
          cancelRemoval = false;
          throw PlatformException(code: 'PASSKEY_CANCELLED');
        }
        authenticator.stdin.writeln(
          jsonEncode({
            'method': call.method,
            'options': jsonDecode(call.arguments['requestJson'] as String),
          }),
        );
        if (!await responses.moveNext()) {
          throw StateError('Authenticator stopped');
        }
        return responses.current;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(nativePasskeyChannel, null),
      );
      tester.view.physicalSize = const Size(1100, 1550);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Future<void> waitFor(Finder control, {bool visible = true}) async {
        for (var i = 0; i < 300; i++) {
          if (control.evaluate().isNotEmpty == visible) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
        fail(
          'Expected screen did not appear: ${control.describeMatch(Plurality.zero)}',
        );
      }

      Future<void> tap(String label) async {
        final item = find.text(label);
        await waitFor(item);
        await tester.ensureVisible(item);
        await tester.tap(item);
        await tester.pump();
      }

      Future<void> setupAction(String label) async {
        final action = find.widgetWithText(FilledButton, label).hitTestable();
        await waitFor(action);
        for (
          var i = 0;
          tester.widget<FilledButton>(action).onPressed == null && i < 80;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.tap(action);
        await tester.pump();
      }

      Future<void> unlock() async {
        final input = find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              w.enabled == true &&
              w.decoration?.labelText == 'Store passphrase',
        );
        await waitFor(input);
        await tester.enterText(input, env['SECUREMESH_TEST_LOCAL_PASSWORD']!);
        await tap('Unlock profile');
      }

      Future<void> start() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(const ClientApp());
        await tap('RU / EN');
      }

      await start();
      if (fresh) {
        final name = env['SECUREMESH_TEST_SIGNUP']!;
        final email = '$name@securemesh.test';
        await tap('Create account');
        await tester.pumpAndSettle();
        Future<void> enter(String label, String value) async {
          final field = find.widgetWithText(TextFormField, label);
          await waitFor(field);
          await tester.ensureVisible(field);
          await tester.enterText(field, value);
        }

        await enter('Name on profile', 'Passkey user');
        await enter('Username', name);
        await tap('Continue');
        await enter('Email', email);
        await tap('Continue');
        await enter(
          'Local vault passphrase',
          env['SECUREMESH_TEST_LOCAL_PASSWORD']!,
        );
        expect(find.text('Account password'), findsNothing);
        await tap('I saved my local vault passphrase');
        await tap('Create account');
        await waitFor(find.text('Email verification code'));
        // Close and return through the ordinary profile picker before verifying.
        await start();
        await tap('Open a saved profile');
        await unlock();
        final codeField = find.widgetWithText(
          TextFormField,
          'Email verification code',
        );
        await waitFor(codeField);
        final code = (await tester.runAsync(
          () => recoveryCode(email, subject: 'verification'),
        ))!;
        await tester.enterText(codeField, code);
        // Rebuild the button after the previously empty field becomes valid.
        await tester.pump();
        await setupAction('Verify email');
        final incomplete = find.text(
          'Passkey setup is unfinished. Your profile is saved. Check your connection and continue on this device.',
        );
        await waitFor(incomplete);
        // API committed email verification before the fixture dropped the reply.
        await start();
        await tap('Open a saved profile');
        await unlock();
        await setupAction('Continue sign-in');
        await waitFor(incomplete);
        expect(methods, ['create']); // User cancelled their first OS prompt.
        await start();
        await tap('Open a saved profile');
        await unlock();
        await setupAction('Finish signing in');
        await waitFor(incomplete);
        expect(methods, ['create', 'create']);
        // The API committed enrollment before dropping the reply. Prove the
        // already-created credential before discarding the encrypted bootstrap.
        await start();
        await tap('Open a saved profile');
        await unlock();
        await setupAction('Finish signing in');
        await waitFor(find.text('Finish signing in'), visible: false);
        await tester.pumpAndSettle();
      } else {
        await tap('Open a saved profile');
        await unlock();
      }
      await waitFor(find.text('Chats'));
      Future<void> settings() async {
        final menu = find.byTooltip('Main menu').hitTestable();
        if (menu.evaluate().isNotEmpty) {
          await tester.tap(menu);
          await tester.pumpAndSettle();
        }
        final settings = find
            .descendant(
              of: find.byWidgetPredicate(
                (w) => w is NavigationRail || w is Drawer,
              ),
              matching: find.text('Settings'),
            )
            .hitTestable();
        await waitFor(settings);
        await tester.tap(settings);
      }

      await settings();
      await tap('Devices');
      if (!fresh) {
        await tap('Add a passkey');
        await tap('Continue');
        await waitFor(find.text('Passkey added.'));
        await tap('Manage passkeys');
        await waitFor(find.text('My passkey'));
        await tester.tap(find.byTooltip('Revoke passkey'));
        await tester.pump();
        await tester.tap(find.byTooltip('Confirm revocation'));
        await tester.pump();
        await waitFor(find.text('No saved passkeys.'));
        await waitFor(find.text('Passkey added.'), visible: false);
        await tap('Manage passkeys');
        await tap('Add a passkey');
        await tap('Continue');
        await waitFor(find.text('Passkey added.'));
        await tap('Manage passkeys');
        await waitFor(find.text('My passkey'));
      }
      await tap('Sign out on this device');
      await unlock();
      await tap('Sign in with a passkey');
      await waitFor(find.text('Chats'));
      await waitFor(find.byType(AlertDialog), visible: false);
      expect(methods, ['create', 'create', if (fresh) 'get', 'get']);
      if (fresh) {
        await settings();
        await tap('Advanced');
        await tap('Delete lab account');
        await waitFor(find.text('Confirm deletion with your passkey.'));
        final submit = find.widgetWithText(FilledButton, 'Delete account');
        expect(tester.widget<FilledButton>(submit).onPressed, isNull);
        expect(
          find.widgetWithText(TextField, 'Account password'),
          findsNothing,
        );
        await tap('Confirm permanent removal');
        cancelRemoval = true;
        await tap('Delete account');
        await waitFor(
          find.byWidgetPredicate(
            (w) =>
                w is FilledButton &&
                w.onPressed != null &&
                w.child is Text &&
                (w.child as Text).data == 'Delete account',
          ),
        );
        expect(
          find.text('Confirm deletion with your passkey.'),
          findsOneWidget,
        );
        expect(
          find.text(
            'Removal was not confirmed. Check the connection and try again.',
          ),
          findsNothing,
        );
        await tap('Delete account');
        await waitFor(
          find.text(
            'Removal was not confirmed. Check the connection and try again.',
          ),
        );
        // Exit this client with the committed deletion still unacknowledged.
        // The Python fixture launches a fresh Flutter process for local cleanup.
        expect(methods, ['create', 'create', 'get', 'get', 'get', 'get']);
      }
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump(const Duration(seconds: 31));
    },
  );
}
