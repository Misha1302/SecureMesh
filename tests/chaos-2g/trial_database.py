"""One disposable Compose project for a real PostgreSQL process crash."""
from contextlib import contextmanager
import errno
import json
import os
import re
from pathlib import Path
import socket
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[2]


class TrialPostgres:
    def __init__(self, project, container, port):
        self.project = project
        self.container = container
        self.port = port

    def pg(self, *args, **kwargs):
        return subprocess.run(['docker', 'exec', '-i', self.container, *args], check=True, **kwargs)

    def verify_identity(self):
        if not (re.fullmatch(r'smesh_v329_[0-9a-f]{32}', self.project)
                and re.fullmatch(r'[0-9a-f]{64}', self.container)):
            raise ValueError('Expected generated project name and full container ID')
        actual, project, service = subprocess.check_output(
            ['docker', 'inspect', '--format', '{{.Id}} {{index .Config.Labels "com.docker.compose.project"}} '
             '{{index .Config.Labels "com.docker.compose.service"}}', self.container],
            text=True).strip().split()
        if (actual, project, service) != (self.container, self.project, 'db'):
            raise RuntimeError('Test PostgreSQL container identity differs')

    @contextmanager
    def crash(self):
        self.verify_identity()
        subprocess.run(['docker', 'kill', '--signal=KILL', self.container], check=True, capture_output=True)
        try:
            state = subprocess.check_output(['docker', 'inspect', '--format',
                                            '{{.State.Status}} {{.State.ExitCode}}', self.container], text=True).strip()
            with socket.socket() as probe:
                probe.settimeout(2)
                refused = probe.connect_ex(('127.0.0.1', self.port)) == errno.ECONNREFUSED
            if state != 'exited 137' or not refused:
                raise RuntimeError('Expected stopped PostgreSQL and refused loopback TCP')
            evidence = dict(compose_project=self.project, container_id=self.container, sigkill_exit=137,
                            tcp_connection_refused=True)
            yield evidence
        finally:
            self.verify_identity()
            subprocess.run(['docker', 'start', self.container], check=True, capture_output=True)
            deadline = time.monotonic() + 45
            while time.monotonic() < deadline:
                try:
                    self.pg('psql', '-XAt', '-U', 'securemesh', '-d', 'postgres', '-c', 'SELECT 1',
                            capture_output=True, timeout=3)
                except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
                    time.sleep(.2)
                    continue
                break
            else:
                raise TimeoutError('Restarted PostgreSQL did not accept queries')
        evidence['same_container_restarted'] = True


@contextmanager
def trial_database(dedicated):
    from local_services import database, postgres
    if not dedicated:
        with database() as name:
            yield name, postgres, None
        return
    project = 'smesh_v329_' + uuid.uuid4().hex
    source = json.loads(subprocess.check_output(
        ['docker', 'compose', '-f', 'docker-compose.yml', 'config', '--format', 'json'], cwd=ROOT))
    db = source['services']['db']
    service = {key: db[key] for key in ('image', 'environment', 'healthcheck', 'security_opt')}
    # Pin a host port across restart. Docker may choose a new ephemeral binding on start.
    with socket.create_server(('127.0.0.1', 0)) as bound:
        port = bound.getsockname()[1]
    service.update(ports=[f'127.0.0.1:{port}:5432'], volumes=['db:/var/lib/postgresql/data'])
    with tempfile.TemporaryDirectory(dir=ROOT/'.local', prefix='securemesh-pg-crash-') as tmp:
        spec = Path(tmp) / 'compose.json'
        spec.touch(mode=0o600)
        spec.write_text(json.dumps({'services': {'db': service}, 'volumes': {'db': {}}}))
        compose = ['docker', 'compose', '-p', project, '-f', str(spec)]
        previous = os.environ.get('SECUREMESH_TEST_DB_PORT')
        try:
            subprocess.run([*compose, 'up', '--wait', '-d', 'db'], check=True, cwd=ROOT)
            container = subprocess.check_output([*compose, 'ps', '-q', 'db'], text=True).strip()
            owned = TrialPostgres(project, container, port)
            owned.verify_identity()
            os.environ['SECUREMESH_TEST_DB_PORT'] = str(port)
            with database(owned.pg) as name:
                yield name, owned.pg, owned
        finally:
            if previous is None:
                os.environ.pop('SECUREMESH_TEST_DB_PORT', None)
            else:
                os.environ['SECUREMESH_TEST_DB_PORT'] = previous
            subprocess.run([*compose, 'down', '--volumes'], check=True, cwd=ROOT)
