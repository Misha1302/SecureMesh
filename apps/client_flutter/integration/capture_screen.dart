import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> loadCaptureFonts(WidgetTester tester, String? output) async {
  if (output != null) {
    await tester.runAsync(() async {
      final fonts =
          "${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts";
      for (final family in ['Roboto', 'Ahem', 'MaterialIcons']) {
        final loader = FontLoader(family);
        for (final file
            in family == 'MaterialIcons'
                ? ['MaterialIcons-Regular.otf']
                : [
                    'Roboto-Regular.ttf',
                    'Roboto-Medium.ttf',
                    'Roboto-Bold.ttf',
                  ]) {
          final bytes = await File('$fonts/$file').readAsBytes();
          loader.addFont(Future.value(ByteData.sublistView(bytes)));
        }
        await loader.load();
      }
    });
  }
}

Future<void> captureScreen(
  WidgetTester tester,
  GlobalKey capture,
  String? output,
  String name,
) async {
  if (output != null) {
    final boundary =
        capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(output).create(recursive: true);
        await File('$output/$name.png')
            .writeAsBytes(data!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }
}
