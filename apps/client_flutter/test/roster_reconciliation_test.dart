import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/roster_reconciliation.dart';

void main() {
  const reservation = {
    'id': 'reserved',
    'device': 'candidate',
    'seq': 2,
    'digest': '+/=',
  };
  for (final durable in [true, false]) {
    test(
      'reconciles an exact revoked reservation when durable=$durable',
      () async {
        final writes = <(String, Map<String, dynamic>)>[];
        await reconcileRevokedRoster(
          group: 'chat',
          reservation: reservation,
          get: (path) async {
            final uri = Uri.parse(path);
            expect(uri.path, '/v1/conversations/chat/roster-status/reserved');
            expect(uri.queryParameters, {
              'device': 'candidate',
              'seq': '2',
              'digest': '+/=',
            });
            return {
              'durable': durable,
              'revokedUncommitted': !durable,
              'seq': 2,
              'digest': '+/=',
            };
          },
          crypto: (op, args) async {
            writes.add((op, args));
            return {};
          },
          active: () => true,
        );
        expect(writes.single.$1, durable ? 'roster_saved' : 'roster_rejected');
        expect(writes.single.$2, {
          'group': 'chat',
          'id': 'reserved',
          'seq': 2,
          'digest': '+/=',
          if (durable) 'durable': true else 'revokedUncommitted': true,
        });
      },
    );
  }

  test(
    'an unavailable or mismatched status cannot discard a pending Add',
    () async {
      Future<void> check(Future<dynamic> Function(String) get) =>
          reconcileRevokedRoster(
            group: 'chat',
            reservation: reservation,
            get: get,
            crypto: (_, _) async => fail('Unexpected mutation'),
            active: () => true,
          );
      await expectLater(
        check((_) async => throw StateError('unavailable')),
        throwsStateError,
      );
      await expectLater(
        check(
          (_) async => {
            'durable': false,
            'revokedUncommitted': true,
            'seq': 2,
            'digest': 'different',
          },
        ),
        throwsStateError,
      );
      await expectLater(
        check(
          (_) async => {
            'durable': true,
            'revokedUncommitted': true,
            'seq': 2,
            'digest': '+/=',
          },
        ),
        throwsStateError,
      );
    },
  );
}
