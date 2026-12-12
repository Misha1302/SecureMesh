#!/usr/bin/env python3
"""Render only observed production-native measurements; missing/failed trials fail the gate."""
import argparse
import hashlib
import json
import math
import re
import subprocess
from collections import Counter
from pathlib import Path

from native_trial_provenance import current_linux_provenance

root = Path(__file__).resolve().parents[1]
head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--android-at', metavar='COMMIT',
                    help='verify the six archived Android trials against their full source commit and print results')
android = parser.parse_args().android_at
if android:
    if not re.fullmatch(r'[0-9a-f]{40}', android):
        parser.error('--android-at requires a full commit SHA')
    head = subprocess.check_output(['git', 'rev-parse', '--verify', android+'^{commit}'], cwd=root, text=True).strip()
    if head != android:
        parser.error('Android evidence commit mismatch')


ANDROID_SOURCES = {
    'apps/client_flutter/lib/delivery_client.dart',
    'apps/client_flutter/lib/transport.dart',
    'apps/client_flutter/lib/session.dart',
    'apps/client_flutter/lib/tls_client.dart',
    'apps/client_flutter/tool/network_trial.dart',
    'apps/client_flutter/tool/android_netem_app.dart',
    'tests/chaos-2g/android_trial.py',
    'tests/chaos-2g/native_run.py',
}


def measured_source(name):
    if android:
        return subprocess.check_output(['git', 'show', head+':'+name], cwd=root)
    return (root / name).read_bytes()


apk_set = None
rows = []
failures = []
binary_set = None
for profile, rate, rtt, loss in [('gprs', 20, 1500, 3), ('severe', 10, 3000, 10)]:
    seen_ids = set()
    for seed in (7, 19, 41):
        prefix = 'android-' if android else ''
        path = root / f'reports/evidence/{prefix}native-netem-{profile}-{seed}-200.json'
        if not path.exists():
            failures.append(f'{profile}/{seed}: NOT_RUN')
            rows.append(f'| {profile} | {seed} | NOT_RUN | — | — | — | — |')
            continue
        data = json.loads(path.read_text())
        if data.get('outcome') == 'incomplete':
            progress = data.get('last_progress') or {}
            description = f"{progress.get('received', '?')} of {progress.get('offered', '?')} at last sample"
            failures.append(f'{profile}/{seed}: {description}')
            rows.append(f'| {profile} | {seed} | FAIL ({description}) | — | — | — | [{path.name}](evidence/{path.name}) |')
            continue
        records = data['records']
        counts = Counter(r['sender'] for r in records)
        reasons = []
        if data.get('child_exit_code') != 0 or data.get('timed_out'):
            reasons.append('successful native process exit not confirmed')
        if not all(key in data for key in ('rate_kbps_each_direction','rtt_ms','packet_loss_percent','source_sha256','binary_sha256','netem-a_tc_stats','netem-b_tc_stats')):
            failures.append(f'{profile}/{seed}: incomplete parent provenance')
            rows.append(f'| {profile} | {seed} | FAIL (incomplete) | — | — | — | [{path.name}](evidence/{path.name}) |')
            continue
        if (data['profile'], data['seed'], data['messages_each_direction'], data['rate_kbps_each_direction'], data['rtt_ms'], data['packet_loss_percent']) != (profile, seed, 200, rate, rtt, loss):
            reasons.append('profile/count mismatch')
        trial_ids = {r['id'] for r in records}
        if seen_ids.intersection(trial_ids):
            reasons.append('message ID reused across seeds')
        seen_ids.update(trial_ids)
        if len(records) != 400 or len(trial_ids) != 400 or sorted(counts.values()) != [200, 200] or data['duplicates'] or data['missing_ids']:
            reasons.append('missing/duplicate/direction mismatch')
        if len(records) < 380:
            failures.append(f'{profile}/{seed}: only {len(records)} observations; p95 gate cannot be evaluated')
            rows.append(f'| {profile} | {seed} | FAIL (short run) | — | — | — | [{path.name}](evidence/{path.name}) |')
            continue
        # A measurement is produced from a checkout, then its receipts are committed:
        # that commit moves HEAD past the recorded one, so requiring equality would
        # fail forever on any committed evidence. The identity that actually matters
        # is enforced below byte-for-byte (source_sha256 and binary_sha256 must equal
        # the current files). What must not happen is evidence from an unrelated
        # line of history, so require the recorded commit to be an ancestor.
        recorded_head = data.get('source_head_at_start')
        if recorded_head != head:
            if not re.fullmatch(r'[0-9a-f]{40}', str(recorded_head)):
                reasons.append('measurement has no recorded checkout commit')
            elif subprocess.run(['git', 'merge-base', '--is-ancestor', recorded_head, head],
                                cwd=root).returncode != 0:
                reasons.append('measurement belongs to a different checkout')
        delays = sorted(r['delivery_seconds'] for r in records)
        if any(not math.isfinite(delay) or delay < 0 for delay in delays):
            reasons.append('invalid delivery latency')
        for percentile in (50, 95, 99):
            measured = delays[math.ceil(len(delays) * percentile / 100) - 1]
            reported = data[f'delivery_p{percentile}']
            if not math.isclose(measured, reported, rel_tol=0, abs_tol=1e-8):
                reasons.append(f'inconsistent measured p{percentile}')
        if profile == 'gprs' and data['delivery_p95'] > 15:
            reasons.append('p95 exceeds unchanged 15-second gate')
        if not data['source_sha256'] or not data['binary_sha256'] or not all(data[n + '_tc_stats'] for n in ('netem-a', 'netem-b')):
            reasons.append('provenance/counters missing')
        if android:
            device = data.get('android', {})
            apk = device.get('installed_apk_sha256', '')
            if (data.get('outcome') != 'PASS' or data.get('server_unique_ids') != 400
                    or not str(data.get('platform', '')).startswith('android ')
                    or not re.fullmatch(r'[0-9a-f]{64}', apk)
                    or not all(device.get(field) for field in ('api', 'abi', 'fingerprint'))
                    or not re.fullmatch(r'[0-9a-f]{64}', data['binary_sha256'].get('apk/lib/x86_64/libsecuremesh_crypto.so', ''))):
                reasons.append('Android package, device or database verification missing')
            if set(data['source_sha256']) != ANDROID_SOURCES:
                reasons.append('Android source inventory differs from the measured entry point')
            if not re.fullmatch(r'[0-9a-f]{64}', data['binary_sha256'].get(
                    'src/SecureMesh.Api/bin/Debug/net10.0/SecureMesh.Api.dll', '')):
                reasons.append('API binary hash missing')
            if apk_set is None:
                apk_set = device
            elif apk_set != device:
                reasons.append('Android device or installed package differs between trials')
        if android:
            if any(hashlib.sha256(measured_source(name)).hexdigest() != digest
                   for name, digest in data['source_sha256'].items() if name in ANDROID_SOURCES):
                reasons.append('measured native sources differ from current sources')
        else:
            reasons.extend(current_linux_provenance(root, data['source_sha256'], data['binary_sha256']))
        if binary_set is None:
            binary_set = data['binary_sha256']
        elif binary_set != data['binary_sha256']:
            reasons.append('binary set differs between trials')
        status = 'FAIL' if reasons else 'PASS'
        if reasons:
            failures.append(f'{profile}/{seed}: ' + ', '.join(reasons))
        rows.append(f"| {profile} | {seed} | {status} | {data['delivery_p50']:.3f} | {data['delivery_p95']:.3f} | {data['delivery_p99']:.3f} | [{path.name}](evidence/{path.name}) |")

