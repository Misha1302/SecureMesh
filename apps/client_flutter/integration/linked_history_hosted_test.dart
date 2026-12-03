import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/history_transfer.dart';
import 'package:securemesh_client/local_client.dart';
import 'package:securemesh_client/src/rust/api.dart';

void main() {
  final fixture =
      jsonDecode(Platform.environment['SECUREMESH_HISTORY_FIXTURE']!) as Map;
  final stores = <NativeClient>[];
  setUpAll(() async {
    await initializeNativeBridge();
    for (final device in fixture['devices']) {
      stores.add(
        await NativeClient.open(
          path: device['path'],
          passphrase: device['passphrase'],
        ),
      );
    }
  });
  tearDownAll(() {
    for (final store in stores) {
      store.dispose();
    }
  });
  testWidgets(
    'exchange files through the linked history screen using real enrolled profiles',
    (tester) async {
      const picker = MethodChannel('plugins.flutter.io/file_selector');
      String selection = '';
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(picker, (
        call,
      ) async {
        if (call.method == 'getSavePath') {
          return "${fixture['root']}/${call.arguments['suggestedName']}";
        }
        expect(call.method, 'openFile');
        return [selection];
      });
      Future<void> waitFor(bool Function() condition) async {
        for (int i = 0; i < 300; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (condition()) return;
        }
        fail(
          'History transfer did not complete: ${find.byType(Text).evaluate().map((e) => (e.widget as Text).data)}',
        );
      }

      Future<void> show(int device, {bool readOnly = false}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: LinkedHistory(
              key: UniqueKey(),
              readOnly: readOnly,
              tr: (_, en) => en,
              run: (op, args) async => jsonDecode(
                await stores[device].execute(
                  request: jsonEncode({
                    ...args,
                    'op': 'history_transfer_$op',
                    'group': fixture['group'],
                    'activeDevices': fixture['active'],
                  }),
                ),
              ) as Map<String, dynamic>,
            ),
          ),
        );
        await waitFor(
          () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
        );
      }

      Future<void> click(String text, String success) async {
        final button = find.text(text);
        await tester.ensureVisible(button);
        await tester.tap(button);
        await waitFor(() => find.text(success).evaluate().isNotEmpty);
      }

      await show(1);
      expect(find.text('before enrollment'), findsNothing);
      await click('Create request', 'File saved.');
      selection = "${fixture['root']}/SecureMesh.smrequest";
      await show(0);
      await click('Open request and save copy', 'File saved.');
      selection = "${fixture['root']}/SecureMesh.smhistory";
      await show(1);
      await click('Restore from file', 'History restored.');
      expect(find.text('before enrollment'), findsOneWidget);
      await show(1, readOnly: true);
      expect(find.text('Earlier messages'), findsOneWidget);
      expect(find.text('Create request'), findsNothing);
      expect(find.text('before enrollment'), findsOneWidget);
    },
  );
}
