import 'dart:async';
import 'dart:io';

import 'delivery_diagnostics.dart';
import 'linux_notifications.dart' show isNewIncomingText;
import 'roster_reconciliation.dart';
import 'transport.dart';

typedef CryptoCommand = Future<Map<String, dynamic>> Function(
  String, [
  Map<String, dynamic>,
]);

// A reconnect or an incomplete sync page invalidates a previously scheduled write.
class _GroupNeedsSync implements Exception {
  const _GroupNeedsSync();
}

class DeliveryProgress {
  DeliveryProgress(
    this.sent,
    this.received,
    this.queued, {
    this.active = false,
    this.connected = false,
    this.weak = false,
    this.heldGroups = const {},
    this.onlyHeld = false,
  });
  final int sent, received, queued;
  final bool active;
  final bool connected, weak, onlyHeld;
  final Set<String> heldGroups;
  Duration get delay => Duration(
    milliseconds: queued > 0 && !onlyHeld
        ? 50
        : active || sent > 0 || received > 0
        ? 250
        : 3000,
  );
}

/// The native UI and executable network tests share this exact delivery cycle.
/// No timer owns message durability: the encrypted store owns outbox and cursor.
class NativeDelivery {
  NativeDelivery({
    required this.crypto,
    required this.transport,
    this.onIncomingText,
    this.onCallSignal,
    this.onRosterChange,
    this.rosterRequest,
    this.recoverRevokedRoster = false,
    this.directoryWrite,
    this.standardWrite,
    this.onSyncPage,
  });
  final void Function(String group)? onIncomingText;
  final void Function(String group)? onCallSignal;
  final Future<void> Function(String, Map)? onRosterChange;
  final bool recoverRevokedRoster;
  final RosterRequest? rosterRequest;
  final void Function(Map<String, dynamic> attempt, void Function() write)?
  directoryWrite;
  final void Function(Map<String, dynamic> attempt, void Function() write)?
  standardWrite;
  final void Function(
    bool hasMore,
    int rows,
    bool ready,
    int inFlight,
    int generation,
  )?
  onSyncPage;
  final CryptoCommand crypto;
  final MeshTransport transport;
  final diagnostics = DeliveryDiagnostics();
  static const _slowResponse = Duration(milliseconds: 2500);
  static const _slowReceiptInterval = Duration(seconds: 6);
  final _receiptClock = Stopwatch()..start();
  Future<void>? _receipt;
  final Map<String, Duration> _receiptAfter = {};
  final Map<String, int> _peerProcessed = {};
  final Map<String, int> _acknowledged = {};
  final Map<String, int> _verifiedThrough = {};
  final Map<String, int> _signedThrough = {};
  final Map<String, Future<void>> _sends = {};
  Future<void>? _pull;
  String? _lastListedGroup;
  Set<String> _heldGroups = const {};
  int _localPendingCount = 0;
  bool _preparingOutbox = false;
  // Replay progress below the encrypted inbox watermark is only a continuation
  // for this process. A restarted client must verify the watermark again.
  final _replayCursor = <String, String>{};
  final _syncedGeneration = <String, int>{};
  bool _ready(String group) =>
      _syncedGeneration[group] == transport.recoveryGeneration;
  Object? _error;
  StackTrace? _errorStack;
  int _sent = 0, _received = 0;
  int _fastPollsRemaining = 0;
  bool _connected = false, _weak = false;
  Object? receiptError;
  bool _closed = false, _busy = false;
  void close() {
    _closed = true;
    diagnostics.close();
  }

