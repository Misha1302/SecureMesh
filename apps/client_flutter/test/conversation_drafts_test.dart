import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/conversation_drafts.dart';

void main() {
  test(
    'deleted reply normalization preserves text and cancels captured send',
    () async {
      final controller = TextEditingController();
      final save = Completer<Map<String, dynamic>>();
      var refreshed = 0;
      var queued = 0;
      final drafts = ConversationDrafts(
        controller,
        (op, args) async {
          if (op == 'draft_get') {
            return {
              'text': 'old',
              'replyTo': {'id': 'one', 'sender': 'peer'},
            };
          }
          if (op == 'draft_put') return save.future;
          queued++;
          return {};
        },
        () => fail('write failed'),
        onReplyChanged: () => refreshed++,
      );
      await drafts.select('A');
      controller.text = 'latest typing';
      final rejected = expectLater(drafts.enqueue('A', 'id'), throwsStateError);
      save.complete({'replyDropped': true});
      await rejected;
      expect(queued, 0);
      expect(controller.text, 'latest typing');
      expect(drafts.reply, isNull);
      expect(refreshed, 1);
      await drafts.enqueue('A', 'reviewed-send');
      expect(queued, 1);
      await drafts.close();
      controller.dispose();
    },
  );

  test(
    'late reply normalization preserves newer selection and another chat',
    () async {
      for (final switchChat in [false, true]) {
        final controller = TextEditingController();
        final save = Completer<Map<String, dynamic>>();
        var writes = 0;
        var refreshed = 0;
        final drafts = ConversationDrafts(
          controller,
          (op, args) async {
            if (op == 'draft_get') {
              return {
                'text': '',
                'replyTo': {'id': 'one', 'sender': 'peer'},
              };
            }
            if (++writes == 1) return save.future;
            return {};
          },
          () => fail('write failed'),
          onReplyChanged: () => refreshed++,
        );
        await drafts.select('A');
        controller.text = 'typing';
        Future<void>? switching;
        if (switchChat) {
          switching = drafts.select('B');
        } else {
          drafts.setReply((id: 'two', sender: 'peer'));
        }
        save.complete({'replyDropped': true});
        if (switching != null) await switching;
        await Future<void>.delayed(Duration.zero);
        expect(drafts.reply?.id, switchChat ? 'one' : 'two');
        expect(refreshed, 0);
        await drafts.close();
        controller.dispose();
      }
    },
  );

  test('late reads cannot expose the previous recipient and edits survive switching', () async {
    final controller = TextEditingController();
    final delayed = Completer<void>();
    final records = {'A': 'private A', 'B': 'private B'};
    Future<Map<String, dynamic>> command(
      String op,
      Map<String, dynamic> args,
    ) async {
      final group = args['group'] as String;
      if (op == 'draft_get') {
        if (group == 'A') await delayed.future;
        return {'text': records[group] ?? ''};
      }
      records[group] = args['text'] as String;
      return {};
    }

    final drafts = ConversationDrafts(
      controller,
      command,
      () => fail('write failed'),
    );
    final first = drafts.select('A');
    final second = drafts.select('B');
    expect(controller.text, '');
    expect(drafts.readyFor('A'), isFalse);
    delayed.complete();
    await first;
    await second;
    expect(controller.text, 'private B');
    controller.text = 'edited B';
    final switching = drafts.select('A');
    expect(controller.text, '');
    await switching;
    expect(controller.text, 'private A');
    await drafts.close();
    expect(controller.text, '');
    expect(records['B'], 'edited B');
    controller.dispose();
  });

  test(
    'reply selection follows the encrypted draft and is consumed on enqueue',
    () async {
      final controller = TextEditingController();
      final records = <String, Map<String, dynamic>>{};
      final queued = <Map<String, dynamic>>[];
      Future<Map<String, dynamic>> command(
        String op,
        Map<String, dynamic> args,
      ) async {
        final group = args['group'] as String;
        if (op == 'draft_get') return records[group] ?? {'text': ''};
        if (op == 'draft_put') records[group] = Map.of(args);
        if (op == 'queue') {
          queued.add(Map.of(args));
          records.remove(group);
        }
        return {};
      }

      final drafts = ConversationDrafts(
        controller,
        command,
        () => fail('write failed'),
      );
      await drafts.select('A');
      const target = (id: '123', sender: 'alice');
      expect(drafts.copyToEmptyDraft('B', 'wrong recipient'), isFalse);
      expect(drafts.copyToEmptyDraft('A', 'held text'), isTrue);
      expect(drafts.copyToEmptyDraft('A', 'replacement'), isFalse);
      expect(queued, isEmpty);
      await drafts.select('B');
      await drafts.select('A');
      expect(controller.text, 'held text');
      controller.clear();
      drafts.setReply(target);
      controller.text = 'reply text';
      await drafts.select('B');
      expect(drafts.reply, isNull);
      await drafts.select('A');
      expect(drafts.reply, target);
      expect(controller.text, 'reply text');
      drafts.setReply(null);
      await drafts.select('A');
      expect(drafts.reply, isNull);
      drafts.setReply(target);
      await drafts.enqueue('A', 'new-id');
      expect(queued.single['replyTo'], {'id': '123', 'sender': 'alice'});
      expect(drafts.reply, isNull);
      expect(controller.text, '');
      await drafts.close();
      controller.dispose();
    },
  );

  test(
    'an encrypted reaction preserves the active text and reply draft',
    () async {
      final controller = TextEditingController();
      final commands = <(String, Map<String, dynamic>)>[];
      final drafts = ConversationDrafts(controller, (op, args) async {
        commands.add((op, args));
        return op == 'draft_get'
            ? {
                'text': 'existing draft',
                'replyTo': {'id': 'earlier', 'sender': 'me'},
              }
            : {};
      }, () => fail('write failed'));
      await drafts.select('A');
      await drafts.enqueueReaction('A', 'new-id', (
        id: 'latest',
        sender: 'peer',
        emoji: '👍',
      ));
      expect(commands.last.$1, 'reaction_queue');
      expect(commands.last.$2, {
        'group': 'A',
        'id': 'new-id',
        'target': {'id': 'latest', 'sender': 'peer'},
        'emoji': '👍',
      });
      expect(controller.text, 'existing draft');
      expect(drafts.reply, (id: 'earlier', sender: 'me'));
      await drafts.close();
      await expectLater(
        drafts.enqueueReaction('A', 'after-lock', (
          id: 'latest',
          sender: 'peer',
          emoji: '👍',
        )),
        throwsStateError,
      );
      expect(commands.length, 2);
      controller.dispose();
    },
  );

  test('queue completion preserves edits made in flight and lock drains pending saves', () async {
    final controller = TextEditingController();
    final sent = Completer<void>();
    final started = Completer<void>();
    final commands = <String>[];
    Future<Map<String, dynamic>> command(
      String op,
      Map<String, dynamic> args,
    ) async {
      commands.add(op);
      if (op == 'draft_get') return {'text': ''};
      if (op == 'queue') {
        expect(args['submittedDraft'], ' draft ');
        expect(args['text'], 'draft');
        started.complete();
        await sent.future;
      }
      return {};
    }

    final drafts = ConversationDrafts(
      controller,
      command,
      () => fail('write failed'),
    );
    await drafts.select('A');
    controller.text = ' draft ';
    final submitting = drafts.enqueue('A', 'id');
    await started.future;
    controller.text = 'second';
    sent.complete();
    await submitting;
    expect(controller.text, 'second');
    await drafts.close();
    expect(commands, ['draft_get', 'draft_put', 'queue', 'draft_put']);
    controller.dispose();
  });
}
