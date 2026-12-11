"""One unchanged-candidate repetition; retain failed original trial separately."""
import datetime
import json
from pathlib import Path
import subprocess
import time

root = Path(__file__).resolve().parents[4]
out = Path(__file__).resolve().parent
command = [str(root / '.local/venv/bin/python'), '-u', 'tests/chaos-2g/native_run.py', '--profile', 'gprs', '--seeds', '19', '--count', '200', '--output-dir', str(out)]
receipt = {'command': command, 'revision': subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip(), 'startedUtc': datetime.datetime.now(datetime.timezone.utc).isoformat(), 'thresholdSeconds': 15, 'originalFailureRetained': 'reports/evidence/native-netem-gprs-19-200.json'}
with (out / 'trial.log').open('w') as log, (out / 'vmstat.log').open('w') as vm, (out / 'pressure.jsonl').open('w') as metrics:
    monitor = subprocess.Popen(['vmstat', '-w', '1'], stdout=vm, stderr=subprocess.STDOUT)
    try:
        trial = subprocess.Popen(command, cwd=root, stdout=log, stderr=subprocess.STDOUT)
        while True:
            sample = {'utc': datetime.datetime.now(datetime.timezone.utc).isoformat(), 'monotonic': time.monotonic()}
            for kind in ['cpu', 'memory', 'io']:
                sample[kind] = Path('/proc/pressure', kind).read_text().strip()
            try:
                sample['latestTrialProgress'] = json.loads((root / '.local/native-network-progress.json').read_text())
            except (FileNotFoundError, json.JSONDecodeError):
                sample['latestTrialProgress'] = None
            sample['meminfo'] = '\n'.join(line for line in Path('/proc/meminfo').read_text().splitlines() if line.startswith(('MemAvailable:', 'SwapFree:', 'Dirty:', 'Writeback:')))
            metrics.write(json.dumps(sample) + '\n'); metrics.flush()
            result = trial.poll()
            if result is not None:
                receipt['exitCode'] = result
                break
            time.sleep(1)
    finally:
        monitor.terminate(); monitor.wait(timeout=10)
receipt['endedUtc'] = datetime.datetime.now(datetime.timezone.utc).isoformat()
(out / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
raise SystemExit(receipt['exitCode'])