  Future<DeliveryProgress> tick(
    String group, {
    List<String> listedGroups = const [],
  }) async {
    if (_closed || _busy) throw StateError('DELIVERY_NOT_AVAILABLE');
    _busy = true;
    try {
      if (_error != null) {
        final error = _error!, stack = _errorStack!;
        _error = null;
        _errorStack = null;
        Error.throwWithStackTrace(error, stack);
      }
      final pending = await _outbox(dispatch: true);
      if (_closed) throw StateError('DELIVERY_NOT_AVAILABLE');
      // Refill available write slots independently of a slow sync or another
      // write's ACK. Waiting for a whole batch makes one TCP retransmission
      // stall all future writes and builds an unbounded queue on 2G.
      final waiting = <String>{};
      for (final raw in pending) {
        final message = Map<String, dynamic>.from(raw as Map);
        final destination = message['group'] as String;
        if (!_ready(destination)) {
          waiting.add(destination);
          continue;
        }
        final key = '$destination/${message['id']}';
        // Control epochs remain serial barriers. Never overtake earlier
        // application writes, including ones still awaiting durable ACKs.
        if (message['kind'] != 1) {
          if (_sends.isEmpty) _startSend(key, message);
          break;
        }
        if (_sends.containsKey(key)) continue;
        if (_sends.length >= 3) break;
        _startSend(key, message);
      }
      if (_pull == null) {
        final candidates = {
          ...listedGroups,
          if (listedGroups.isEmpty) group,
          ...waiting,
          ..._heldGroups,
        }.toList();
        final previous = candidates.indexOf(_lastListedGroup ?? '');
        final next = candidates[(previous + 1) % candidates.length];
        _lastListedGroup = next;
        _pull = _pullMessages(next)
            .catchError((Object error, StackTrace stack) {
              _syncedGeneration.remove(next);
              _rememberError(DeliveryEvent.syncFailed, error, stack);
            })
            .whenComplete(() => _pull = null);
      }
      await Future.any<void>([
        ..._sends.values,
        ?_pull,
        Future<void>.delayed(const Duration(milliseconds: 250)),
      ]);
      final sent = _sent, received = _received;
      _sent = _received = 0;
      if (_closed) throw StateError('DELIVERY_NOT_AVAILABLE');
      final remaining = await _outbox();
      if (_closed) throw StateError('DELIVERY_NOT_AVAILABLE');
      // A gap between consecutive messages in an active chat should not
      // trigger a full idle delay at both sender and recipient.
      if (sent > 0 || received > 0) {
        _fastPollsRemaining = 6;
      }
      final recentlyActive = _fastPollsRemaining > 0;
      if (recentlyActive) _fastPollsRemaining--;
      return DeliveryProgress(
        sent,
        received,
        remaining.length + _localPendingCount,
        active:
            _preparingOutbox ||
            recentlyActive ||
            _pull != null ||
            _sends.isNotEmpty,
        heldGroups: _heldGroups,
        onlyHeld:
            !_preparingOutbox && pending.isEmpty && _heldGroups.isNotEmpty,
        connected: _connected,
        weak: _weak,
      );
    } finally {
      _busy = false;
    }
  }

  Future<List> _outbox({bool dispatch = false}) async {
    try {
      final result = await crypto('outbox', {
        if (dispatch) 'dispatch': true,
        if (dispatch && directoryWrite != null) 'protectedHandoff': true,
      });
      if (dispatch) {
        _preparingOutbox = result['preparing'] == true;
        _heldGroups = (result['heldGroups'] as List? ?? const [])
            .cast<String>()
            .toSet();
      } else {
        _localPendingCount = result['localPendingCount'] as int? ?? 0;
      }
      return result['messages'] as List;
    } catch (error) {
      diagnostics.record(DeliveryEvent.outboxReadFailed, _failure(error));
      rethrow;
    }
  }

  static DeliveryFailure _failure(Object error) => switch (error) {
    TimeoutException() => DeliveryFailure.timeout,
    SocketException() => DeliveryFailure.network,
    ApiFailure(status: 401 || 403) => DeliveryFailure.authentication,
    ApiFailure() => DeliveryFailure.service,
    _ => DeliveryFailure.other,
  };

  void _rememberError(DeliveryEvent event, Object error, StackTrace stack) {
    if (_closed) return;
    diagnostics.record(event, _failure(error));
    _connected = false;
    _error ??= error;
    _errorStack ??= stack;
  }

