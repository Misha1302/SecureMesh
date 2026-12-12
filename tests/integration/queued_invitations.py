"""NET-T13 queued recipient binding with Kestrel, PostgreSQL and verified accounts."""
from pathlib import Path
from tempfile import TemporaryDirectory
from uuid import uuid4

import delivery as d
import local_services


def main():
    d.BASE = 'https://127.0.0.1:15194'
    with local_services.database() as db, TemporaryDirectory(dir=d.ROOT / '.local') as work:
        root = Path(work)
        with d.Server(db) as server:
            sender, original, replacement = [d.account(root) for _ in range(3)]
            sender_token, original_token, replacement_token = [
                account['session']['accessToken'] for account in (sender, original, replacement)
            ]
            original_id = d.request('/v1/users/me', token=original_token)['userId']
            replacement_id = d.request('/v1/users/me', token=replacement_token)['userId']
            old_handle = original['username']
            resolve = '/v1/chat-requests/resolve'
            requests = '/v1/chat-requests'
            d.request(resolve, {'username': old_handle}, expected=401)
            pending_device = d.Device(root)
            pending_token = d.login(sender['username'], sender['password'], pending_device)['accessToken']
            d.request(resolve, {'username': old_handle}, pending_token, expected=403)
            target = d.request(resolve, {'username': old_handle.upper()}, sender_token)
            assert target == {'recipientAccountId': original_id}

            pending = {'id': str(uuid4()), **target}
            already_submitted = {'id': str(uuid4()), **target}
            assert d.request(requests, already_submitted, sender_token, expected=201) == {
                'id': already_submitted['id']
            }

            # There is no user-facing rename route. Model its atomic database
            # transition while preserving the original verified account and device.
            local_services.postgres('psql', '-Xq', '-v', 'ON_ERROR_STOP=1', '-U',
                                    'securemesh', '-d', db, '-c', f"""
                BEGIN;
                UPDATE users SET username='previous_{uuid4().hex[:12]}' WHERE id='{original_id}';
                UPDATE users SET username='{old_handle}' WHERE id='{replacement_id}';
                COMMIT;
                """)
            server.restart()
            assert d.request(resolve, {'username': old_handle}, sender_token) == {
                'recipientAccountId': replacement_id
            }
            assert d.request(requests, pending, sender_token, expected=201) == {'id': pending['id']}
            assert d.request(requests, already_submitted, sender_token) == {'id': already_submitted['id']}
            assert d.request(requests, {**pending, 'recipientAccountId': replacement_id},
                             sender_token, expected=409)['code'] == 'REQUEST_ID_CONFLICT'
            assert d.request(requests, {**pending, 'username': old_handle},
                             sender_token, expected=400)['code'] == 'INVALID_CHAT_REQUEST'

            assert {row['id'] for row in d.request(requests, token=original_token)} == {
                pending['id'], already_submitted['id']
            }
            assert d.request(requests, token=replacement_token) == []
            d.request(f"{requests}/{pending['id']}/accept", {}, replacement_token, expected=404)
            d.request(f"{requests}/{pending['id']}/accept", {}, original_token, expected=204)
            detail = d.request(f"{requests}/{pending['id']}", token=sender_token)
            assert detail['recipientDevice'] == original['device'].identity

            fresh = {'id': str(uuid4()), 'recipientAccountId': replacement_id}
            d.request(requests, fresh, sender_token, expected=201)
            assert [row['id'] for row in d.request(requests, token=replacement_token)] == [fresh['id']]

            block = '/v1/contact-blocks/' + sender['username']
            d.request(block, token=replacement_token, method='PUT', expected=204)
            assert d.request(resolve, {'username': old_handle}, sender_token,
                             expected=404)['code'] == 'USER_NOT_FOUND'
            assert d.request(requests, {**fresh, 'id': str(uuid4())}, sender_token,
                             expected=404)['code'] == 'USER_NOT_FOUND'
            assert d.request(requests, fresh, sender_token) == {'id': fresh['id']}
    print('PASS NET-T13 queued subset: reassignment, restart, original account/device and explicit new recipient.')


if __name__ == '__main__':
    main()
