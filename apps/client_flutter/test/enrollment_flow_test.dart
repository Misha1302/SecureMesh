import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/account_hub.dart';
import 'package:securemesh_client/identity_qr.dart';
import 'package:securemesh_client/transport.dart';

void main() {
  const id = '1209225d-58ec-451f-8db5-31a5ff911127';
  testWidgets(
    'candidate shows the request QR, expires it and waits for explicit verification',
    (tester) async {
      const trust = 'DEVICE_PENDING_TRUST';
      var expired = false;
      var approved = false;
      final writes = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountHub(
              russian: false,
              profile: {
                'trustState': trust,
                'endpoint': 'https://mesh.example',
                'requiresEnrollment': true,
              },
              api: (route, {data}) async {
                if (data != null) writes.add(route);
                if (route == '/v1/users/me') {
                  return {'trustState': trust, 'userId': 'self'};
                }
                if (route == '/v1/devices/enrollment') {
                  return {'id': id, 'payload': 'test'};
                }
                if (route.endsWith('/proof')) return null;
                if (route == '/v1/devices/enrollment/$id') {
                  if (expired) throw ApiFailure(404, 'ENROLLMENT_NOT_FOUND');
                  return <String, dynamic>{'id': id, 'approved': approved};
                }
                fail('unexpected $route');
              },
              crypto: (op, [args = const {}]) async {
                expect(op, 'enrollment_proof');
                return {'signature': 'proof'};
              },
              saveProfile: (_) async {},
              openChat: (_, _, _, _) async => fail('pending profile'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Request device approval'));
      await tester.pumpAndSettle();
      final qr = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is EnrollmentQr,
      );
      expect(qr, findsOneWidget);
      expect(find.textContaining('5 minutes'), findsOneWidget);
      expired = true;
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
      expect(find.textContaining('Request unavailable'), findsOneWidget);
      expect(qr, findsNothing);
      expired = false;
      final retry = find.text('Request again if the previous request expired');
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(qr, findsOneWidget);
      approved = true;
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
      expect(find.text('Verify key and link'), findsOneWidget);
      expect(qr, findsNothing);
      expect(writes, [
        for (var i = 0; i < 2; i++) ...[
          '/v1/devices/enrollment',
          '/v1/devices/enrollment/$id/proof',
        ],
      ]);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'trusted device rejects malformed input before requesting an approval',
    (tester) async {
      const trust = 'DEVICE_TRUSTED';
      final key = base64Encode(List.filled(32, 1));
      final calls = <String>[];
      var mismatch = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountHub(
              russian: false,
              profile: {
                'trustState': trust,
                'endpoint': 'https://mesh.example',
              },
              api: (route, {data}) async {
                if (route.contains('enrollment')) {
                  calls.add(route);
                  final payload = [
                    'v1',
                    'account',
                    'peer',
                    key,
                    mismatch ? 'other' : id,
                    'token',
                    'issued',
                    'expires',
                  ].join('\n');
                  return {
                    'id': id,
                    'payload': base64Encode(utf8.encode(payload)),
                  };
                }
                if (route == '/v1/users/me') return {'trustState': trust};
                return [];
              },
              crypto: (op, [args = const {}]) async {
                calls.add(op);
                if (op == 'identity') {
                  return {'public_key': base64Encode(List.filled(32, 2))};
                }
                if (op == 'peer_key_status') return {'status': 'unknown'};
                return {};
              },
              saveProfile: (_) async {},
              openChat: (_, _, _, _) async => fail('no chat'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Chats menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Link devices'));
      await tester.pumpAndSettle();
      expect(find.text('Scan request QR code'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'not an identifier');
      await tester.tap(find.text('Verify device'));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter the request identifier from your new device.'),
        findsOneWidget,
      );
      expect(calls, isEmpty);
      await tester.enterText(find.byType(TextField), id);
      await tester.tap(find.text('Verify device'));
      await tester.pumpAndSettle();
      expect(calls, ['/v1/devices/enrollment/$id']);
      expect(find.text('Compare your device keys'), findsNothing);
      mismatch = false;
      await tester.tap(find.text('Verify device'));
      await tester.pumpAndSettle();
      expect(find.text('Compare your device keys'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(calls, [
        '/v1/devices/enrollment/$id',
        '/v1/devices/enrollment/$id',
        'peer_key_status',
        'identity',
      ]);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
