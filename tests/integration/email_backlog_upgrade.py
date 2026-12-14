#!/usr/bin/env python3
"""Exercise the mail migration using the previous API build on a private database."""
import os
from pathlib import Path
import secrets
import sys
import time
import urllib.parse
import urllib.request
import json
import uuid

import delivery as d
import local_services
from delivery_recovery_serialization import scalar


def main(previous):
    d.BASE = 'https://127.0.0.1:5198'
    os.environ.update(VerificationEmail__Provider='Mailpit',
                      VerificationEmail__MailpitPort=local_services.smtp_port(),
                      VerificationEmail__MaxAttemptsPerUtcHour='60')
    name = 'mail_' + uuid.uuid4().hex[:16]
    email = name + '@securemesh.test'
    register = dict(username=name, email=email, password=secrets.token_urlsafe(24))

    with local_services.database() as db:
        def sql(statement):
            return scalar(db, statement)

        with d.Server(db, api_dll=previous):
            assert sql('SELECT count(*) FROM "__EFMigrationsHistory"') == '43'
            d.request('/v1/auth/register', register, expected=202)
            d.request('/v1/auth/verify-email', dict(token=d.verification_token(email)), expected=204)
            sql("UPDATE verification_email_budget SET attempts=60,hour_started_at=date_trunc('hour',now(),'UTC')")
            for _ in range(3):
                sql("UPDATE email_tokens SET expires_at=now()+interval '20 minutes'")
                d.request('/v1/auth/recovery/request', dict(email=email), expected=202)
            assert sql('SELECT count(*) FROM verification_email_queue') == '3'
            # Represent one older code with ambiguous SMTP outcome. It must not be
            # invalidated or reactivated by the migration. Two unsent jobs remain.
            sql("""UPDATE verification_email_queue SET attempts=1,next_attempt_at=now()+interval '10 minutes'
                   WHERE token_hash=(SELECT token_hash FROM verification_email_queue ORDER BY next_attempt_at LIMIT 1)""")
            oldest = sql("SELECT token_hash FROM verification_email_queue WHERE attempts=0 ORDER BY next_attempt_at LIMIT 1")
            prior = sql("SELECT token_hash,expires_at FROM verification_email_queue WHERE attempts=1")
        with d.Server(db):
            assert sql('SELECT count(*) FROM "__EFMigrationsHistory"') == '44'
            assert sql('SELECT count(*) FROM verification_email_queue') == '2'
            assert sql('SELECT count(*) FROM email_tokens') == '2'
            assert sql("SELECT token_hash FROM verification_email_queue WHERE wait_until IS NOT NULL") == oldest
            assert sql("SELECT token_hash,expires_at FROM verification_email_queue WHERE attempts=1 AND wait_until IS NULL") == prior
            # Isolate the untouched unsent job for the binary rollback check.
            sql("DELETE FROM email_tokens WHERE hash IN (SELECT token_hash FROM verification_email_queue WHERE attempts=1)")
        with d.Server(db, api_dll=previous):
            sql("UPDATE verification_email_budget SET hour_started_at=now()-interval '2 hours'")
            limit = time.monotonic() + 10
            while sql('SELECT count(*) FROM verification_email_queue') != '0':
                assert time.monotonic() < limit
                time.sleep(.1)
        with d.Server(db):
            assert sql('SELECT count(*) FROM verification_email_queue') == '0'
            assert sql('SELECT attempts FROM verification_email_budget') == '1'
            query = urllib.parse.urlencode({'query': 'to:' + email})
            with urllib.request.urlopen(f'{local_services.mail_api()}/search?{query}', timeout=3) as response:
                subjects = sorted(m['Subject'] for m in json.load(response)['messages'])
            assert subjects == ['SecureMesh account recovery', 'SecureMesh verification']
    print('PASS 43 -> 44 mail upgrade, merge unattempted duplicates only, previous worker and restart.')


if __name__ == '__main__':
    main(Path(sys.argv[1]).resolve(strict=True))
