import 'dart:collection';

/// Fixed vocabulary: code that handles network replies or user data cannot
/// accidentally append an exception message, identity, endpoint or payload.
enum DeliveryEvent {
  sendStarted,
  outboxCommitted,
  inboxCommitted,
  receiptConfirmed,
  cursorRestarted,
  sendFailed,
  syncFailed,
  receiptFailed,
  outboxReadFailed,
}

enum DeliveryFailure { timeout, network, authentication, service, other }

class DeliveryDiagnostics {
  static const capacity = 64;
  final _clock = Stopwatch()..start();
  final _recent = ListQueue<String>(capacity);
  List<String> _lastFailure = const [];
  bool _closed = false;

  List<String> get lastFailure => _lastFailure;

  /// Snapshot of the current bounded journal: `+<sec>s <event>[ <failure>]`.
  List<String> get events => List.unmodifiable(_recent);

  void record(DeliveryEvent event, [DeliveryFailure? failure]) {
    if (_closed) return;
    if (_recent.length == capacity) _recent.removeFirst();
    final elapsed = _clock.elapsed.inSeconds;
    final outcome = failure == null ? '' : ' ${failure.name}';
    _recent.add('+${elapsed}s ${event.name}$outcome');
    if (failure != null) _lastFailure = List.unmodifiable(_recent);
  }

  void close() {
    _closed = true;
    _clock.stop();
    _recent.clear();
    _lastFailure = const [];
  }
}
