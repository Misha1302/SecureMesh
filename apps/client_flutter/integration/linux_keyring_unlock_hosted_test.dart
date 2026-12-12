// Run inside the disposable Secret Service created by linux_keyring_migration.sh.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/desktop_chat_split.dart';
import 'package:securemesh_client/linux_profile_keyring.dart';
import 'package:securemesh_client/local_client.dart';
import 'package:securemesh_client/native.dart';
import 'package:securemesh_client/src/rust/api.dart';

void main() {
  testWidgets(
    'enroll, reopen and forget a legacy vault through the Linux unlock screen',
    (tester) async {
      expect(Platform.environment['SECUREMESH_ISOLATED_KEYRING'], '1');
      final path = Platform.environment['SECUREMESH_PROFILE']!;
      const passphrase = 'disposable legacy profile passphrase';
      const device = '411188ee-cb63-4106-9617-77d0afaa57f2';
      expect(File(path).existsSync(), isFalse);
      await tester.runAsync(() async {
        await initializeNativeBridge();
        final store = await NativeClient.open(
          path: path,
          passphrase: passphrase,
        );
        try {
          await store.execute(
            request: jsonEncode({'op': 'init', 'identity': device}),
          );
          await store.execute(
            request: jsonEncode({
              'op': 'profile_put',
              'profile': {
                'username': 'keyring_ui_trial',
                'deviceId': device,
                'endpoint': 'https://127.0.0.1:1',
                'accessToken': 'test-only',
                'trustState': 'DEVICE_TRUSTED',
              },
            }),
          );
        } finally {
          store.dispose();
        }
      });
      tester.view.physicalSize = const Size(1100, 1550);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final passField = find.widgetWithText(TextField, 'Store passphrase');
      final save = find.text('Save passphrase in keyring');
      final unlock = find.text('Unlock with keyring');
      final forget = find.text('Remove passphrase from keyring');
      final inbox = find.byWidgetPredicate(
        (w) => w is NavigationRail || w is DesktopChatSplit,
      );
      final keyringError = find.text(
        'Keyring unlock did not complete. Enter your local profile passphrase.',
      );
      Future<void> waitFor(Finder finder) async {
        for (int i = 0; i < 500; i++) {
          if (finder.evaluate().isNotEmpty) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        fail('Missing control: $finder');
      }

      Future<void> lock() async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'securemesh/vault-events',
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('lock'),
          ),
          null,
        );
        await tester.pump();
        await waitFor(passField);
        expect(inbox, findsNothing);
        expect(tester.widget<TextField>(passField).controller!.text, isEmpty);
      }

      Future<void> start() async {
        await tester.pumpWidget(const ClientApp());
        await tester.tap(find.text('RU / EN'));
        await tester.pump();
        await waitFor(passField);
      }

      await start();
      await waitFor(save);
      await tester.enterText(passField, 'wrong disposable passphrase');
      await tester.tap(save);
      await waitFor(keyringError);
      expect(
        await tester.runAsync(() => LinuxProfileKeyring.status(path)),
        'available',
      );
      expect(inbox, findsNothing);

      await tester.enterText(passField, passphrase);
      await waitFor(save);
      await tester.tap(save);
      await waitFor(inbox);
      expect(
        await tester.runAsync(() => LinuxProfileKeyring.status(path)),
        'enrolled',
      );
      await lock();
      await tester.pumpWidget(const SizedBox());
      await start();
      await waitFor(unlock);
      expect(tester.widget<TextField>(passField).controller!.text, isEmpty);
      await tester.tap(unlock);
      await waitFor(inbox);
      final menu = find.byTooltip('Main menu');
      if (menu.evaluate().isNotEmpty) {
        await tester.tap(menu);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }
      final navigation = find.byWidgetPredicate(
        (w) => w is NavigationRail || w is Drawer,
      );
      await tester.tap(
        find.descendant(of: navigation, matching: find.text('Settings')),
      );
      await tester.pumpAndSettle();
      await waitFor(find.text('@keyring_ui_trial'));
      await lock();
      expect(find.text('@keyring_ui_trial', skipOffstage: false), findsNothing);

      await waitFor(forget);
      await tester.tap(forget);
      await waitFor(save);
      expect(
        await tester.runAsync(() => LinuxProfileKeyring.status(path)),
        'available',
      );
      expect(unlock, findsNothing);
      await tester.enterText(passField, passphrase);
      await tester.tap(find.text('Unlock profile'));
      await waitFor(inbox);
      await lock();
      await waitFor(save);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(LinuxProfileKeyring.operationTimeout);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
