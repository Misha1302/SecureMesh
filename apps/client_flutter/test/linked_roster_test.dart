import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/linked_roster.dart';

void main() {
  testWidgets('account trust cannot substitute for conversation consent', (
    tester,
  ) async {
    bool? consent;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                consent = await confirmRosterChange(
                  context,
                  group: 'conversation-id',
                  adding: true,
                  chatName: 'Anna',
                  deviceName: 'Laptop',
                  description: 'add device-id key',
                  tr: (_, en) => en,
                );
              },
              child: const Text('Enroll'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Enroll'));
    await tester.pumpAndSettle();
    expect(find.text('Chat: Anna'), findsOneWidget);
    expect(find.text('Device: Laptop'), findsOneWidget);
    expect(find.text('conversation-id'), findsNothing);
    await tester.tap(find.text('Comparison details'));
    await tester.pumpAndSettle();
    expect(find.text('conversation-id'), findsOneWidget);
    await tester.tap(find.text('Comparison details'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Confirm'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(consent, false);
    await tester.tap(find.text('Enroll'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(consent, true);
  });
  testWidgets(
    'a legacy enrollment locator stays bound to the selected eligible device',
    (tester) async {
      const id = '25438056-4545-4433-9811-ab336658499f';
      final available = {
        'id': 'candidate',
        'name': 'Tablet',
        'revoked': false,
        'trustState': 'DEVICE_TRUSTED',
      };
      ({Map device, String? enrollment})? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () async {
                  picked = await chooseRosterDevice(
                    context,
                    own: 'mine',
                    adding: true,
                    members: {'member'},
                    tr: (_, en) => en,
                    devices: [
                      available,
                      {...available, 'id': 'mine', 'name': 'Mine'},
                      {...available, 'id': 'member', 'name': 'Member'},
                      {
                        ...available,
                        'id': 'denied',
                        'name': 'Expired',
                        'rosterEnrollmentId': null,
                      },
                    ],
                  );
                },
                child: const Text('Choose'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Choose'));
      await tester.pumpAndSettle();
      expect(find.text('Mine'), findsNothing);
      expect(find.text('Member'), findsNothing);
      expect(find.text('Expired'), findsNothing);
      await tester.tap(find.text('Tablet'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'short code');
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Continue'))
            .onPressed,
        isNull,
      );
      await tester.enterText(find.byType(TextField), id);
      await tester.pump();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(picked?.device['id'], 'candidate');
      expect(picked?.enrollment, id);
    },
  );
}
