"""Loopback endpoints for the Compose development services."""
import os
import subprocess
import uuid
from contextlib import contextmanager
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def database_port():
    return int(os.environ.get('SECUREMESH_TEST_DB_PORT') or os.environ.get('SECUREMESH_DB_PORT', 55438))


def mail_api():
    port = int(os.environ.get('SECUREMESH_TEST_MAIL_HTTP_PORT') or os.environ.get('SECUREMESH_MAIL_UI_PORT', 58028))
    return f'http://127.0.0.1:{port}/api/v1'


def smtp_port():
    return str(int(os.environ.get('SECUREMESH_SMTP_PORT', 51028)))


def postgres(tool, *args, **kwargs):
    # CI uses Compose. A dedicated native PostgreSQL fixture may supply its bin
    # directory and PGHOST/PGPORT using the ordinary libpq environment.
    pg_bin = os.environ.get('SECUREMESH_TEST_PG_BIN')
    cmd = [str(Path(pg_bin) / tool)] if pg_bin else ['docker', 'compose', 'exec', '-T', 'db', tool]
    return subprocess.run([*cmd, *args], cwd=ROOT, check=True, **kwargs)


@contextmanager
def database(pg=postgres):
    name = 'securemesh_test_' + uuid.uuid4().hex
    pg('createdb', '-U', 'securemesh', name)
    try:
        yield name
    finally:
        # The API subprocess is terminated just before this runs, but PostgreSQL can
        # still hold its backend for a moment, which used to abort the whole test
        # after it had already passed. This database is disposable and uniquely
        # named, so --force terminates only our own leftover sessions.
        pg('dropdb', '--force', '-U', 'securemesh', name)
