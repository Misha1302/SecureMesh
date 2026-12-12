// Run via tests/crypto/native_lock_ui.py in an isolated temporary directory.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/linux_profile_keyring.dart';
import 'package:securemesh_client/local_client.dart';
import 'package:securemesh_client/native.dart';
import 'package:securemesh_client/desktop_chat_split.dart';
import 'package:securemesh_client/src/rust/api.dart';

void main() {
  testWidgets(
    'idle and OS events lock the open SQLCipher profile',
    (tester) async {
      final file = Platform.environment['SECUREMESH_PROFILE']!;
      const password = 'test-only local vault password';
      const canary = 'synthetic_vault_user';
      const privateLabel = 'fixture private label';
      late File legacyLabel;
      expect(File(file).existsSync(), isFalse);
      await tester.runAsync(() async {
        await initializeNativeBridge();
        final store = await NativeClient.open(path: file, passphrase: password);
        try {
          await store.execute(
            request: jsonEncode({'op': 'init', 'identity': 'fixture'}),
          );
          await store.execute(
            request: jsonEncode({
              'op': 'profile_put',
              'profile': {
                'username': canary,
                'trustState': 'DEVICE_TRUSTED',
                'endpoint': 'https://127.0.0.1:1',
                'deviceId': 'fixture',
                'accessToken': 'test-only',
              },
            }),
          );
        } finally {
          store.dispose();
        }
        final id = sha256.convert(utf8.encode(await File(file).resolveSymbolicLinks()));
        legacyLabel = File('${File(file).parent.path}/profile-labels/$id');
        await legacyLabel.parent.create();
        await legacyLabel.writeAsString(privateLabel);
      });
      tester.view.physicalSize = const Size(1100, 1550);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Future<void> waitFor(Finder finder) async {
        for (int i = 0; i < 300; i++) {
          if (finder.evaluate().isNotEmpty) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        fail('Missing control: $finder');
      }

      await tester.pumpWidget(const ClientApp());
      await tester.tap(find.text('RU / EN'));
      await tester.pump();
      final passwordField = find.widgetWithText(TextField, 'Store passphrase');
      await waitFor(passwordField);
      await tester.enterText(passwordField, password);
      await tester.tap(find.text('Unlock profile'));
      // Resume before the pending filesystem / SQLCipher work completes.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await waitFor(find.text('Unlock profile'));
      expect(tester.widget<TextField>(passwordField).controller!.text, isEmpty);
      expect(find.byType(DesktopChatSplit), findsNothing);
      for (int cycle = 0; cycle < 2; cycle++) {
        await waitFor(passwordField);
        await tester.enterText(passwordField, password);
        await tester.tap(find.text('Unlock profile'));
        await waitFor(
          find.byWidgetPredicate(
            (w) => w is NavigationRail || w is DesktopChatSplit,
          ),
        );
        final menu = find.byTooltip('Main menu');
        if (menu.evaluate().isNotEmpty) {
          await tester.tap(menu);
          // Networking can keep the inbox animating. Advance only the drawer.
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
        await waitFor(find.text('@$canary'));
        await tester.tap(find.text('Data and storage'));
        await tester.pumpAndSettle();
        await waitFor(find.text(privateLabel));
        expect(legacyLabel.existsSync(), isFalse);
        if (cycle == 0) {
          await tester.pump(const Duration(minutes: 5));
        } else {
          await tester.tap(find.text('Label on this device'));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextFormField), 'uncommitted fixture edit');
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'securemesh/vault-events',
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('lock'),
            ),
            null,
          );
        }
        await tester.pumpAndSettle();
        expect(find.text('@$canary', skipOffstage: false), findsNothing);
        expect(find.text('uncommitted fixture edit', skipOffstage: false), findsNothing);
        expect(passwordField, findsOneWidget);
        expect(find.text(privateLabel, skipOffstage: false), findsNothing);
      }
      // A newer client may have written a stronger policy into this profile.
      // Preserve its encrypted record and require an explicit, supported reader.
      await tester.runAsync(() async {
        final editor = await NativeClient.open(
          path: file,
          passphrase: password,
        );
        try {
          final profile = jsonDecode(
            await editor.execute(request: '{"op":"profile"}'),
          ) as Map;
          profile['securityProfile'] = 'maximum';
          await editor.execute(
            request: jsonEncode({'op': 'profile_put', 'profile': profile}),
          );
        } finally {
          editor.dispose();
        }
      });
      await tester.enterText(passwordField, password);
      await tester.tap(find.text('Unlock profile'));
      await waitFor(
        find.text(
          'This build cannot open the security mode required by this profile.',
        ),
      );
      expect(find.byType(NavigationRail), findsNothing);
      expect(find.byTooltip('Main menu'), findsNothing);
      expect(find.text('@$canary', skipOffstage: false), findsNothing);
      await tester.pumpWidget(const SizedBox());
      if (Platform.isLinux) {
        // A Secret Service request already handed to gdbus may still be waiting
        // when the view closes. Exercise its bounded timeout on the fake clock.
        await tester.pump(LinuxProfileKeyring.operationTimeout);
      }
    },
    variant: TargetPlatformVariant({
      Platform.isWindows ? TargetPlatform.windows : TargetPlatform.linux,
    }),
  );
}
