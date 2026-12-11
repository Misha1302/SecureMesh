import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/delivery_client.dart';
import 'package:securemesh_client/transport.dart';

import 'delivery_held_groups_test.dart' show SilentRelay;

// Scheduling-only regression. Native SQLCipher contention and rejection of
// altered/revoked transitions are tested separately in directory_bootstrap.rs.
void main() {
  test(
    'roster writer contention retries without settling or discarding control',
    () async {
      var attempts = 0;
      var settled = 0;
      const pending = {'id': 'control', 'digest': 'binding'};
      final delivery = NativeDelivery(
        transport: SilentRelay(),
        recoverRevokedRoster: true,
        crypto: (op, [args = const <String, dynamic>{}]) async {
          switch (op) {
            case 'outbox':
              return {'messages': <Map<String, dynamic>>[]};
            case 'roster_pending':
              return {'transition': settled == 0 ? pending : null};
            case 'roster_stage_recovery':
              return {'transition': null};
            case 'cursor':
              return {'cursor': '', 'seq': 0, 'hasReceived': false};
            case 'roster_saved':
              expect(attempts, 3);
              expect(args['id'], 'control');
              settled++;
              return {};
            default:
              throw StateError('Unexpected $op');
          }
        },
        rosterRequest: (transition) async {
          expect(transition, pending);
          if (++attempts < 3) throw const ProfileWriterBusy();
          return {'durable': true, 'seq': 1, 'digest': 'binding'};
        },
      );
      addTearDown(delivery.close);
      await delivery.tick('chat');
      expect(settled, 0);
      await delivery.tick('chat');
      expect(settled, 0);
      await delivery.tick('chat');
      expect(settled, 1);
      expect(attempts, 3);
    },
  );
}
