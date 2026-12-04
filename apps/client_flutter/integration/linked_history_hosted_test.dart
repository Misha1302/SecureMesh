import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/history_transfer.dart';
import 'package:securemesh_client/local_client.dart';
import 'package:securemesh_client/profile_archive.dart';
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
      String selection = '', savedPath = '';
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(picker, (
        call,
      ) async {
        if (call.method == 'getSavePath') {
          savedPath = "${fixture['root']}/${call.arguments['suggestedName']}";
          return savedPath;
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
      await show(0);
      await click('Back up with a separate key', 'Save the recovery key');
      final key = tester
          .widgetList<SelectableText>(find.byType(SelectableText))
          .map((text) => text.data)
          .whereType<String>()
          .singleWhere((text) => text.length == 43);
      await tester.tap(find.text('I saved the key'));
      await waitFor(
        () => find.textContaining('Backup saved.').evaluate().isNotEmpty,
      );
      selection = savedPath;

      // The offline reader receives no source profile, account session or device.
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ProfileArchiveAction(russian: false, events: Stream.empty()),
          ),
        ),
      );
      await click('View saved history', 'Choose .db file');
      await click('Choose .db file', 'Open read-only');
      await tester.enterText(find.byType(TextField), key);
      await click(
        'Open read-only',
        'History at the time of copying · read-only',
      );
      final conversation = find.byIcon(Icons.chat_bubble_outline);
      await tester.tap(conversation);
      await waitFor(() => find.text('before enrollment').evaluate().isNotEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
