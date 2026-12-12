import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/message_edit_dialog.dart';

void main() {
  String tr(String ru, String en) => en;
  testWidgets(
    'edit failure retains replacement and retry waits for persistence',
    (tester) async {
      final pending = Completer<void>();
      final submitted = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MessageEditDialog(
              original: 'Original',
              tr: tr,
              save: (text) async {
                submitted.add(text);
                if (submitted.length == 1) {
                  throw StateError('store unavailable');
                }
                await pending.future;
              },
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'Replacement');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(
        find.text('Change was not saved. Retry or cancel.'),
        findsOneWidget,
      );
      expect(find.text('Replacement'), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      expect(submitted, ['Replacement', 'Replacement']);
      pending.complete();
      await tester.pumpAndSettle();
    },
  );

  testWidgets('cancel and blank edits never invoke the durable writer', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => MessageEditDialog(
                  original: 'Original',
                  tr: tr,
                  save: (_) async {
                    calls++;
                  },
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.byType(MessageEditDialog), findsNothing);
  });
}