  void _startSend(String key, Map<String, dynamic> selected) {
    final message = Map<String, dynamic>.unmodifiable(selected);
    final handoff = directoryWrite ?? standardWrite;
    final generation = transport.recoveryGeneration;
    diagnostics.record(DeliveryEvent.sendStarted);
    _sends[key] =
        () async {
              final elapsed = Stopwatch()..start();
              final ack = await transport.send(
                message,
                beforeWrite: () async {
                  if (_closed) throw StateError('DELIVERY_NOT_AVAILABLE');
                  final group = message['group'] as String;
                  if (generation != transport.recoveryGeneration) {
                    throw const _GroupNeedsSync();
                  }
                  if (handoff == null) {
                    final verdict = await crypto('dispatch_current', message);
                    if (verdict['current'] == false &&
                        verdict['alreadySaved'] == true) {
                      throw const EnvelopeAlreadySaved();
                    }
                    if (_closed || verdict['current'] != true) {
                      throw StateError('DELIVERY_NOT_AVAILABLE');
                    }
                  }
                  if (generation != transport.recoveryGeneration) {
                    throw const _GroupNeedsSync();
                  }
                  if (!_ready(group)) throw const _GroupNeedsSync();
                },
                isAlreadySaved: handoff == null
                    ? null
                    : () async {
                        if (_closed) return false;
                        try {
                          final state = await crypto('dispatch_settled', {
                            'attempt': message,
                          });
                          return !_closed && state['alreadySaved'] == true;
                        } catch (_) {
                          // Older or locked cores cannot establish a no-write result.
                          return false;
                        }
                      },
                guard: handoff == null
                    ? null
                    : (write) {
                        if (_closed) throw StateError('DELIVERY_NOT_AVAILABLE');
                        if (generation != transport.recoveryGeneration ||
                            !_ready(message['group'] as String)) {
                          throw const _GroupNeedsSync();
                        }
                        handoff(message, write);
                      },
              );
              if (_closed) {
                return; // durable ciphertext remains retryable after reopen.
              }
              _connected = true;
              _weak = elapsed.elapsed > _slowResponse;
              if (ack['durable'] != true) {
                throw StateError('DURABLE_ACK_REQUIRED');
              }
              await crypto('saved', {
                'group': message['group'],
                'id': message['id'],
                'seq': ack['serverSequence'],
              });
              diagnostics.record(DeliveryEvent.outboxCommitted);
              _sent++;
            }()
            .catchError((Object error, StackTrace stack) {
              if (error is _GroupNeedsSync ||
                  error is EnvelopeAlreadySaved ||
                  error is ProfileWriterBusy) {
                return;
              }
              _rememberError(DeliveryEvent.sendFailed, error, stack);
            })
            .whenComplete(() {
              _sends.remove(key);
            });
  }

  Future<void> _dispatchRoster(String group, Map pending) async {
    final Map ack;
    try {
      final submit = rosterRequest;
      if (submit == null) throw StateError('ROSTER_HANDOFF_REQUIRED');
      ack = await submit(Map<String, dynamic>.from(pending)) as Map;
    } on ProfileWriterBusy {
      // No bytes were enqueued. Preserve the exact pending transition and let
      // the next sync retry after the competing local writer completes.
      return;
    } on ApiFailure catch (failure) {
      if (_closed) return;
      if (failure.status != 409 || failure.code != 'ROSTER_POSITION_CONFLICT') {
        rethrow;
      }
      await crypto('roster_rejected', {
        'group': group,
        'id': pending['id'],
        'digest': pending['digest'],
        'epoch_conflict_confirmed': true,
      });
      return;
    }
    if (_closed) return;
    await crypto('roster_saved', {
      'group': group,
      'id': pending['id'],
      ...Map<String, dynamic>.from(ack),
    });
  }

  Future<void> _settleRecoveryControls(String group, List controls) async {
    for (final control in controls.cast<Map>()) {
      if (_closed) return;
      final id = control['id'] as String;
      final path = Uri(
        path: '/v1/conversations/$group/recovery-control/$id',
        queryParameters: {
          'device': control['device'] as String,
          'epoch': (control['epoch'] as int).toString(),
          'kind': (control['kind'] as int).toString(),
          'digest': control['digest'] as String,
        },
      );
      final status = await transport.https(path.toString());
      if (_closed) return;
      if (status is! Map ||
          status['committed'] is! bool ||
          status['head'] is! int ||
          const [
            'group',
            'id',
            'device',
            'epoch',
            'kind',
            'digest',
          ].any((key) => status[key] != control[key])) {
        throw StateError('INVALID_RECOVERY_CONTROL_STATUS');
      }
      if (status['committed'] == true) {
        // Only a validated contiguous journal echo can settle an accepted write.
        continue;
      }
      if (status['serverSequence'] != null) {
        throw StateError('INVALID_RECOVERY_CONTROL_STATUS');
      }
      await crypto(
        'roster_retire_recovery_control',
        Map<String, dynamic>.from(status),
      );
    }
  }

