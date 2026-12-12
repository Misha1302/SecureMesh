import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/desktop_chat_split.dart';

void main() {
  testWidgets('resize by pointer and keyboard preserves both panes at 760 dp', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const list = ValueKey('list');
    const chat = ValueKey('chat');
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: DesktopChatSplit(
            directory: SizedBox.expand(key: list),
            conversation: SizedBox.expand(key: chat),
            adjustable: true,
            resizeLabel: 'Chat list width',
          ),
        ),
      ),
    );
    double listWidth() => tester.getSize(find.byKey(list)).width;
    final initial = listWidth();
    expect(initial, closeTo(1280 * .34, 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(listWidth(), initial + 24);
    await tester.drag(
      find.bySemanticsLabel('Chat list width'),
      const Offset(100, 0),
    );
    await tester.pump();
    expect(listWidth(), greaterThan(initial + 24));
    tester.view.physicalSize = const Size(760, 600);
    await tester.pump();
    expect(tester.getSize(find.byKey(chat)).width, greaterThanOrEqualTo(360));
    await tester.drag(
      find.bySemanticsLabel('Chat list width'),
      const Offset(-300, 0),
    );
    await tester.pump();
    expect(listWidth(), 330);
    expect(tester.takeException(), isNull);
  });
}
