import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/chat_delivery_policy.dart';

void main() {
  testWidgets('a failed account pause keeps the device held and offers retry', (
    tester,
  ) async {
    bool held = false, byYou = false, network = true;
    final actions = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: ChatDeliveryPolicy(
          tr: (_, en) => en,
          local: (action, paused, ticket) async {
            actions.add(action);
            if (action == 'pause') held = true;
            if (action == 'resume') held = false;
            if (action == 'resume' || action == 'observe')
              expect(ticket, 'ticket');
            return {'localHold': held, 'ticket': 'ticket'};
          },
          remote: (method) async {
            actions.add(method);
            if (!network) throw StateError('offline');
            if (method == 'PUT') byYou = true;
            if (method == 'DELETE') byYou = false;
            return {'blockedByYou': byYou, 'paused': byYou};
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(actions, ['begin', 'GET', 'observe']);
    network = false;
    await tester.tap(find.text('Pause delivery'));
    await tester.pumpAndSettle();
    expect(actions.sublist(3), ['pause', 'PUT']);
    expect(held, isTrue);
    expect(find.text('Server delivery is paused.'), findsNothing);
    network = true;
    await tester.tap(find.text('Retry server pause'));
    await tester.pumpAndSettle();
    expect(find.text('Server delivery is paused.'), findsOneWidget);
    await tester.tap(find.text('Remove my pause'));
    await tester.pumpAndSettle();
    expect(held, isFalse);
    expect(find.text('Server delivery is allowed.'), findsOneWidget);
  });
}
