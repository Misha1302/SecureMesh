#!/usr/bin/env python3
"""Verify durable registration and bounded transactional mail using local PostgreSQL and Mailpit."""
import base64
import concurrent.futures
import json
import os
import secrets
import socket
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

import local_services

import delivery as test


def main():
    test.BASE = 'https://127.0.0.1:5197'
    database = 'mailqueue_' + uuid.uuid4().hex
    password = dict(line.split('=', 1) for line in
                    (test.ROOT / '.env').read_text().splitlines())['SECUREMESH_DB_PASSWORD']
    pg = dict(os.environ, PGHOST='127.0.0.1', PGPORT=str(local_services.database_port()), PGUSER='securemesh', PGPASSWORD=password)

    def sql(statement):
        return subprocess.check_output(['psql', '-XAtq', '-v', 'ON_ERROR_STOP=1',
                                        '-d', database, '-c', statement], env=pg, text=True).strip()

    def wait_for(statement, expected):
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            if sql(statement) == expected:
                return
            time.sleep(.1)
        raise AssertionError(f'Expected database result {expected} for {statement}')

    subprocess.run(['createdb', database], env=pg, check=True)
    try:
        # Reserve a loopback port with no listener so SMTP gets a connection failure.
        with socket.socket() as offline:
            offline.bind(('127.0.0.1', 0))
            os.environ['VerificationEmail__MailpitPort'] = str(offline.getsockname()[1])
            os.environ['VerificationEmail__Provider'] = 'Mailpit'
            os.environ['VerificationEmail__MaxAttemptsPerUtcHour'] = '60'
            with test.Server(database) as api:
                username = 'mail_' + uuid.uuid4().hex[:16]
                email = username + '@securemesh.test'
                registration = dict(username=username, email=email, password=secrets.token_urlsafe(24))
                assert test.request('/v1/auth/register', registration, expected=202) is None
                assert test.request('/v1/auth/register', registration, expected=202) is None
                assert sql('SELECT count(*) FROM users') == '1'
                assert sql('SELECT count(*) FROM email_tokens') == '1'
                wait_for('SELECT attempts FROM verification_email_queue', '1')
                assert sql('SELECT attempts FROM verification_email_budget') == '1'
                assert sql("SELECT payload LIKE '%securemesh.test%' FROM verification_email_queue") == 'f'

                # The same pending delivery must survive stopping the process.
                api.stop()
                sql('UPDATE verification_email_queue SET next_attempt_at=now()')
                api.env['VerificationEmail__MailpitPort'] = local_services.smtp_port()
                api.start()
                token = test.verification_token(email)
                wait_for('SELECT count(*) FROM verification_email_queue', '0')
                test.request('/v1/auth/verify-email', dict(token=token), expected=204)
                test.request('/v1/auth/verify-email', dict(token=token), expected=400)

                api.stop()
                api.env['VerificationEmail__MailpitPort'] = os.environ['VerificationEmail__MailpitPort']
                api.start()
                second = 'mail_' + uuid.uuid4().hex[:16]
                second_email = second + '@securemesh.test'
                credential = base64.b64encode(secrets.token_bytes(32)).decode()
                test.request('/v2/auth/register',
                             dict(username=second, email=second_email,
                                  credential=credential, displayName='Queue test'),
                             expected=202)
                for attempt in range(1, 6):
                    wait_for('SELECT attempts FROM verification_email_queue', str(attempt))
                    if attempt == 1:
                        expiry = sql("SELECT expires_at FROM email_tokens")
                    assert sql("SELECT expires_at FROM email_tokens") == expiry
                    assert sql("SELECT wait_until IS NULL FROM verification_email_queue") == 't'
                    # Advance the retry schedule without waiting through operational backoff.
                    sql('UPDATE verification_email_queue SET next_attempt_at=now()')
                wait_for('SELECT count(*) FROM verification_email_queue', '0')
                resend_path = '/v2/auth/resend-verification'
                resend = dict(username=second, credential=credential)
                original_hash = sql("SELECT encode(hash,'hex') FROM email_tokens")
                assert test.request(resend_path, resend, expected=202) is None
                assert sql('SELECT count(*) FROM verification_email_queue') == '0'
                assert sql("SELECT encode(hash,'hex') FROM email_tokens") == original_hash
                sql("UPDATE email_tokens SET expires_at=now()-interval '1 second'")
                wrong = base64.b64encode(secrets.token_bytes(32)).decode()
                assert test.request(resend_path, {**resend, 'credential': wrong}, expected=202) is None
                assert test.request(resend_path, {**resend, 'username': username + '_x'}, expected=202) is None
                assert sql('SELECT count(*) FROM verification_email_queue') == '0'
                sql("UPDATE users SET verification_resends=5,verification_resend_window=now() WHERE NOT verified")
                assert test.request(resend_path, resend, expected=202) is None
                assert sql('SELECT count(*) FROM verification_email_queue') == '0'
                sql("UPDATE users SET verification_resend_window=now()-interval '25 hours' WHERE NOT verified")
                api.stop()
                api.env['VerificationEmail__MailpitPort'] = local_services.smtp_port()
                api.start()
                with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
                    futures = [pool.submit(test.request, resend_path, resend, expected=202) for _ in range(2)]
                    assert [future.result() for future in futures] == [None, None]
                replacement = test.verification_token(second_email)
                assert sql('SELECT verification_resends FROM users WHERE NOT verified') == '1'
                assert sql('SELECT count(*) FROM email_tokens') == '1'
                assert sql("SELECT encode(hash,'hex') FROM email_tokens") != original_hash
                test.request('/v1/auth/verify-email', dict(token=replacement), expected=204)
                assert test.request(resend_path, resend, expected=202) is None
                assert sql('SELECT count(*) FROM email_tokens') == '0'
        verify_backlog(database, sql, wait_for, pg)
        verify_hourly_budget(database, sql, wait_for)
    finally:
        subprocess.run(['dropdb', database], env=pg, check=True)

    print('Passed local verification email outage, restart, retry, token, resend and shared hourly budget checks.')


