import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/vault_lifecycle.dart';

void main() {
  test(
    'legacy and standard open; stronger or malformed policy stays locked',
    () {
      expect(supportsLocalProfile({}), isTrue);
      expect(supportsLocalProfile({'securityProfile': 'standard'}), isTrue);
      for (final value in ['high', 'maximum', 'future', 1, null]) {
        expect(supportsLocalProfile({'securityProfile': value}), isFalse);
      }
    },
  );
  testWidgets(
    'input renews idle deadline but background events never extend grace',
    (t) async {
      var locks = 0;
      final vault = VaultLifecycle(() => locks++, now: t.binding.clock.now);
      vault.open();
      await t.pump(const Duration(minutes: 4));
      vault.activity();
      await t.pump(const Duration(minutes: 4));
      expect(locks, 0);
      vault.hide();
      await t.pump(const Duration(seconds: 29));
      vault.hide();
      vault.activity();
      await t.pump(const Duration(seconds: 1));
      expect(locks, 1);
      vault.resume();
      await t.pump(const Duration(minutes: 5));
      expect(locks, 1);
    },
  );
  testWidgets(
    'return after grace locks before accepting input even with suspended timers',
    (t) async {
      var now = DateTime.utc(2026), locks = 0;
      final vault = VaultLifecycle(() => locks++, now: () => now)
        ..open()
        ..hide();
      now = now.add(const Duration(seconds: 30));
      vault.resume();
      expect(locks, 1);
      vault.open();
      now = now.add(const Duration(minutes: 5));
      vault.activity();
      expect(locks, 2);
    },
  );
  testWidgets(
    'keep-alive keeps the profile open in background and restarts idle on return',
    (t) async {
      var locks = 0;
      final vault = VaultLifecycle(() => locks++, now: t.binding.clock.now)
        ..open()
        ..setBackgroundKeepAlive(true)
        ..hide();
      await t.pump(const Duration(minutes: 30));
      expect(locks, 0);
      vault.resume();
      await t.pump(const Duration(minutes: 4));
      expect(locks, 0);
      await t.pump(const Duration(minutes: 1));
      expect(locks, 1);
    },
  );
  testWidgets('disabling keep-alive while hidden restores grace period', (
    t,
  ) async {
    var locks = 0;
    final vault = VaultLifecycle(() => locks++, now: t.binding.clock.now)
      ..open()
      ..setBackgroundKeepAlive(true)
      ..hide();
    await t.pump(const Duration(seconds: 10));
    vault.setBackgroundKeepAlive(false);
    await t.pump(const Duration(seconds: 30));
    expect(locks, 1);
  });
  testWidgets(
    'disabling keep-alive after a long background wait starts a fresh grace',
    (t) async {
      var locks = 0;
      final vault = VaultLifecycle(() => locks++, now: t.binding.clock.now)
        ..open()
        ..setBackgroundKeepAlive(true)
        ..hide();
      await t.pump(const Duration(minutes: 10));
      vault.setBackgroundKeepAlive(false);
      expect(locks, 0);
      await t.pump(const Duration(seconds: 29));
      expect(locks, 0);
      await t.pump(const Duration(seconds: 1));
      expect(locks, 1);
    },
  );
  testWidgets('keep-alive enabled while already hidden suspends grace', (
    t,
  ) async {
    var locks = 0;
    final vault = VaultLifecycle(() => locks++, now: t.binding.clock.now)
      ..open()
      ..hide();
    await t.pump(const Duration(seconds: 10));
    vault.setBackgroundKeepAlive(true);
    await t.pump(const Duration(minutes: 30));
    expect(locks, 0);
    vault.resume();
    await t.pump(const Duration(minutes: 4));
    expect(locks, 0);
    await t.pump(const Duration(minutes: 1));
    expect(locks, 1);
  });
  testWidgets(
    'return inside grace keeps original idle deadline; explicit close cancels timer',
    (t) async {
      var locks = 0;
      final vault = VaultLifecycle(() => locks++, now: t.binding.clock.now)
        ..open();
      await t.pump(const Duration(minutes: 4, seconds: 50));
      vault.hide();
      await t.pump(const Duration(seconds: 5));
      vault.resume();
      await t.pump(const Duration(seconds: 5));
      expect(locks, 1);
      vault.open();
      vault.close();
      await t.pump(const Duration(minutes: 5));
      expect(locks, 1);
    },
  );
}
