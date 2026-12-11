import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/conversation_drafts.dart';

const target = (id: 'original-message', sender: 'self-device');

void main() {
  test(
    'edit then delete serialize without consuming current text or reply',
    () async {
      final controller = TextEditingController();
      final started = Completer<void>();
      final release = Completer<void>();
      final calls = <(String, Map<String, dynamic>)>[];
      final drafts = ConversationDrafts(controller, (op, args) async {
        calls.add((op, Map.of(args)));
        if (op == 'draft_get') {
          return {
            'text': 'unrelated draft',
            'replyTo': {'id': 'quoted', 'sender': 'peer'},
          };
        }
        if (op == 'edit_queue') {
          started.complete();
          await release.future;
        }
        return {};
      }, () => fail('unexpected draft failure'));
      await drafts.select('A');
      final editing = drafts.enqueueEdit(
        'A',
        'edit-action',
        target,
        'new message text',
      );
      await started.future;
      final deleting = drafts.enqueueDelete('A', 'delete-action', target);
      controller.text = 'draft changed during edit';
      await Future<void>.delayed(Duration.zero);
      expect(calls.map((entry) => entry.$1), ['draft_get', 'edit_queue']);
      release.complete();
      await Future.wait([editing, deleting]);
      expect(controller.text, 'draft changed during edit');
      expect(drafts.reply, (id: 'quoted', sender: 'peer'));
      await drafts.close();
      expect(calls.map((entry) => entry.$1), [
        'draft_get',
        'edit_queue',
        'delete_queue',
        'draft_put',
      ]);
      expect(calls[1].$2, {
        'group': 'A',
        'id': 'edit-action',
        'target': {'id': target.id, 'sender': target.sender},
        'text': 'new message text',
      });
      expect(calls[2].$2, {
        'group': 'A',
        'id': 'delete-action',
        'target': {'id': target.id, 'sender': target.sender},
      });
      controller.dispose();
    },
  );

  test('pending edit stays in original chat and neither mutation starts after lock', () async {
    final controller = TextEditingController();
    final started = Completer<void>();
    final release = Completer<void>();
    final calls = <(String, Map<String, dynamic>)>[];
    final drafts = ConversationDrafts(controller, (op, args) async {
      calls.add((op, Map.of(args)));
      if (op == 'draft_get') return {'text': 'draft-${args['group']}'};
      if (op == 'edit_queue') {
        started.complete();
        await release.future;
      }
      return {};
    }, () => fail('unexpected draft failure'));
    await drafts.select('A');
    final editing = drafts.enqueueEdit(
      'A',
      'accepted-edit',
      target,
      'replacement',
    );
    await started.future;
    final switching = drafts.select('B');
    await expectLater(
      drafts.enqueueDelete('A', 'stale-delete', target),
      throwsStateError,
    );
    release.complete();
    await Future.wait([editing, switching]);
    expect(controller.text, 'draft-B');
    expect(calls[1].$2['group'], 'A');
    await drafts.close();
    await expectLater(
      drafts.enqueueEdit('B', 'closed-edit', target, 'closed'),
      throwsStateError,
    );
    await expectLater(
      drafts.enqueueDelete('B', 'closed-delete', target),
      throwsStateError,
    );
    expect(calls.map((entry) => entry.$1), [
      'draft_get',
      'edit_queue',
      'draft_get',
    ]);
    controller.dispose();
  });
}
