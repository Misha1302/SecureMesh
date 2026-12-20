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
  bool _keepAlive = false, _hidden = false;

  bool get _suspended => _hidden && _keepAlive;

  void close() {
    _timer?.cancel();
    _idleUntil = _hiddenUntil = _last = null;
    _hidden = false;
    _keepAlive = false;
  }

  void setBackgroundKeepAlive(bool enabled) {
    if (_keepAlive == enabled) return;
    if (_idleUntil == null) {
      _keepAlive = enabled;
      return;
    }
    final time = _check();
    if (time == null) {
      _keepAlive = enabled;
      return;
    }
    _keepAlive = enabled;
    if (!_hidden) return;
    if (enabled) {
      _hiddenUntil = null;
      _timer?.cancel();
    } else {
      _hiddenUntil = time.add(grace);
      _schedule(time);
    }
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
    if (_suspended) {
      _last = time;
      _idleUntil = time.add(idle);
      return time;
    }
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
    if (_suspended) return;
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
    if (time == null || _hidden) return;
    _hidden = true;
    if (_keepAlive) {
      _timer?.cancel();
      return;
    }
    _hiddenUntil = time.add(grace);
    _schedule(time);
  }

  void resume() {
    final time = _check();
    if (time == null || !_hidden) return;
    if (_keepAlive && _hiddenUntil == null) {
      _hidden = false;
      _idleUntil = time.add(idle);
      _schedule(time);
      return;
    }
    _hidden = false;
    _hiddenUntil = null;
    _schedule(time);
  }
}
