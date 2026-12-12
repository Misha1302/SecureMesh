"""NET-T13 online account handle ownership on a disposable migrated PostgreSQL database."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Barrier
from uuid import uuid4

import delivery as d
import local_services


def main():
    d.BASE = 'https://127.0.0.1:15193'
    with local_services.database() as db, TemporaryDirectory(dir=d.ROOT / '.local') as work:
        def sql(statement):
            return local_services.postgres('psql', '-XAtq', '-v', 'ON_ERROR_STOP=1', '-U',
                                           'securemesh', '-d', db, '-c', statement,
                                           capture_output=True, text=True).stdout.strip()

        with d.Server(db) as server:
            handle = 'kate_' + uuid4().hex[:12]
            emails = [str(uuid4()) + '@securemesh.test' for _ in range(2)]
            passwords = [str(uuid4()) for _ in emails]
            for invalid in ['Kate', 'kаte', 'ka\u200bte', 'ka\u202ete', 'kate\n', 'k' * 33]:
                d.request('/v1/auth/register', dict(username=invalid, email=emails[0],
                                                    password=passwords[0]), expected=400)
            assert sql('SELECT count(*) FROM users') == '0'
            barrier = Barrier(2)

            def register(index):
                barrier.wait(timeout=10)
                d.request('/v1/auth/register', dict(username=[handle, handle.upper()][index],
                                                    email=emails[index], password=passwords[index]),
                          expected=202)

            with ThreadPoolExecutor(max_workers=2) as pool:
                list(pool.map(register, range(2)))
            owner_id, name, email = sql('SELECT id,username,email FROM users').split('|')
            assert name == handle and email in emails
            winner = emails.index(email)
            d.request('/v1/auth/verify-email', {'token': d.verification_token(email)}, expected=204)
            device = d.Device(Path(work))
            d.login(handle, passwords[1 - winner], device, expected=401)
            token = d.login(handle.upper(), passwords[winner], device)['accessToken']
            server.restart()
            me = d.request('/v1/users/me', token=token)
            assert me['userId'] == owner_id and me['deviceId'] == device.identity

        # Reconstruct the preceding schema by undoing exactly migration 39 on the isolated DB.
        migration = '202612040002_CanonicalUsername'
        sql(f"""ALTER TABLE users DROP CONSTRAINT users_username_v1;
                DELETE FROM "__EFMigrationsHistory" WHERE "MigrationId"='{migration}';
                UPDATE users SET username='LegacyName' WHERE id='{owner_id}'""")
        legacy_server = d.Server(db)
        try:
            with legacy_server:
                raise AssertionError('Migration silently accepted a noncanonical legacy owner')
        except RuntimeError as error:
            assert 'exited with code' in str(error), error
            diagnostic = Path(legacy_server.log.name).read_text()
            assert '23514' in diagnostic and 'users_username_v1' in diagnostic
        assert sql(f"SELECT username FROM users WHERE id='{owner_id}'") == 'LegacyName'
        assert sql(f"""SELECT count(*) FROM "__EFMigrationsHistory"
                       WHERE "MigrationId"='{migration}'""") == '0'

        # The fixture knows the original owner. Restore their original handle and retry.
        sql(f"UPDATE users SET username='{handle}' WHERE id='{owner_id}'")
        with d.Server(db):
            assert d.request('/v1/users/me', token=token) == me
    print('PASS NET-T13 online subset: ASCII ownership, race, stable ID, legacy migration and retry.')


if __name__ == '__main__':
    main()
