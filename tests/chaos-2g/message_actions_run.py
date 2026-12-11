#!/usr/bin/env python3
"""Real native action queue: total loss, process restart, GPRS, withheld durable ACK.

Uses the same disposable API/database and canonical netem profiles as native_run.
No acceptance thresholds are weakened; this is a targeted functional scenario.
"""
from contextlib import contextmanager
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid

from native_run import (ROOT, PROFILES, ack_relay, await_marker, bind_trial_api,
                        configure, docker, link_counts, qdisc_stats, server_deliveries)


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--seed', type=int, default=19)
    parser.add_argument('--output-dir', type=Path, default=ROOT / 'reports/evidence')
    args = parser.parse_args()
    output_dir = args.output_dir.resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    output = output_dir / f'native-message-actions-gprs-{args.seed}.json'
    if output.exists():
        raise FileExistsError('Choose a fresh output directory to preserve previous evidence')
    # Same lock and proxies as the canonical suite. Never run concurrently.
    lock = (ROOT / '.local/netem-suite.lock').open('w')
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise RuntimeError('SECUREMESH_NETEM_SUITE_ALREADY_RUNNING') from None
    sys.path.insert(0, str(ROOT / 'tests/integration'))
    import delivery as d
    from directory import establish
    from trial_database import trial_database
    d.BASE = 'https://127.0.0.1:5090'
    bind_trial_api(docker)
    names = ('netem-a', 'netem-b')
    environment = {**os.environ, 'PUB_CACHE': str(ROOT / '.local/pub-cache'),
                   'SECUREMESH_CERT_FILE': str(ROOT / '.local/tls.pem')}
    evidence = {'outcome': 'FAIL', 'seed': args.seed, 'profile': 'gprs',
                'production_approved': False, 'source_head': subprocess.check_output(
                    ['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()}
    source_paths = ['apps/client_flutter/tool/message_actions_trial.dart',
                    'apps/client_flutter/lib/delivery_client.dart',
                    'apps/client_flutter/lib/transport.dart',
                    'apps/client_flutter/lib/session.dart',
                    'apps/client_flutter/lib/native_write_handoff.dart',
                    'tests/chaos-2g/message_actions_run.py', 'tests/chaos-2g/ack_relay.py']
    evidence['source_sha256'] = {name: digest(ROOT / name) for name in source_paths}
    evidence['crypto_sha256'] = digest(ROOT / 'src/crypto_core/target/debug/libsecuremesh_crypto.so')
    child = None
    try:
        docker('up', '-d', *names)
        for i, name in enumerate(names):
            configure(name, 10000, 0, 0, args.seed + i)
        with trial_database(False) as (database, postgres, _), d.Server(database, legacy_bootstrap=False), tempfile.TemporaryDirectory(prefix='securemesh-actions-', dir=ROOT / '.local') as tmp:
            directory = Path(tmp)
            accounts = [d.account(directory) for _ in range(2)]
            a, b = accounts
            a['device'].pin(b['device'])
            b['device'].pin(a['device'])
            group = establish(a, b)
            ids = {key: str(uuid.uuid4()) for key in ('source', 'edit', 'delete', 'reaction', 'later0', 'later1')}
            for who in accounts:
                who['device'].call('profile_put', profile=who['session'])
            fixture = directory / 'fixture.json'
            fixture.write_text(json.dumps({
                'group': group, 'ids': ids, 'output': str(output),
                'library': str(ROOT / 'src/crypto_core/target/debug/libsecuremesh_crypto.so'),
                'cert': str(ROOT / '.local/tls.pem'),
                'outage': {'ack_target': ids['edit']},
                'devices': [{'id': who['device'].identity, 'path': str(who['device'].path),
                             'passphrase': who['device'].password, 'session': who['session'],
                             'endpoint': f'https://127.0.0.1:{15990+i}'}
                            for i, who in enumerate(accounts)],
            }))
            fixture.chmod(0o600)
            worker = [str(ROOT / '.local/flutter/bin/dart'), 'run',
                      'tool/message_actions_trial.dart', str(fixture)]
            @contextmanager
            def start(phase, errors):
                process = subprocess.Popen([*worker, phase], cwd=ROOT / 'apps/client_flutter',
                                           env=environment, stdout=subprocess.DEVNULL, stderr=errors)
                try:
                    yield process
                finally:
                    if process.poll() is None:
                        process.terminate()
                        try:
                            process.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait(timeout=10)
            with (output_dir / 'message-actions-queue.stderr').open('w') as errors, start('queue', errors) as child:
                evidence['queue_pid'] = child.pid
                await_marker(directory / 'baseline-ready', child, 120)
                baseline = server_deliveries(postgres, database, group)
                if baseline != [[a['device'].identity, ids['source']]]:
                    raise RuntimeError('Native baseline was not exactly one durable source')
                evidence['blackout_qdisc'] = {name: configure(name, 20, 0, 100, args.seed+i)
                                             for i, name in enumerate(names)}
                (directory / 'offline-active').touch()
                await_marker(directory / 'offline-queued', child, 120)
                if child.wait(timeout=30) != 0:
                    raise RuntimeError('Native offline queue phase failed')
                if server_deliveries(postgres, database, group) != baseline:
                    raise RuntimeError('Server accepted a message during total network loss')
                evidence['offline'] = json.loads((directory / 'offline-queued').read_text())
                evidence['offline_server_rows'] = 1
                evidence['offline_qdisc_stats'] = {name: qdisc_stats(name) for name in names}
            rate, rtt, loss, jitter = PROFILES['gprs']
            evidence['gprs_setup'] = {name: configure(name, rate, rtt, loss, args.seed+i*100, jitter)
                                      for i, name in enumerate(names)}
            before = {name: link_counts(name) for name in names}
            # Relay is active only after restart, targets an actual encrypted edit,
            # and preserves the withheld API durable ACK sequence as raw evidence.
            with ack_relay(fixture, 0), (output_dir / 'message-actions-drain.stderr').open('w') as errors, start('drain', errors) as child:
                evidence['drain_pid'] = child.pid
                if child.wait(timeout=650) != 0:
                    raise RuntimeError('Native restarted drain failed')
                marker = directory / 'ack-withheld-0'
                if not marker.exists():
                    raise RuntimeError('No real edit ACK was withheld; retry scenario not exercised')
                raw_ack = marker.read_text()
                (output_dir / 'message-actions-edit-ack-withheld.txt').write_text(raw_ack)
                evidence['withheld_edit_ack_seq'] = int(raw_ack)
            rows = server_deliveries(postgres, database, group)
            expected = {(a['device'].identity, ids[key]) for key in ('source', 'edit', 'delete', 'later0')}
            expected |= {(b['device'].identity, ids[key]) for key in ('reaction', 'later1')}
            if len(rows) != 6 or {tuple(row) for row in rows} != expected:
                raise RuntimeError('PostgreSQL logical envelope set/uniqueness differs')
            evidence['server_unique_envelopes'] = len(rows)
            reopened = []
            for who in accounts:
                device = who['device']
                cursor = device.call('cursor', group=group)
                timeline = device.call('timeline', group=group)['messages']
                if cursor['seq'] != 6 or not cursor.get('cursorVerified') or len(timeline) != 3 or device.call('outbox')['messages']:
                    raise RuntimeError('Final fresh native process state differs')
                original, = [e for e in timeline if e['id'] == ids['source']]
                if original.get('deleted') is not True or original.get('text') != '' or original.get('reactions'):
                    raise RuntimeError('Final reopened deletion/reaction projection differs')
                reopened.append({'cursor': cursor['seq'], 'timeline_rows': len(timeline), 'outbox_empty': True})
            evidence['reopened_native_stores'] = reopened
            evidence['proxy_bytes'] = {name: {key: link_counts(name)[key]-before[name][key]
                                             for key in ('rx', 'tx')} for name in names}
            evidence['gprs_qdisc_stats'] = {name: qdisc_stats(name) for name in names}
            result = json.loads(output.read_text())
            evidence.update(result)
            evidence['outcome'] = 'PASS'
    except BaseException as error:
        evidence['failure_type'] = type(error).__name__
        # Do not publish request bodies, tokens, fixture or plaintext in evidence.
        raise
    finally:
        if child is not None and child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=10)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait(timeout=10)
        output.write_text(json.dumps(evidence, indent=2) + '\n')
        docker('stop', *names)


if __name__ == '__main__':
    main()
