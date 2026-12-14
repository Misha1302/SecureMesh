import 'dart:async';
// Run with the native core (SECUREMESH_CRYPTO_LIB) and a trusted loopback TLS
// fixture (SECUREMESH_CERT_FILE and SECUREMESH_TEST_TLS_KEY).
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/onboarding.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  Future<void> check(WidgetTester tester, {required bool supported}) async {
    final env = Platform.environment;
    final context = SecurityContext()
      ..useCertificateChain(env['SECUREMESH_CERT_FILE']!)
      ..usePrivateKey(env['SECUREMESH_TEST_TLS_KEY']!);
    final original = HttpOverrides.current;
    HttpOverrides.global = _LocalHttp();
    addTearDown(() => HttpOverrides.global = original);
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const password = 'local-test-master-passphrase';
    final requests = <({String method, String path, String body})>[];
    final server = (await tester.runAsync(() async {
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context,
      );
      server.listen((request) async {
        requests.add((
          method: request.method,
          path: request.uri.path,
          body: await utf8.decoder.bind(request).join(),
        ));
        if (!supported) {
          request.response
            ..statusCode = HttpStatus.notFound
            ..headers.contentType = ContentType.html
            ..write('<html>Route not found</html>');
        } else if (request.uri.path == '/v1/auth/verify-email') {
          request.response
            ..statusCode = HttpStatus.badRequest
            ..headers.contentType = ContentType.json
            ..write('{"code":"INVALID_TOKEN"}');
        } else if (request.uri.path.endsWith('resend-verification') &&
            requests.where((r) => r.path == request.uri.path).length == 1) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
        } else {
          request.response.statusCode = HttpStatus.accepted;
        }
        await request.response.close();
      });
      return server;
    }))!;
    addTearDown(() => server.close(force: true));

    await tester.pumpWidget(
      MaterialApp(
        home: AccountOnboarding(
          russian: false,
          defaultServer: 'https://127.0.0.1:${server.port}',
          onReady: (_, _) async => fail('Unexpected account'),
        ),
      ),
    );
    Future<void> enter(String label, String value) async {
      final input = find.widgetWithText(TextFormField, label);
      await tester.ensureVisible(input);
      await tester.enterText(input, value);
    }

    Future<void> advance() async {
      final button = find.widgetWithText(FilledButton, 'Continue');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await enter('Name on profile', 'Test User');
    await enter('Username', supported ? '@Tester_1' : 'tester_1');
    await advance();
    await enter('Email', 'tester@example.test');
    await advance();
    await enter('Account password', password);
    final savedPassword = find.byType(CheckboxListTile);
    await tester.ensureVisible(savedPassword);
    await tester.tap(savedPassword);
    await tester.pump();
    final submit = find.widgetWithText(FilledButton, 'Create account');
    await tester.ensureVisible(submit);
    // Keep sockets and native derivation on the real event loop, but let
    // tester.pump drive periodic UI timers created after the TLS response.
    final testZone = Zone.current;
    await tester.runAsync(
      () => runZoned(
        () => tester.tap(submit),
        zoneSpecification: ZoneSpecification(
          createPeriodicTimer: (_, parent, zone, period, callback) =>
              testZone.createPeriodicTimer(period, callback),
        ),
      ),
    );
    Future<void> waitFor(Finder target) async {
      for (
        var attempt = 0;
        attempt < 500 && target.evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(target, findsOneWidget);
      await tester.pumpAndSettle();
    }

    await waitFor(
      supported
          ? find.text('Email verification code')
          : find.textContaining('This server is incompatible'),
    );
    if (!supported) {
      expect(find.text('Email verification code'), findsNothing);
      await tester.tap(find.text('RU / EN'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Сервер несовместим'), findsOneWidget);
    }
    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.path, '/v2/auth/register');
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    expect(body['username'], 'tester_1');
    expect(body['displayName'], 'Test User');
    expect(body['email'], 'tester@example.test');
    expect(body['credential'], allOf(isA<String>(), isNotEmpty));
    expect(body, isNot(contains('password')));
    expect(request.body, isNot(contains(password)));

    if (supported) {
      Future<void> tap(String label) async {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.runAsync(() => tester.tap(target));
        await tester.pumpAndSettle();
      }

      tester.view.physicalSize = const Size(320, 640);
      tester.platformDispatcher.textScaleFactorTestValue = 1.35;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expect(find.text('tester@example.test'), findsOneWidget);
      expect(find.textContaining('Request again in'), findsOneWidget);
      expect(
        tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
        isNull,
      );
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.navigation.name,
        SystemChannels.navigation.codec.encodeMethodCall(
          const MethodCall('popRoute'),
        ),
        null,
      );
      await tester.pumpAndSettle();
      expect(find.text('Step 2 of 3'), findsOneWidget);
      expect(find.text('tester@example.test'), findsOneWidget);
      await tap('Continue');
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).obscureText,
        isTrue,
      );
      await tap('Back to verification');
      expect(requests, hasLength(1));
      await enter('Email verification code', '1234');
      await tap('Verify email');
      expect(find.textContaining('64 characters'), findsOneWidget);
      expect(requests, hasLength(1));
      final token = 'a' * 64;
      await enter('Email verification code', ' $token ');
      await tap('Verify email');
      await waitFor(find.textContaining('Invalid or expired code'));
      expect(requests.last.path, '/v1/auth/verify-email');
      expect(jsonDecode(requests.last.body), {'token': token});
      await tester.pump(const Duration(minutes: 5));
      await tap('Request a new code');
      await waitFor(find.textContaining('Could not request'));
      await tap('Request a new code');
      await waitFor(find.textContaining('Request accepted'));
      expect(find.textContaining('Request again in'), findsOneWidget);
      expect(requests, hasLength(4));
      for (final resend in requests.skip(2)) {
        expect(resend.path, '/v2/auth/resend-verification');
        expect(jsonDecode(resend.body), {
          'username': 'tester_1',
          'credential': body['credential'],
        });
      }
      await tap('Already registered? Sign in');
      expect(find.text('@Tester_1'), findsOneWidget);
      expect(
        tester
            .widget<TextFormField>(
              find.widgetWithText(TextFormField, 'Account password'),
            )
            .controller!
            .text,
        isEmpty,
      );
      await tap('Forgot account password?');
      expect(find.text('@Tester_1'), findsOneWidget);
      expect(find.text('Account email'), findsOneWidget);
      expect(requests, hasLength(4));
    }
    await tester.pumpWidget(const SizedBox());
  }

  testWidgets(
    'signup stops after an HTML 404 from the v2 registration route',
    (tester) => check(tester, supported: false),
  );
  testWidgets(
    'accepted signup supports Back, validation, resend retries and sign-in without another signup',
    (tester) => check(tester, supported: true),
  );
}
