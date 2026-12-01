import 'dart:async';

/// Legacy encrypted profiles predate the mode field. Unknown modes stay locked.
bool supportsLocalProfile(Map<String, dynamic> profile) =>
    !profile.containsKey('securityProfile') ||
    profile['securityProfile'] == 'standard';

/// Standard mode. Deadlines are checked synchronously on return from suspension
/// because a platform can defer timer callbacks until after focus is restored.
class VaultLifecycle {
  VaultLifecycle(this.onLock, {DateTime Function()? now})
    : now = now ?? DateTime.now;
  final void Function() onLock;
  final DateTime Function() now;
  static const idle = Duration(minutes: 5), grace = Duration(seconds: 30);
  DateTime? _idleUntil, _hiddenUntil, _last;
  Timer? _timer;

  void close() {
    _timer?.cancel();
    _idleUntil = _hiddenUntil = _last = null;
  }

  void open() {
    close();
    final time = now();
    _last = time;
    _idleUntil = time.add(idle);
    _schedule(time);
  }

  DateTime? _check() {
    if (_idleUntil == null) return null;
    final time = now();
    if (time.isBefore(_last!) || !time.isBefore(_deadline)) {
      _expire();
      return null;
    }
    _last = time;
    return time;
  }

  DateTime get _deadline =>
      _hiddenUntil?.isBefore(_idleUntil!) == true ? _hiddenUntil! : _idleUntil!;

  void _expire() {
    close();
    onLock();
  }

  void _schedule(DateTime time) {
    _timer?.cancel();
    _timer = Timer(_deadline.difference(time), _expire);
  }

  void activity() {
    final time = _check();
    if (time == null || _hiddenUntil != null) return;
    _idleUntil = time.add(idle);
    _schedule(time);
  }

  void hide() {
    final time = _check();
    if (time == null || _hiddenUntil != null) return;
    _hiddenUntil = time.add(grace);
    _schedule(time);
  }

  void resume() {
    final time = _check();
    if (time == null || _hiddenUntil == null) return;
    _hiddenUntil = null;
    _schedule(time);
  }
}
