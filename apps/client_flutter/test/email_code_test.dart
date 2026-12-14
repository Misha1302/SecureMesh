import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/account_recovery.dart';
import 'package:securemesh_client/email_code.dart';

void main() {
  testWidgets('paste is explicit, validated, masked and never auto-submits', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final token = 'ab' * 32;
    var clipboard = 'unrelated clipboard text';
    var reads = 0, submissions = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method != 'Clipboard.getData') return null;
        reads++;
        return {'text': clipboard};
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EmailCodeField(
            controller: controller,
            russian: true,
            label: 'Код из письма',
            enabled: true,
            onSubmit: () => submissions++,
          ),
        ),
      ),
    );
    expect(reads, 0);
    final paste = find.byTooltip('Вставить код');
    await tester.tap(paste);
    await tester.pumpAndSettle();
    expect(controller.text, isEmpty);
    expect(find.textContaining('Не удалось вставить код'), findsOneWidget);
    clipboard = ' $token\n';
    await tester.tap(paste);
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(controller.text, token);
    expect(find.textContaining('Не удалось вставить код'), findsNothing);
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.obscureText, isTrue);
    expect(field.autofillHints, contains(AutofillHints.oneTimeCode));
    expect(submissions, 0);
    await tester.showKeyboard(find.byType(TextFormField));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(submissions, 1);
  });

  testWidgets(
    'recovery Back keeps the address, clears secrets and paces only that address',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.35;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final calls = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: AccountRecoveryPage(
            endpoint: Uri.parse('https://chat.example.test'),
            request: (path, {data, token, notFoundCode}) async {
              calls.add(path);
              return null;
            },
            russian: true,
            initialUsername: '@New_1',
          ),
        ),
      );
      Future<void> tap(String label) async {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      Finder input(String label) => find.widgetWithText(TextFormField, label);
      const address = 'new@example.test';
      const send = 'Отправить код на почту';
      await tester.enterText(input('Почта аккаунта'), address);
      await tap(send);
      expect(find.text(address), findsOneWidget);
      expect(find.text('@new_1'), findsOneWidget);
      await tester.enterText(input('Код восстановления'), 'b' * 64);
      await tester.enterText(
        input('Новый пароль аккаунта'),
        'example password',
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(address), findsOneWidget);
      expect(find.textContaining('Новый запрос через'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.enterText(input('Почта аккаунта'), 'changed@example.test');
      await tester.pump();
      expect(find.text(send), findsOneWidget);
      await tester.enterText(input('Почта аккаунта'), address.toUpperCase());
      await tester.pump();
      expect(find.text(send), findsNothing);
      await tap('У меня уже есть код');
      for (final field in tester.widgetList<TextFormField>(
        find.byType(TextFormField),
      )) {
        expect(field.controller!.text, isEmpty);
      }
      await tap('Вернуться к запросу кода');
      await tester.pump(const Duration(minutes: 5));
      expect(find.text(send), findsOneWidget);
      expect(calls, ['/v1/auth/recovery/request']);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
