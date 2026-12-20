import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/background_policy.dart';

void main() {
  test('background notifications require platform, unlock, setting and no lock', () {
    for (final platform in [true, false]) {
      for (final unlocked in [true, false]) {
        for (final notifications in [true, false]) {
          for (final lockWhenHidden in [true, false]) {
            final expected =
                platform && unlocked && notifications && !lockWhenHidden;
            expect(
              backgroundNotificationsPolicy(
                platformSupports: platform,
                unlocked: unlocked,
                notifications: notifications,
                lockWhenHidden: lockWhenHidden,
              ),
              expected,
              reason:
                  'platform=$platform unlocked=$unlocked '
                  'notifications=$notifications lockWhenHidden=$lockWhenHidden',
            );
          }
        }
      }
    }
  });
  test('a stopped background service never allows keep-alive', () {
    for (final platform in [true, false]) {
      for (final unlocked in [true, false]) {
        for (final notifications in [true, false]) {
          for (final lockWhenHidden in [true, false]) {
            expect(
              backgroundNotificationsPolicy(
                platformSupports: platform,
                unlocked: unlocked,
                notifications: notifications,
                lockWhenHidden: lockWhenHidden,
                stopped: true,
              ),
              isFalse,
              reason:
                  'platform=$platform unlocked=$unlocked '
                  'notifications=$notifications lockWhenHidden=$lockWhenHidden',
            );
          }
        }
      }
    }
  });
}
