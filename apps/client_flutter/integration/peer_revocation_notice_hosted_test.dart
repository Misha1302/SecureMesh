// Run through linked_device.py --flutter-notice with a peer's real SQLCipher profile.
import 'dart:io';

import 'capture_screen.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/native.dart';
import 'package:securemesh_client/linked_roster.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  testWidgets(
    'a peer reopens the chat and acknowledges the verified device removal',
    (tester) async {
      final original = HttpOverrides.current;
      HttpOverrides.global = _LocalHttp();
      addTearDown(() => HttpOverrides.global = original);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final pass = find.widgetWithText(TextField, 'Store passphrase');
      final notice = find.byType(PeerRevocationNotice);
      Future<void> waitFor(Finder finder, {bool visible = true}) async {
        for (var i = 0; i < 350; i++) {
          if (finder.evaluate().isNotEmpty == visible) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 25));
        }
        fail('Unexpected visibility for $finder');
      }

      Future<void> unlock() async {
        await waitFor(pass);
        await tester.enterText(
          pass,
          Platform.environment['SECUREMESH_NOTICE_PASSWORD']!,
        );
        final open = find.text('Unlock profile');
        await tester.ensureVisible(open);
        await tester.tap(open);
        await tester.pump();
        await waitFor(pass, visible: false);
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
        await waitFor(pass);
        expect(notice, findsNothing);
      }

      final capture = GlobalKey();
      final output = Platform.environment['SECUREMESH_NOTICE_CAPTURE_DIR'];
      await loadCaptureFonts(tester, output);
      await tester.pumpWidget(
        RepaintBoundary(key: capture, child: const ClientApp()),
      );
      await tester.tap(find.text('RU / EN'));
      await tester.pump();
      await unlock();
      await waitFor(notice);
      expect(
        find.textContaining('can no longer read new messages'),
        findsOneWidget,
      );
      await captureScreen(tester, capture, output, 'peer-notice');
      await lock();
      await unlock();
      await waitFor(notice);
      await tester.tap(find.text('Got it'));
      await tester.pump();
      await waitFor(notice, visible: false);
      await lock();
      await tester.pumpWidget(const SizedBox());
      // Release bounded HTTP retry/timeout timers owned by the disposed UI.
      await tester.pump(const Duration(minutes: 1));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
