// Flutter-hosted test. The Python fixture supplies a real CTAP2 authenticator via stdio.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/native.dart';
import 'package:securemesh_client/native_passkeys.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  testWidgets('enroll in Settings and return to the same vault with a passkey', (
    tester,
  ) async {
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
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(nativePasskeyChannel, (call) async {
      if (call.method == 'origin') return env['SECUREMESH_API_ORIGIN'];
      methods.add(call.method);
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

    await tester.pumpWidget(const ClientApp());
    await tap('RU / EN');
    await tap('Sign in on this device');
    await unlock();
    await waitFor(find.text('Chats'));
    final menu = find.byTooltip('Main menu');
    if (menu.evaluate().isNotEmpty) {
      await tester.tap(menu);
      await tester.pumpAndSettle();
    }
    await tester.tap(
      find.descendant(
        of: find.byWidgetPredicate((w) => w is NavigationRail || w is Drawer),
        matching: find.text('Settings'),
      ),
    );
    await tap('Devices');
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
    await tap('Sign out on this device');
    await unlock();
    await tap('Sign in with a passkey');
    await waitFor(find.text('Chats'));
    await waitFor(find.byType(AlertDialog), visible: false);
    expect(methods, ['create', 'create', 'get']);
    await tester.pumpWidget(const SizedBox());
  });
}
