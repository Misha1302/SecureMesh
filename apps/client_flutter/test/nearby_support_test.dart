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
}
