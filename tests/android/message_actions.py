"""Installed Android UI message actions with a separate real SQLCipher/MLS peer.

Only called by interop.py after its disposable emulator/profile setup. No mocks
or direct mutation of the phone's database substitutes for UI actions.
"""
import secrets
import time

from android_ui import adb, bounds, composer_button, tap, text_node
from android_ui import type_challenge, wait_node


def labels(node):
    return ' '.join(node.get(k, '') for k in ('text', 'content-desc', 'hint'))


def exact_button(*values):
    # Substring matching "Delete" also matches the confirmation title.
    return wait_node('action button', lambda n: n.get('enabled') == 'true' and
                     any(n.get(k, '') in values for k in ('text', 'content-desc')))


def open_actions(value):
    previous = None
    def stable_bubble(node):
        nonlocal previous
        if value not in labels(node) or node.get('class') == 'android.widget.EditText' or node.get('clickable') != 'true':
            return False
        current = bounds(node)
        stable = current == previous
        previous = current
        return stable
    # Closing the IME animates the bottom-aligned timeline. Require a second
    # fresh dump at unchanged bounds before tapping, as swipe_reply does.
    node = wait_node('stable message bubble', stable_bubble)
    x1, y1, x2, y2 = bounds(node)
    x, y = (x1 + x2) // 2, (y1 + y2) // 2
    # Current timeline exposes the same MenuAnchor on a normal tap. Avoid
    # Android28 shell-swipe TOOL_TYPE_UNKNOWN gesture differences.
    adb('shell', 'input', 'tap', str(x), str(y))


def await_peer(peer, token, group, delivery, predicate, timeout=90):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        delivery.sync(peer, token, group)
        rows = peer.call('timeline', group=group)['messages']
        matches = [row for row in rows if predicate(row)]
        if matches:
            if len(matches) != 1:
                raise AssertionError('Expected exactly one matching peer message')
            return matches[0]
        time.sleep(.25)
    raise AssertionError('Native peer did not decrypt the expected UI action')


def draft_retained(value):
    wait_node('retained composer draft', lambda n:
              n.get('class') == 'android.widget.EditText' and n.get('text') == value)


def exercise_actions(peer, token, group, delivery):
    original = 'Action' + secrets.token_hex(10)
    edited = 'Edited' + secrets.token_hex(10)
    draft = 'Draft' + secrets.token_hex(10)
    type_challenge(original)
    tap(composer_button('send'))
    source = await_peer(peer, token, group, delivery, lambda m: m.get('text') == original)
    target_id = source['id']
    type_challenge(draft)

    open_actions(original)
    tap(text_node('Реакция «Огонь»', 'React with Fire emoji'))
    await_peer(peer, token, group, delivery, lambda m: m['id'] == target_id and any(
        r.get('emoji') == '🔥' and r.get('count') == 1 and r.get('own') is False
        for r in m.get('reactions', [])))
    draft_retained(draft)

    open_actions(original)
    tap(exact_button('Изменить текст', 'Edit message'))
    editor = wait_node('replacement editor', lambda n:
                       n.get('class') == 'android.widget.EditText' and original in labels(n))
    tap(editor)
    adb('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END')
    # Synthetic ASCII fixture: one DEL per character, valid on both API28/35.
    adb('shell', 'input', 'keyevent', *(['KEYCODE_DEL'] * len(original)))
    adb('shell', 'input', 'text', edited)
    wait_node('replacement text entered', lambda n:
              n.get('class') == 'android.widget.EditText' and n.get('text') == edited)
    if 'mInputShown=true' in adb('shell', 'dumpsys', 'input_method'):
        adb('shell', 'input', 'keyevent', '4')
    tap(exact_button('Сохранить', 'Save'))
    await_peer(peer, token, group, delivery, lambda m: m['id'] == target_id and
               m.get('text') == edited and m.get('edited') is True)
    text_node(edited)
    draft_retained(draft)

    open_actions(edited)
    tap(exact_button('Удалить у участников', 'Delete for participants'))
    text_node('У них могут остаться сохранённые копии.', 'They may retain saved copies.')
    tap(exact_button('Отмена', 'Cancel'))
    draft_retained(draft)
    delivery.sync(peer, token, group)
    remaining = [m for m in peer.call('timeline', group=group)['messages'] if m['id'] == target_id]
    if len(remaining) != 1 or remaining[0].get('deleted') or remaining[0].get('text') != edited:
        raise AssertionError('Cancelled deletion changed the peer message')
    open_actions(edited)
    tap(exact_button('Удалить у участников', 'Delete for participants'))
    text_node('У них могут остаться сохранённые копии.', 'They may retain saved copies.')
    tap(exact_button('Удалить', 'Delete'))
    await_peer(peer, token, group, delivery, lambda m: m['id'] == target_id and
               m.get('deleted') is True and m.get('text') == '' and not m.get('reactions'))
    text_node('Сообщение удалено', 'Message deleted')
    draft_retained(draft)
    return {'androidUiTextDecryptedByPeer': True, 'androidUiReactionDecryptedByPeer': True,
            'androidUiEditDecryptedByPeer': True, 'androidUiDeletionDecryptedByPeer': True,
            'composerDraftRetainedAcrossActions': True, 'deletionCancellationRetainedMessage': True,
            'physicalDeviceQualification': False, 'offlineRestartQualification': False}
