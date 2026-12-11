import 'package:flutter/widgets.dart';

typedef DraftCommand = Future<Map<String, dynamic>> Function(
  String operation,
  Map<String, dynamic> args,
);

/// A single unlocked profile owns this queue, including its captured native store.
/// A conversation change invalidates any prior read before touching the controller.
class ConversationDrafts {
  ConversationDrafts(
    this.controller,
    this.command,
    this.onWriteFailure, {
    this.onReplyChanged,
  }) {
    controller.addListener(_edited);
  }

  final TextEditingController controller;
  final DraftCommand command;
  final VoidCallback onWriteFailure;
  final VoidCallback? onReplyChanged;
  Future<void> _tail = Future.value();
  String? _group;
  String _last = '';
  ({String id, String sender})? _reply;
  ({String id, String sender})? get reply => _reply;

  bool copyToEmptyDraft(String group, String text) {
    if (!readyFor(group) || controller.text.isNotEmpty || _reply != null) {
      return false;
    }
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    return true;
  }

  void setReply(({String id, String sender})? target) {
    if (!readyFor(_group) || target == _reply) return;
    _reply = target;
    _persist();
  }

  int _generation = 0;
  int _edits = 0;
  bool _closed = false;
  bool _ready = false;

  bool readyFor(String? group) =>
      !_closed && _ready && group != null && _group == group;

  Future<T> _ordered<T>(Future<T> Function() work) {
    final next = _tail.then((_) => work());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  void _replace(String text) {
    _last = text;
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  Future<void> select(String? group) async {
    final epoch = ++_generation;
    _group = group;
    _ready = false;
    _reply = null;
    _replace('');
    if (group == null || _closed) return;
    final result = await _ordered(() => command('draft_get', {'group': group}));
    if (_closed || _generation != epoch) return;
    final ref = result['replyTo'];
    if (ref case {'id': String id, 'sender': String sender}) {
      _reply = (id: id, sender: sender);
    }
    _replace(result['text'] as String);
    _ready = true;
  }

  void _edited() {
    if (!readyFor(_group) || _last == controller.text) return;
    _last = controller.text;
    _persist();
  }

  void _persist() {
    final group = _group;
    final text = controller.text;
    final ref = _reply;
    _edits++;
    final epoch = _generation;
    _ordered(() async {
      final result = await command('draft_put', {
        'group': group,
        'text': text,
        if (ref != null) 'replyTo': {'id': ref.id, 'sender': ref.sender},
      });
      if (result['replyDropped'] == true &&
          !_closed &&
          _generation == epoch &&
          _reply == ref &&
          ref != null) {
        _reply = null;
        _edits++;
        onReplyChanged?.call();
      }
    }).then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (!_closed && _generation == epoch) onWriteFailure();
      },
    );
  }

  Future<void> enqueue(String group, String id) async {
    if (!readyFor(group)) throw StateError('Draft is unavailable');
    final epoch = _generation;
    final edits = _edits;
    final draft = controller.text;
    final ref = _reply;
    await _ordered(() {
      // A prior draft save may have cleared a deleted reply while this send
      // waited. Keep the text for review; do not silently change its meaning.
      if (_generation != epoch || _reply != ref) {
        throw StateError(
          'Reply target changed; review the draft before sending',
        );
      }
      return command('queue', {
        'group': group,
        'id': id,
        'text': draft.trim(),
        'submittedDraft': draft,
        if (ref != null) 'replyTo': {'id': ref.id, 'sender': ref.sender},
      });
    });
    if (!_closed && epoch == _generation && _edits == edits) {
      _reply = null;
      _replace('');
    }
  }

  /// Queues an encrypted reaction without consuming an existing text or reply draft.
  Future<void> enqueueReaction(
    String group,
    String id,
    ({String id, String sender, String emoji}) reply,
  ) async {
    if (!readyFor(group)) throw StateError('Draft is unavailable');
    await _ordered(
      () => command('reaction_queue', {
        'group': group,
        'id': id,
        'emoji': reply.emoji,
        'target': {'id': reply.id, 'sender': reply.sender},
      }),
    );
  }

  /// Queues an authenticated edit independently of the active composer draft.
  Future<void> enqueueEdit(
    String group,
    String id,
    ({String id, String sender}) target,
    String text,
  ) async {
    if (!readyFor(group)) throw StateError('Draft is unavailable');
    await _ordered(
      () => command('edit_queue', {
        'group': group,
        'id': id,
        'target': {'id': target.id, 'sender': target.sender},
        'text': text,
      }),
    );
  }

  /// Requests participant deletion; it cannot erase copies retained elsewhere.
  Future<void> enqueueDelete(
    String group,
    String id,
    ({String id, String sender}) target,
  ) async {
    if (!readyFor(group)) throw StateError('Draft is unavailable');
    await _ordered(
      () => command('delete_queue', {
        'group': group,
        'id': id,
        'target': {'id': target.id, 'sender': target.sender},
      }),
    );
  }

  Future<void> close() {
    if (!_closed) {
      _closed = true;
      controller.removeListener(_edited);
      _replace('');
    }
    return _tail;
  }
}