text = '''# Native Linux 2G measurements — component gate

The executable Dart driver uses the same NativeDelivery, MeshTransport, AccountSession and Rust bridge as Flutter, with real OpenMLS/SQLCipher, TLS API and PostgreSQL. Initial DM setup uses the consented KeyPackage/Welcome API. This is not a GUI timing benchmark or an Android/carrier/battery test.

Each trial offers 200 Unicode messages in each direction (400 distinct IDs), one per second/device for GPRS and every 1.5 seconds/device for severe. Time starts before local encryption/outbox COMMIT and ends after recipient decryption/inbox COMMIT. TLS/WSS sessions are warmed before impairments. Owned disposable netem containers apply 20 kbit/s per direction / RTT 1.5s / 3% loss for GPRS and 10 kbit/s / RTT 3s / 10% loss for severe. No host network interface is changed. Raw records, counters, exact source/binary hashes and source HEAD at each launch are retained. Builds/GUI tests may run concurrently; this is shared development hardware.

| Profile | Seed | Result | p50 seconds | p95 seconds | p99 seconds | Raw evidence |
|---|---:|---|---:|---:|---:|---|
''' + '\n'.join(rows) + '''

GPRS gate remains p95 <=15 seconds in every full trial. Severe requires eventual delivery, with a 1300-second parent watchdog and no claimed latency SLA. The raw failure from the first native seed 19 (p95 18.559 seconds) is preserved in v2-native-gprs-initial-fail.txt and native-netem-gprs-initial-19-200.json. No impairment, count or threshold was reduced. The fix removes batch-wide ACK/sync waiting: bounded writes refill independently from sync, immutable ciphertext remains in SQLCipher until durable ACK, and MLS control commits remain serial barriers.

A separate earlier severe trial delivered 400 IDs but failed to terminate with a CLOSE_WAIT socket. Both unsuccessful SDK-close variants remain FAIL; see [WEBSOCKET_CLOSE_FIX.md](WEBSOCKET_CLOSE_FIX.md). The measured fix explicitly owns and destroys the detached TLS socket after a validated Upgrade. Printed measurements from a hanging child are insufficient: the parent requires successful process exit. The renderer checks each run's checkout identity and transport source hashes, the consistency of its percentiles and the equality of the measured binary hashes across all six runs. Previous releases' measurements stay in version history.

WSS byte counters cover application framing, not TLS/network overhead or an exact 100-character envelope. Historical Python-client figures are separate in 2G_REPORT.md. These steady-link measurements do not complete the combined 60-second blackout, lost-ACK, SIGKILL, half-open, DB interruption and competing-media schedule. AT-013 and V2-08 remain partial. No universal 2G or production claim.
'''
if android:
    print('\n'.join(rows))
else:
    text += f'\nValidation checkout: `{head}`. A successful older measurement does not qualify changed source or binaries.\n'
    if failures:
        text += '\nObserved reasons for failing this candidate gate:\n\n'
        text += '\n'.join('- ' + failure for failure in failures) + '\n'
    (root / 'reports/NATIVE_2G_REPORT.md').write_text(text)
for failure in failures:
    print(failure)
print(f'Native network gate: {6 - len(failures)}/6 observed trials pass')
raise SystemExit(bool(failures))
