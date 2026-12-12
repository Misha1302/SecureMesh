import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/nearby_support.dart';

void main() {
  testWidgets('reads capabilities on demand and preserves an unknown value', (
    tester,
  ) async {
    const channel = MethodChannel('securemesh/nearby-support');
    final messenger = tester.binding.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'hardware');
      calls++;
      return {'ble': true, 'wifiDirect': false};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: NearbySupport(russian: false))),
    );
    expect(calls, 0);
    await tester.tap(find.text('Nearby connections'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    for (final (name, state) in [
      ('Bluetooth LE', 'Supported'),
      ('Wi-Fi Direct', 'Unsupported'),
      ('Wi-Fi Aware', 'Unknown'),
    ]) {
      final tile = find.widgetWithText(ListTile, name);
      expect(
        find.descendant(of: tile, matching: find.text(state)),
        findsOneWidget,
      );
    }
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Wi-Fi Direct'), findsNothing);
  });

  testWidgets(
    'only an explicit tap starts a probe; background and close cancel it',
    (tester) async {
      const channel = MethodChannel('securemesh/nearby-support');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      final probes = <Completer<String>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'hardware':
            return {'ble': true};
          case 'startProbe':
            final probe = Completer<String>();
            probes.add(probe);
            return probe.future;
          case 'stopProbe':
            return null;
          default:
            fail('Unexpected method');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: NearbySupport(russian: false))),
      );
      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tap('Nearby connections');
      expect(calls, ['hardware']);
      expect(find.textContaining('visible to nearby devices'), findsOneWidget);
      await tap('Start Bluetooth check');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(calls, ['hardware', 'startProbe']);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();
      expect(calls.last, 'stopProbe');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Check stopped.'), findsOneWidget);
      await tap('Start Bluetooth check');
      probes.first.complete('found');
      await tester.pumpAndSettle();
      expect(find.text('Stop check'), findsOneWidget);
      expect(find.textContaining('signal detected'), findsNothing);
      await tap('Close');
      expect(calls.last, 'stopProbe');
      probes.last.complete('found');
      await tester.pumpAndSettle();
      await tap('Nearby connections');
      expect(find.textContaining('signal detected'), findsNothing);
      await tap('Start Bluetooth check');
      await tester.pumpWidget(const SizedBox.shrink());
      expect(calls.last, 'stopProbe');
      probes.last.complete('timeout');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shows only observed results and handles unavailable permissions',
    (tester) async {
      const channel = MethodChannel('securemesh/nearby-support');
      final messenger = tester.binding.defaultBinaryMessenger;
      var outcome = 'found';
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'hardware') return {'ble': true};
        expect(call.method, 'startProbe');
        if (outcome == 'failure') throw PlatformException(code: 'RADIO_ERROR');
        return outcome;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: NearbySupport(russian: false)),
          ),
        ),
      );
      await tester.tap(find.text('Nearby connections'));
      await tester.pumpAndSettle();
      for (final (raw, label) in [
        (
          'found',
          'Compatible Bluetooth signal detected. The sender is unverified.',
        ),
        (
          'exchanged',
          'Test data exchanged in both directions. The peer’s identity is unverified.',
        ),
        ('timeout', 'No compatible signal detected.'),
        ('denied', 'Allow Nearby devices to run the check.'),
        ('bluetoothOff', 'Turn on Bluetooth and try again.'),
        ('unsupported', 'This phone cannot run the Bluetooth check.'),
        ('failure', 'Bluetooth check unavailable. Try again.'),
      ]) {
        outcome = raw;
        await tester.tap(find.text('Start Bluetooth check'));
        await tester.pumpAndSettle();
        expect(find.text(label), findsOneWidget);
        expect(find.text('RADIO_ERROR'), findsNothing);
      }
    },
  );
}
