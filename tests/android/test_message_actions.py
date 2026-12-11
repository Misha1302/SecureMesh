import unittest
from unittest.mock import Mock, patch
from xml.etree.ElementTree import Element

import message_actions as actions


class MessageActionHarnessTests(unittest.TestCase):
    def test_peer_wait_requires_decrypted_projection_after_sync(self):
        peer = Mock()
        peer.call.side_effect = [
            {'messages': [{'id': 'target', 'text': 'old', 'edited': False}]},
            {'messages': [{'id': 'target', 'text': 'new', 'edited': True}]},
        ]
        delivery = Mock()
        with patch.object(actions.time, 'sleep'):
            row = actions.await_peer(peer, 'token', 'group', delivery,
                                     lambda m: m['text'] == 'new' and m['edited'])
        self.assertEqual(row['text'], 'new')
        self.assertEqual(delivery.sync.call_count, 2)
        peer.call.assert_called_with('timeline', group='group')

    def test_duplicate_projection_fails_instead_of_accepting_first(self):
        peer = Mock()
        peer.call.return_value = {'messages': [{'id': 'same'}, {'id': 'same'}]}
        with self.assertRaises(AssertionError):
            actions.await_peer(peer, 'token', 'group', Mock(), lambda m: True)

    def test_confirmation_does_not_select_title_or_disabled_button(self):
        nodes = [Element('node', text='Delete message?', enabled='true'),
                 Element('node', text='Delete', enabled='false'),
                 Element('node', text='Delete', enabled='true')]
        def select(_, predicate):
            return next(n for n in nodes if predicate(n))
        with patch.object(actions, 'wait_node', side_effect=select):
            self.assertIs(actions.exact_button('Delete'), nodes[2])

    def test_draft_retention_rejects_appended_or_truncated_text(self):
        nodes = [Element('node', {'class': 'android.widget.EditText', 'text': 'draft-extra'}),
                 Element('node', {'class': 'android.widget.EditText', 'text': 'draft'})]
        def select(_, predicate):
            self.assertFalse(predicate(nodes[0]))
            self.assertTrue(predicate(nodes[1]))
            return nodes[1]
        with patch.object(actions, 'wait_node', side_effect=select):
            actions.draft_retained('draft')

    def test_menu_waits_for_stable_clickable_bubble_after_keyboard_resize(self):
        def node(rect, kind='android.view.View', clickable='true'):
            return Element('node', {'class': kind, 'text': 'target', 'bounds': rect,
                                    'clickable': clickable})
        def select(_, predicate):
            self.assertFalse(predicate(node('[0,0][100,50]', 'android.widget.EditText')))
            self.assertFalse(predicate(node('[0,0][100,50]')))
            settled = node('[0,100][100,150]')
            self.assertFalse(predicate(settled))
            self.assertTrue(predicate(settled))
            return settled
        with patch.object(actions, 'wait_node', side_effect=select), patch.object(actions, 'adb') as adb:
            actions.open_actions('target')
        adb.assert_called_once_with('shell', 'input', 'tap', '50', '125')

    def test_expired_peer_budget_does_not_claim_success(self):
        peer = Mock()
        with self.assertRaises(AssertionError):
            actions.await_peer(peer, 'token', 'group', Mock(), lambda m: True, timeout=0)
        peer.call.assert_not_called()


if __name__ == '__main__':
    unittest.main()
