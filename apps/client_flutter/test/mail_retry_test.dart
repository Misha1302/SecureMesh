import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/email_code.dart';
import 'package:securemesh_client/transport.dart';

void main() {
  testWidgets('short provider hint retries the same email exactly once', (
    tester,
  ) async {
    final payload = {'email': 'fixture@securemesh.test'};
    var attempts = 0;
    final result = requestEmail(
      (path, {data, token, notFoundCode}) async {
        expectSync(data, same(payload));
        if (++attempts == 1) throw ApiFailure(429, 'RATE_LIMITED', 1);
      },
      '/v1/auth/recovery/request',
      data: payload,
      active: () => true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 990));
    expect(attempts, 1);
    await tester.pump(const Duration(milliseconds: 420));
    await result;
    expect(attempts, 2);
  });

  testWidgets('queue retries stop after two retries or leaving the page', (
    tester,
  ) async {
    for (final leave in [false, true]) {
      var active = true;
      var attempts = 0;
      final result = requestEmail(
        (path, {data, token, notFoundCode}) async {
          attempts++;
          throw ApiFailure(429, 'RATE_LIMITED', 1);
        },
        '/v2/auth/resend-verification',
        data: {},
        active: () => active,
      );
      final check = expectLater(
        result,
        throwsA(
          isA<ApiFailure>().having(
            (e) => e.status,
            'status',
            leave ? 499 : 429,
          ),
        ),
      );
      await tester.pump();
      if (leave) active = false;
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 2));
      await check;
      expect(attempts, leave ? 1 : 3);
    }
  });

  test(
    'uncertain results, long waits and missing hints never replay',
    () async {
      for (final failure in [
        ApiFailure(502),
        ApiFailure(429),
        ApiFailure(429, 'RATE_LIMITED', 3600),
        ApiFailure(503, 'UNAVAILABLE', 1),
      ]) {
        var attempts = 0;
        await expectLater(
          requestEmail(
            (path, {data, token, notFoundCode}) async {
              attempts++;
              throw failure;
            },
            '/v2/auth/register',
            data: {},
            active: () => true,
          ),
          throwsA(same(failure)),
        );
        expect(attempts, 1);
      }
    },
  );
}
