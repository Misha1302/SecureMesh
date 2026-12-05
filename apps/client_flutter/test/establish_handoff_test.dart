import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/account_hub.dart';

void main() {
  testWidgets(
    'establish uses only the guarded request and retries the same Welcome',
    (tester) async {
      final ownKey = base64Encode(List.filled(32, 1));
      final peerKey = base64Encode(List.filled(32, 2));
      final sends = <Map<String, dynamic>>[];
      final opens = <String>[];
      final requests = <String>[];
      const prepared = {
        'id': 'test-conversation',
        'invitationId': 'invitation',
        'leaseId': 'lease',
        'welcome': 'cached-welcome',
        'signature': 'cached-signature',
        'binding': {'recipient': 'peer-device'},
      };
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountHub(
              russian: false,
              profile: const {'trustState': 'DEVICE_TRUSTED'},
              crypto: (op, [args = const {}]) async => switch (op) {
                'peer_key_status' => {'status': 'matches'},
                'identity' => {'public_key': ownKey},
                'directory_pending' => {'prepared': true, 'request': prepared},
                _ => <String, dynamic>{},
              },
              api: (route, {data}) async {
                requests.add(route);
                return switch (route) {
                  '/v1/users/me' => {'trustState': 'DEVICE_TRUSTED'},
                  '/v1/chat-requests' => [
                    {
                      'id': 'invitation',
                      'recipientDevice': 'peer-device',
                      'recipientKey': peerKey,
                      'username': 'peer',
                      'accepted': true,
                      'outgoing': true,
                    },
                  ],
                  _ => [],
                };
              },
              establishRequest: (body) async {
                sends.add(body);
                if (sends.length == 1) {
                  throw StateError('ESTABLISH_HANDOFF_REQUIRED');
                }
                return {'id': body['id']};
              },
              saveProfile: (_) async {},
              openChat: (group, _, _, _) async => opens.add(group),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> establish() async {
        await tester.tap(find.text('Create chat'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Contact’s device code'),
          peerKey,
        );
        await tester.pump();
        await tester.tap(find.text('Confirm'));
        await tester.pumpAndSettle();
      }

      await establish();
      expect(sends, [prepared]);
      expect(opens, isEmpty);
      await establish();
      expect(sends, [prepared, prepared]);
      expect(opens, [prepared['id']]);
      expect(requests, isNot(contains('/v1/conversations/establish')));
      expect(requests, isNot(contains('/v1/crypto/keypackages/lease')));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
