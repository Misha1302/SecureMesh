// Run through tests/integration/native_account_recovery.py against real HTTPS and SQLCipher.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/native.dart';
import 'package:securemesh_client/src/rust/api.dart';

import 'account_recovery_hosted_test.dart' show recoveryCode;

class _LocalHttp extends HttpOverrides {}

void main() {
  testWidgets(
    'same-device sign-in reuses the saved profile across password reset and logout',
    (tester) async {
      final env = Platform.environment;
      final previous = HttpOverrides.current;
      HttpOverrides.global = _LocalHttp();
      addTearDown(() => HttpOverrides.global = previous);
      tester.view.physicalSize = const Size(1100, 1550);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Future<void> waitFor(Finder control, {bool visible = true}) async {
        for (var i = 0; i < 350; i++) {
          if (control.evaluate().isNotEmpty == visible) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 35)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        final known = [
          'Unlock profile',
          'Could not unlock this profile. Check the path and passphrase.',
          'Sign in again',
          'Sign in',
          'Chats',
          'Devices',
          'Settings',
          'Your session ended. Your message queue is saved.',
        ];
        fail(
          'Control visibility did not reach $visible; present: ${known.where((text) => find.text(text).evaluate().isNotEmpty).join(', ')}',
        );
      }

      Future<Map> profile() async => (await tester.runAsync(() async {
        final store = await NativeClient.open(
          path: env['SECUREMESH_TEST_PROFILE']!,
          passphrase: env['SECUREMESH_TEST_LOCAL_PASSWORD']!,
        );
        try {
          return jsonDecode(await store.execute(request: '{"op":"profile"}'))
              as Map;
        } finally {
          store.dispose();
        }
      }))!;

      Future<void> unlockAndSignIn({bool forgotPassword = false}) async {
        final unlock = find.widgetWithText(TextField, 'Store passphrase');
        await waitFor(unlock);
        await waitFor(find.text('Choose a profile'), visible: false);
        await waitFor(
          find.byWidgetPredicate(
            (w) =>
                w is TextField &&
                w.enabled == true &&
                w.decoration?.labelText == 'Store passphrase',
          ),
        );
        await tester.enterText(unlock, env['SECUREMESH_TEST_LOCAL_PASSWORD']!);
        await tester.tap(find.text('Unlock profile'));
        final password = find.widgetWithText(TextField, 'Account password');
        await waitFor(password);
        var accountPassword = env['SECUREMESH_TEST_RECOVERY_PASSWORD']!;
        if (forgotPassword) {
          accountPassword = env['SECUREMESH_TEST_NEXT_PASSWORD']!;
          final email = env['SECUREMESH_TEST_RECOVERY_EMAIL']!;
          final previousCode = (await tester.runAsync(
            () => recoveryCode(email),
          ))!;
          await tester.tap(find.text('Forgot your account password?'));
          await tester.pumpAndSettle();
          final name = tester.widget<TextField>(
            find.widgetWithText(TextField, 'Account username'),
          );
          expect(name.readOnly, isTrue);
          expect(name.controller!.text, env['SECUREMESH_TEST_RECOVERY_USER']);
          Future<void> fill(String label, String value) async {
            final field = find.widgetWithText(TextFormField, label);
            await tester.ensureVisible(field);
            await tester.enterText(field, value);
          }

          await fill('Account email', email);
          await tester.tap(find.text('Email me a recovery code'));
          await waitFor(find.text('Recovery code'));
          final code = (await tester.runAsync(
            () => recoveryCode(email, exclude: previousCode),
          ))!;
          await fill('Recovery code', code);
          await fill('New account password', accountPassword);
          await fill('Confirm new password', accountPassword);
          await tester.tap(find.text('Change account password'));
          await waitFor(find.text('Back to sign-in'));
          await tester.tap(find.text('Back to sign-in'));
          await tester.pumpAndSettle();
        }
        await tester.enterText(password, accountPassword);
        await tester.pump();
        await tester.tap(find.text('Sign in'));
        await waitFor(password, visible: false);
      }

      await tester.pumpWidget(const ClientApp());
      await tester.tap(find.text('RU / EN'));
      await tester.pump();
      await waitFor(find.text('Open a saved profile'));
      await tester.tap(find.text('Open a saved profile'));
      await unlockAndSignIn();
      final authenticated = await profile();
      expect(authenticated['trustState'], 'DEVICE_TRUSTED');

      final menu = find.byTooltip('Main menu');
      if (menu.evaluate().isNotEmpty) {
        await tester.tap(menu);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }
      await tester.tap(
        find.descendant(
          of: find.byWidgetPredicate((w) => w is NavigationRail || w is Drawer),
          matching: find.text('Settings'),
        ),
      );
      await waitFor(find.text('Devices'));
      await tester.tap(find.text('Devices'));
      final signOut = find.text('Sign out on this device');
      await waitFor(signOut);
      await tester.tap(signOut);
      await waitFor(find.text('Unlock profile'));
      final signedOut = await profile();
      expect(signedOut.containsKey('accessToken'), isFalse);
      expect(signedOut.containsKey('refreshToken'), isFalse);
      expect(signedOut['deviceId'], authenticated['deviceId']);
      final revokedStatus = await tester.runAsync(() async {
        final tls = SecurityContext(withTrustedRoots: true)
          ..setTrustedCertificates(env['SECUREMESH_CERT_FILE']!);
        final http = HttpClient(context: tls);
        try {
          final request = await http.getUrl(
            Uri.parse("${authenticated['endpoint']}/v1/users/me"),
          );
          request.headers.set(
            'Authorization',
            "Bearer ${authenticated['accessToken']}",
          );
          final response = await request.close();
          await response.drain<void>();
          return response.statusCode;
        } finally {
          http.close(force: true);
        }
      });
      expect(revokedStatus, 401);

      await unlockAndSignIn(forgotPassword: true);
      final returned = await profile();
      expect(returned['deviceId'], authenticated['deviceId']);
      expect(returned['accessToken'] != authenticated['accessToken'], isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