def verify_saturation(database, pg, name, email):
    # Hold the recovery recipient while real HTTPS requests fill all 3 permits
    # and 24 wait slots. The remaining requests must receive a retry hint.
    def send():
        request = urllib.request.Request(test.BASE + '/v1/auth/recovery/request',
                                         data=json.dumps(dict(email=email)).encode(),
                                         headers={'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(request, context=test.TLS, timeout=15) as result:
                return result.status
        except urllib.error.HTTPError as error:
            with error:
                assert error.code == 429 and int(error.headers['Retry-After']) >= 1
                return error.code

    with concurrent.futures.ThreadPoolExecutor(max_workers=30) as pool:
        with subprocess.Popen(['psql', '-XAtq', '-v', 'ON_ERROR_STOP=1', '-d', database],
                              env=pg, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as lock:
            lock.stdin.write(f"BEGIN; SELECT 1 FROM users WHERE username='{name}' FOR UPDATE;\n")
            lock.stdin.flush()
            assert lock.stdout.readline().strip() == '1'
            try:
                pending = [pool.submit(send) for _ in range(30)]
                limit = time.monotonic() + 8
                while sum(task.done() for task in pending) < 3 and time.monotonic() < limit:
                    time.sleep(.02)
                assert [task.result() for task in pending if task.done()] == [429] * 3
            finally:
                lock.stdin.write("ROLLBACK;\n")
                lock.stdin.close()
                assert lock.wait(timeout=5) == 0
        statuses = [task.result() for task in pending]
        assert statuses.count(202) == 27 and statuses.count(429) == 3
    print('Passed 30 concurrent requests: 27 accepted, 3 bounded overflows with Retry-After.')


def verify_backlog(database, sql, wait_for, pg):
    # Hold the shared SMTP budget closed. All credentials here are synthetic.
    sql("UPDATE verification_email_budget SET hour_started_at=date_trunc('hour',now(),'UTC'), attempts=60")
    os.environ['VerificationEmail__MaxAttemptsPerUtcHour'] = '60'
    os.environ['VerificationEmail__MailpitPort'] = local_services.smtp_port()
    name = 'mail_' + uuid.uuid4().hex[:16]
    email = name + '@securemesh.test'
    register = '/v1/auth/register'
    resend = '/v1/auth/resend-verification'
    recovery = '/v1/auth/recovery/request'
    original = dict(username=name, email=email, password=secrets.token_urlsafe(24))

    def submit(pair):
        path, data = pair
        return test.request(path, data, expected=202)

    def burst(items):
        with concurrent.futures.ThreadPoolExecutor(max_workers=9) as pool:
            assert list(pool.map(submit, items)) == [None] * len(items)

    def queued():
        return sql("""SELECT encode(q.token_hash,'hex'),q.next_attempt_at,q.attempts
                      FROM verification_email_queue q ORDER BY q.next_attempt_at""")

    with test.Server(database) as api:
        submit((register, original))
        # Simulate the prior signup after a lost or expired email.
        sql("DELETE FROM email_tokens WHERE user_id=(SELECT id FROM users WHERE username='%s')" % name)
        for change in (dict(username=name + '_x'), dict(email='other_' + email),
                       dict(password=secrets.token_urlsafe(24))):
            submit((register, original | change))
        assert not queued()
        submit((register, original | dict(email=email.upper())))
        assert queued(), 'Matching repeat signup did not replace a lost job'
        first = queued()
        assert sql("SELECT verification_resends FROM users WHERE NOT verified") == '1'
        # Simulate more than 30 minutes waiting for a provider slot.
        sql("UPDATE email_tokens SET expires_at=now()-interval '10 minutes'")
        sql("UPDATE verification_email_queue SET expires_at=now()-interval '10 minutes'")
        other = [dict(username='mail_' + uuid.uuid4().hex[:16], password=secrets.token_urlsafe(24))
                 for _ in range(6)]
        jobs = [(register, row | dict(email=row['username'] + '@securemesh.test')) for row in other]
        repeated = [(register, original), (resend, dict(username=name, password=original['password']))]
        burst(jobs + repeated * 3)
        assert queued().splitlines()[0] == first
        assert sql('SELECT count(*) FROM verification_email_queue') == '7'
        assert sql(f"SELECT verification_resends FROM users WHERE username='{name}'") == '1'
        assert sql("SELECT count(*) FROM verification_email_queue WHERE attempts<>0") == '0'
        api.stop()
        api.env['VerificationEmail__MaxAttemptsPerUtcHour'] = '1'
        api.start()
        sql("UPDATE verification_email_budget SET hour_started_at=date_trunc('hour',now(),'UTC')-interval '1 hour'")
        token = test.verification_token(email)
        wait_for('SELECT count(*) FROM verification_email_queue', '6')
        assert sql(f"""SELECT expires_at>now()+interval '29 minutes' FROM email_tokens
                       WHERE user_id=(SELECT id FROM users WHERE username='{name}')""") == 't'
        test.request('/v1/auth/verify-email', dict(token=token), expected=204)
        submit((register, original))
        assert sql(f"SELECT count(*) FROM email_tokens WHERE user_id=(SELECT id FROM users WHERE username='{name}')") == '0'
        verify_saturation(database, pg, name, email)
        sql("UPDATE email_tokens SET expires_at=now()-interval '10 minutes' WHERE purpose='account_recovery'")
        burst([(recovery, dict(email=email))] * 8)
        assert sql("SELECT count(*) FROM email_tokens WHERE purpose='account_recovery'") == '1'
        assert sql(f"SELECT recovery_requests FROM users WHERE username='{name}'") == '1'
        assert sql('SELECT count(*) FROM verification_email_queue') == '7'
        # Keep the budget closed until both workers are ready.
        api.stop()
        sql("UPDATE verification_email_budget SET attempts=60")
        api.env['VerificationEmail__MaxAttemptsPerUtcHour'] = '60'
        api.start()
        origin = test.BASE
        try:
            test.BASE = 'https://127.0.0.1:5196'
            with test.Server(database):
                assert sql('SELECT count(*) FROM verification_email_queue WHERE attempts=0') == '7'
                sql("UPDATE verification_email_budget SET hour_started_at=date_trunc('hour',now(),'UTC')-interval '1 hour'")
                wait_for('SELECT count(*) FROM verification_email_queue', '0')
                for row in other:
                    test.verification_token(row['username'] + '@securemesh.test')
                assert sql('SELECT attempts FROM verification_email_budget') == '7'
                query = urllib.parse.urlencode({'query': 'to:' + email})
                with urllib.request.urlopen(f'{local_services.mail_api()}/search?{query}', timeout=3) as response:
                    subjects = sorted(m['Subject'] for m in json.load(response)['messages'])
                assert subjects == ['SecureMesh account recovery', 'SecureMesh verification']
                assert sql("""SELECT count(*) FROM email_tokens WHERE purpose='account_recovery'
                              AND expires_at>now()+interval '29 minutes'""") == '1'
        finally:
            test.BASE = origin
    print('Passed matching signup retry, duplicate suppression, FIFO admission, restart and delayed activation.')


def verify_hourly_budget(database, sql, wait_for):
    def mail_count(email):
        query = urllib.parse.urlencode({'query': 'to:' + email})
        with urllib.request.urlopen(f'{local_services.mail_api()}/search?{query}', timeout=3) as result:
            return len(json.load(result)['messages'])

    def register():
        username = 'mail_' + uuid.uuid4().hex[:16]
        email = username + '@securemesh.test'
        password = secrets.token_urlsafe(24)
        test.request('/v1/auth/register', dict(username=username, email=email, password=password), expected=202)
        return username, email, password

    def simulate_new_utc_hour():
        # The next lease sees a budget from a previous UTC hour.
        sql("UPDATE verification_email_budget SET hour_started_at=date_trunc('hour',now(),'UTC')-interval '1 hour'")

    os.environ['VerificationEmail__MailpitPort'] = local_services.smtp_port()
    os.environ['VerificationEmail__MaxAttemptsPerUtcHour'] = '1'
    simulate_new_utc_hour()
    with test.Server(database) as first:
        username, resend_recipient, password = register()
        test.verification_token(resend_recipient)
        wait_for('SELECT count(*) FROM verification_email_queue', '0')
        assert sql('SELECT attempts FROM verification_email_budget') == '1'

        first_origin = test.BASE
        test.BASE = 'https://127.0.0.1:5196'
        try:
            with test.Server(database):
                # Make the existing token eligible for resend without waiting five minutes.
                sql("UPDATE email_tokens SET expires_at=now()-interval '1 second'")
                test.request('/v1/auth/resend-verification', dict(username=username, password=password), expected=202)
                _, initial_recipient, _ = register()
                expired_user, expired_recipient, _ = register()
                untouched = sql("""
                    SELECT bool_and(q.attempts=0 AND q.expires_at=t.expires_at AND q.expires_at>now())
                    FROM verification_email_queue q JOIN email_tokens t ON t.hash=q.token_hash
                    """)
                assert untouched == 't'
                assert sql('SELECT count(*) FROM verification_email_queue') == '3'
                first.stop()
                test.BASE = first_origin
                first.start()
                test.BASE = 'https://127.0.0.1:5196'

                duration = 1.5
                time.sleep(duration)
                assert mail_count(resend_recipient) == 1
                assert mail_count(initial_recipient) == 0
                assert mail_count(expired_recipient) == 0
                assert sql('SELECT attempts FROM verification_email_budget') == '1'
                assert sql('SELECT count(*) FROM verification_email_queue WHERE attempts=0') == '3'

                # Even an unattempted job has a bounded waiting window.
                sql(f"""
                    WITH expired AS (
                        UPDATE email_tokens SET expires_at=now()-interval '1 second'
                        WHERE user_id=(SELECT id FROM users WHERE username='{expired_user}') RETURNING hash
                    )
                    UPDATE verification_email_queue q SET expires_at=now()-interval '1 second',wait_until=now()-interval '1 second'
                    FROM expired WHERE q.token_hash=expired.hash
                    """)
                wait_for('SELECT count(*) FROM verification_email_queue', '2')
                simulate_new_utc_hour()
                wait_for('SELECT count(*) FROM verification_email_queue', '1')
                assert mail_count(resend_recipient) + mail_count(initial_recipient) == 2
                assert mail_count(expired_recipient) == 0
                assert sql('SELECT attempts FROM verification_email_budget') == '1'
                simulate_new_utc_hour()
                wait_for('SELECT count(*) FROM verification_email_queue', '0')
                assert mail_count(resend_recipient) == 2
                assert mail_count(initial_recipient) == 1
                assert mail_count(expired_recipient) == 0
        finally:
            test.BASE = first_origin


if __name__ == '__main__':
    main()
