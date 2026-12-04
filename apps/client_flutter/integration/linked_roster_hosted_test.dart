// Driven by tests/integration/linked_device.py --flutter-roster.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/account_hub.dart';
import 'package:securemesh_client/http_api.dart';
import 'package:securemesh_client/local_client.dart';
import 'package:securemesh_client/messenger_theme.dart';
import 'package:securemesh_client/src/rust/api.dart';

class _LocalTls extends HttpOverrides {}

void main() {
  final fixture =
      jsonDecode(Platform.environment['SECUREMESH_ROSTER_FIXTURE']!) as Map;
  late NativeClient native;
  setUpAll(() async {
    await initializeNativeBridge();
    native = await NativeClient.open(
      path: fixture['path'],
      passphrase: fixture['password'],
    );
  });
  tearDownAll(() => native.dispose());
  testWidgets(
    'choose an enrolled or revoked device from the real account chat menu',
    (tester) async {
      final endpoint = Uri.parse(fixture['endpoint'] as String);
      expect(endpoint.host, '127.0.0.1');
      final cert = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(fixture['ca'] as String);
      final http = _LocalTls().createHttpClient(cert);
      addTearDown(() => http.close(force: true));
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final adding = fixture['adding'] == true;
      final group = fixture['group'] as String;
      var saved = false;
      var refreshed = 0;
      Future<Map<String, dynamic>> run(
        String op, [
        Map<String, dynamic> args = const {},
      ]) async {
        final result = jsonDecode(
          await native.execute(request: jsonEncode({'op': op, ...args})),
        ) as Map<String, dynamic>;
        if (op == 'roster_saved') saved = true;
        return result;
      }

      if (Platform.environment.containsKey('SECUREMESH_ROSTER_CAPTURE_DIR')) {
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
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: messengerTheme(Brightness.light),
            home: Scaffold(
              body: AccountHub(
                russian: false,
                onDirectory: (_) => refreshed++,
                profile: Map<String, dynamic>.from(fixture['profile'] as Map),
                crypto: run,
                saveProfile: (profile) async {
                  await run('profile_put', {'profile': profile});
                },
                openChat: (_, _, _, _) =>
                    throw StateError('unexpected chat open'),
                api: (route, {data}) => meshHttp(
                  http,
                  endpoint,
                  route,
                  token: fixture['token'] as String,
                  data: data,
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> wait(bool Function() done, String purpose) async {
        for (var i = 0; i < 350; i++) {
          if (done()) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 25));
        }
        fail('Timed out waiting for $purpose');
      }

      Future<void> tap(Finder item) async {
        await wait(() => item.evaluate().isNotEmpty, 'action $item');
        await tester.ensureVisible(item);
        await tester.tap(item);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }

      await tap(find.byTooltip('Chat actions'));
      await tap(
        find.text(adding ? 'Add linked device' : 'Remove revoked device'),
      );
      await tap(find.text('Fixture phone'));
      await wait(
        () => find.byType(CheckboxListTile).evaluate().isNotEmpty,
        'membership consent',
      );
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(TextField), findsNothing);
      expect(find.text(group), findsNothing);
      expect(
        find.text(adding ? 'Add device to chat?' : 'Remove device from chat?'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          adding ? 'receive future messages' : 'remain available',
        ),
        findsOneWidget,
      );
      final output = Platform.environment['SECUREMESH_ROSTER_CAPTURE_DIR'];
      if (output != null) {
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            await Directory(output).create(recursive: true);
            await File('$output/${adding ? 'add' : 'remove'}.png')
                .writeAsBytes(data!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }
      final confirm = find.widgetWithText(FilledButton, 'Confirm');
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      await tap(find.byType(CheckboxListTile));
      await tap(confirm);
      await wait(
        () => saved && refreshed >= 2,
        'durable roster transition and directory refresh',
      );
    },
  );
}
