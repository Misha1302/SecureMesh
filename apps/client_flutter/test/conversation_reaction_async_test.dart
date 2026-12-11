import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/conversation_drafts.dart';

const target = (id: 'message-a', sender: 'peer-a', emoji: '❤️');

void main() {
  test(
    'reaction waits for prior draft write and preserves in-flight edits',
    () async {
      final controller = TextEditingController();
      final writeStarted = Completer<void>();
      final releaseWrite = Completer<void>();
      final reactionStarted = Completer<void>();
      final releaseReaction = Completer<void>();
      final calls = <(String, Map<String, dynamic>)>[];
      var writes = 0;
      final drafts = ConversationDrafts(controller, (op, args) async {
        calls.add((op, Map.of(args)));
        if (op == 'draft_get') return {'text': 'original'};
        if (op == 'draft_put' && writes++ == 0) {
          writeStarted.complete();
          await releaseWrite.future;
        }
        if (op == 'reaction_queue') {
          reactionStarted.complete();
          await releaseReaction.future;
        }
        return {};
      }, () => fail('unexpected draft write failure'));
      await drafts.select('A');
      controller.text = 'draft before reaction';
      await writeStarted.future;
      final reaction = drafts.enqueueReaction('A', 'reaction-a', target);
      await Future<void>.delayed(Duration.zero);
      expect(reactionStarted.isCompleted, isFalse);
      controller.text = 'draft edited while waiting';
      drafts.setReply((id: 'different-message', sender: 'other-peer'));
      releaseWrite.complete();
      await reactionStarted.future;
      expect(calls.map((entry) => entry.$1), [
        'draft_get',
        'draft_put',
        'reaction_queue',
      ]);
      expect(calls.last.$2['group'], 'A');
      expect(calls.last.$2['target'], {
        'id': target.id,
        'sender': target.sender,
      });
      releaseReaction.complete();
      await reaction;
      expect(controller.text, 'draft edited while waiting');
      expect(drafts.reply, (id: 'different-message', sender: 'other-peer'));
      await drafts.close();
      expect(calls.map((entry) => entry.$1), [
        'draft_get',
        'draft_put',
        'reaction_queue',
        'draft_put',
        'draft_put',
      ]);
      expect(calls.last.$2['text'], 'draft edited while waiting');
      expect(calls.last.$2['replyTo'], {
        'id': 'different-message',
        'sender': 'other-peer',
      });
      controller.dispose();
    },
  );

  test(
    'late reaction stays bound to A when B then C replace the draft',
    () async {
      final controller = TextEditingController();
      final started = Completer<void>();
      final release = Completer<void>();
      final reactions = <Map<String, dynamic>>[];
      final drafts = ConversationDrafts(controller, (op, args) async {
        if (op == 'draft_get') {
          final group = args['group'];
          return {
            'text': 'draft-$group',
            'replyTo': {'id': 'reply-$group', 'sender': 'peer-$group'},
          };
        }
        if (op == 'reaction_queue') {
          reactions.add(Map.of(args));
          started.complete();
          await release.future;
        }
        return {};
      }, () => fail('unexpected write failure'));
      await drafts.select('A');
      final reaction = drafts.enqueueReaction('A', 'reaction-a', target);
      await started.future;
      final selectingB = drafts.select('B');
      final selectingC = drafts.select('C');
      expect(drafts.readyFor('A'), isFalse);
      await expectLater(
        drafts.enqueueReaction('A', 'stale-action', target),
        throwsStateError,
      );
      release.complete();
      await Future.wait([reaction, selectingB, selectingC]);
      expect(reactions.single['group'], 'A');
      expect(reactions.single['id'], 'reaction-a');
      expect(controller.text, 'draft-C');
      expect(drafts.reply, (id: 'reply-C', sender: 'peer-C'));
      expect(drafts.readyFor('C'), isTrue);
      await drafts.close();
      controller.dispose();
    },
  );

  test('lock drains accepted reaction and rejects later actions without restoring text', () async {
    final controller = TextEditingController();
    final started = Completer<void>();
    final release = Completer<void>();
    final calls = <String>[];
    final drafts = ConversationDrafts(controller, (op, args) async {
      calls.add(op);
      if (op == 'draft_get') return {'text': 'saved draft'};
      if (op == 'reaction_queue') {
        started.complete();
        await release.future;
      }
      return {};
    }, () => fail('unexpected write failure'));
    await drafts.select('A');
    final reaction = drafts.enqueueReaction(
      'A',
      'accepted-before-lock',
      target,
    );
    await started.future;
    var drained = false;
    final closing = drafts.close().then((_) => drained = true);
    expect(controller.text, isEmpty);
    expect(drafts.readyFor('A'), isFalse);
    await expectLater(
      drafts.enqueueReaction('A', 'after-lock', target),
      throwsStateError,
    );
    await Future<void>.delayed(Duration.zero);
    expect(drained, isFalse);
    release.complete();
    await reaction;
    await closing;
    expect(drained, isTrue);
    expect(controller.text, isEmpty);
    expect(calls, ['draft_get', 'reaction_queue']);
    controller.dispose();
  });

  test(
    'reaction failure preserves draft and reply without poisoning persistence',
    () async {
      final controller = TextEditingController();
      final started = Completer<void>();
      final release = Completer<void>();
      final persisted = <Map<String, dynamic>>[];
      final drafts = ConversationDrafts(controller, (op, args) async {
        if (op == 'draft_get') {
          return {
            'text': 'saved',
            'replyTo': {'id': 'reply', 'sender': 'peer'},
          };
        }
        if (op == 'reaction_queue') {
          started.complete();
          await release.future;
          throw StateError('native store rejected reaction');
        }
        if (op == 'draft_put') persisted.add(Map.of(args));
        return {};
      }, () => fail('reaction failure is not a draft write failure'));
      await drafts.select('A');
      final reaction = drafts.enqueueReaction('A', 'failed-reaction', target);
      final failure = expectLater(reaction, throwsStateError);
      await started.future;
      controller.text = 'new draft';
      release.complete();
      await failure;
      expect(controller.text, 'new draft');
      expect(drafts.reply, (id: 'reply', sender: 'peer'));
      await drafts.close();
      expect(persisted.single['text'], 'new draft');
      expect(persisted.single['replyTo'], {'id': 'reply', 'sender': 'peer'});
      controller.dispose();
    },
  );
}