  Future<void> _pullMessages(String group) async {
    (Object, StackTrace)? reconciliationIssue;
    if (onRosterChange != null || recoverRevokedRoster) {
      try {
        final status = await crypto('roster_pending', {'group': group});
        if (_closed) return;
        final pending = status['transition'];
        if (status['reconciliation'] case final Map reservation) {
          await reconcileRevokedRoster(
            group: group,
            reservation: reservation,
            get: (path) => transport.https(path),
            crypto: crypto,
            active: () => !_closed,
          );
        } else if (pending is Map) {
          await _dispatchRoster(group, pending);
        }
      } catch (error, stack) {
        // Read-only journal sync can settle an exact accepted Commit even
        // when publishing that transition is no longer available.
        reconciliationIssue = (error, stack);
      }
      if (_closed) return;
    }
    final checkpoint = await crypto('cursor', {'group': group});
    var savedSequence = checkpoint['seq'] as int;
    final savedCursor = checkpoint['cursor'] as String;
    var needsCursorProof =
        savedCursor.isNotEmpty &&
        checkpoint['hasReceived'] == true &&
        checkpoint['cursorVerified'] != true;
    if (savedCursor.isEmpty && checkpoint['hasReceived'] == true) {
      _replayCursor.putIfAbsent(group, () => '');
    }
    var cursor = _replayCursor[group] ?? savedCursor;
    if (_closed) return;
    for (var pages = 0; pages < 10 && !_closed; pages++) {
      Map<String, dynamic> page;
      final receivedGeneration = transport.recoveryGeneration;
      try {
        final elapsed = Stopwatch()..start();
        page = await transport.sync(
          group,
          cursor,
          knownDeviceSequence: _verifiedThrough[group] ?? 0,
        );
        _connected = true;
        _weak = elapsed.elapsed > _slowResponse;
      } on ApiFailure catch (failure) {
        if (failure.code == 'INVALID_CURSOR' && cursor.isNotEmpty) {
          diagnostics.record(DeliveryEvent.cursorRestarted);
          _syncedGeneration.remove(group);
          cursor = _replayCursor[group] = '';
          continue;
        }
        rethrow;
      }
      if (_closed) return;
      final messages = page['messages'] as List;
      if (messages.isEmpty &&
          needsCursorProof &&
          !_replayCursor.containsKey(group)) {
        // Older versions could persist a valid opaque token from a duplicate
        // page below the inbox sequence. An empty page cannot bind that token.
        _syncedGeneration.remove(group);
        cursor = _replayCursor[group] = '';
        continue;
      }
      final lastSequence = messages.isEmpty
          ? 0
          : messages.last['serverSequence'] as int;
      final behindCheckpoint =
          lastSequence < savedSequence &&
          (_replayCursor.containsKey(group) || messages.isNotEmpty);
      if (behindCheckpoint && page['hasMore'] != true) {
        _syncedGeneration.remove(group);
        _replayCursor[group] = '';
        throw ApiFailure(502, 'INCOMPLETE_SYNC_REPLAY');
      }
      if (page['hasMore'] == true ||
          messages.any((m) => m['envelopeKind'] == 3)) {
        _syncedGeneration.remove(group);
      }
      onSyncPage?.call(
        page['hasMore'] == true,
        messages.length,
        _ready(group),
        _sends.length,
        receivedGeneration,
      );
      for (var i = 0; i < messages.length; i++) {
        if (_closed) return;
        final message = messages[i] as Map;
        Map? rosterTransition;
        if ((onRosterChange != null || recoverRevokedRoster) &&
            message['envelopeKind'] == 3 &&
            (message['serverSequence'] as int) > savedSequence &&
            message['senderDeviceId'] != transport.device) {
          Map? change;
          try {
            change = await transport.https(
              '/v1/conversations/$group/roster/${message['serverSequence']}',
            ) as Map;
          } on ApiFailure catch (failure) {
            if (failure.status != 404) rethrow;
          }
          if (_closed) return;
          if (change != null) {
            final t = change['transition'] as Map;
            if (t['group'] != group ||
                t['id'] != message['clientMessageId'] ||
                t['seq'] != message['serverSequence'] ||
                t['epoch'] != message['mlsEpoch'] ||
                t['committer'] != message['senderDeviceId'] ||
                t['commit'] != message['ciphertext']) {
              throw StateError('ROSTER_ENVELOPE_MISMATCH');
            }
            rosterTransition = t;
            if (recoverRevokedRoster && t['recovery'] == true) {
              await crypto('roster_authorize_recovery', {'transition': t});
            } else if (onRosterChange != null) {
              final revokedAdd =
                  t['action'] == 'add' &&
                  (await crypto('roster_is_revoked_add', {
                        'transition': t,
                      }))['revoked'] ==
                      true;
              if (!revokedAdd) await onRosterChange!(group, change);
            }
          }
        }
        if (_closed) return;
        final committed = await crypto('ingest', {
          'group': group,
          'id': message['clientMessageId'],
          'sender': message['senderDeviceId'],
          'seq': message['serverSequence'],
          'epoch': message['mlsEpoch'],
          'kind': message['envelopeKind'],
          'ciphertext': message['ciphertext'],
          'digest': message['ciphertextSha256'],
          'rosterTransition': ?rosterTransition,
          'cursor': i == messages.length - 1 && !behindCheckpoint
              ? page['nextCursor']
              : '',
        });
        if (committed['duplicate'] != true) {
          diagnostics.record(DeliveryEvent.inboxCommitted);
        }
        if (committed['event'] case {'type': 'call_control', 'accepted': true}
            when !_closed) {
          onCallSignal?.call(group);
        }
        if (!_closed && isNewIncomingText(committed, message['envelopeKind'])) {
          onIncomingText?.call(group);
        }
      }
      if (_closed) return;
      cursor = page['nextCursor'] as String;
      if (behindCheckpoint) {
        _replayCursor[group] = cursor;
        continue;
      }
      needsCursorProof = false;
      _replayCursor.remove(group);
      if (lastSequence > savedSequence) savedSequence = lastSequence;
      final processed = page['peerProcessedSequence'];
      if (processed is int && processed > (_peerProcessed[group] ?? 0)) {
        await crypto('peer_processed', {'group': group, 'seq': processed});
        _peerProcessed[group] = processed;
      }
      final proof = page['deviceProof'];
      if (proof is String && proof.length == 120) {
        final result = await crypto('device_receipt_verify', {
          'group': group,
          'deviceProof': proof,
        });
        if (result['seq'] case final int seq
            when seq > (_verifiedThrough[group] ?? 0)) {
          _verifiedThrough[group] = seq;
        }
      }
      _received += messages.length;
      if (page['hasMore'] != true) {
        if (reconciliationIssue case (final error, final stack)) {
          final status = await crypto('roster_pending', {'group': group});
          if (_closed) return;
          if (status['reconciliation'] != null ||
              status['transition'] != null) {
            _syncedGeneration.remove(group);
            _rememberError(DeliveryEvent.syncFailed, error, stack);
            return;
          }
        }
        if (recoverRevokedRoster) {
          var recovery = await crypto('roster_stage_recovery', {
            'group': group,
          });
          if (_closed) return;
          if (recovery['controls'] case final List controls
              when controls.isNotEmpty) {
            _syncedGeneration.remove(group);
            await _settleRecoveryControls(group, controls);
            if (_closed) return;
            recovery = await crypto('roster_stage_recovery', {'group': group});
            if (_closed || recovery['controls'] is List) return;
          }
          if (recovery['transition'] case final Map pending) {
            _syncedGeneration.remove(group);
            await _dispatchRoster(group, pending);
            return;
          }
        }
        _syncedGeneration[group] = receivedGeneration;
        break;
      }
    }
    if (_closed || _receipt != null || _replayCursor.containsKey(group)) return;
    // On slow links, coalesce receipt updates before signing or writing them.
    // The next eligible sync reads the latest durable sequence and proof.
    if (_receiptClock.elapsed < (_receiptAfter[group] ?? Duration.zero)) return;
    final stored = await crypto('cursor', {
      'group': group,
      'receiptAfter': _signedThrough[group] ?? 0,
    });
    final sequence = stored['seq'] as int;
    final receipt = stored['deliveryReceipt'] as Map?;
    if (stored.containsKey('deliveryReceipt') && receipt == null) {
      // This roster or admission floor cannot issue a contiguous direct-chat proof.
      _signedThrough[group] = sequence;
    }
    _scheduleReceipt(group, sequence, receipt?['proof'] as String?);
  }

  void _scheduleReceipt(String group, int seq, String? proof) {
    if (_closed ||
        _receipt != null ||
        (seq <= (_acknowledged[group] ?? 0) && proof == null)) {
      return;
    }
    // Receipt loss does not invalidate an already committed local inbox. Keep
    // one pending receipt, expose failure and retry the latest durable cursor.
    final started = _receiptClock.elapsed;
    _receipt = transport
        .ack(group, seq, deviceProof: proof)
        .then((_) {
          diagnostics.record(DeliveryEvent.receiptConfirmed);
          _acknowledged[group] = seq;
          if (proof != null) _signedThrough[group] = seq;
          final confirmed = _receiptClock.elapsed;
          if (confirmed - started > _slowResponse) {
            _receiptAfter[group] = confirmed + _slowReceiptInterval;
          } else {
            _receiptAfter.remove(group);
          }
          receiptError = null;
        })
        .catchError((Object error) {
          diagnostics.record(DeliveryEvent.receiptFailed, _failure(error));
          receiptError = error;
        })
        .whenComplete(() => _receipt = null);
  }
}
