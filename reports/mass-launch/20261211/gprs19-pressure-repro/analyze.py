"""Deterministic stage comparison. Await durations include scheduling, not just Rust."""
import json
import math
from pathlib import Path

root = Path(__file__).resolve().parents[4]
out = Path(__file__).resolve().parent

def p95(values):
    ordered = sorted(values)
    return ordered[max(0, math.ceil(.95 * len(ordered)) - 1)] if ordered else None

metrics = {'queueAwait': ('queue_commit', 'start'),
           'queueToDispatch': ('dispatch_current', 'queue_commit'),
           'dispatchToSaved': ('saved', 'dispatch_current'),
           'ingestAwait': ('ingest_commit', 'ingest_start')}
result = []
for path in [root / 'reports/evidence/native-netem-gprs-7-200.json',
             root / 'reports/evidence/native-netem-gprs-19-200.json',
             out / 'native-netem-gprs-19-200.json']:
    if not path.exists():
        continue
    trial = json.loads(path.read_text())
    record = {'path': str(path.relative_to(root)), 'head': trial['source_head_at_start'],
              'binarySha256': trial['binary_sha256'], 'sourceSha256': trial['source_sha256'],
              'reportedDeliveryP95': trial['delivery_p95'], 'childExitCode': trial['child_exit_code'],
              'missing': trial['missing_ids'], 'duplicates': trial['duplicates'], 'windows': []}
    for low, high in [(0, 300), (20, 50), (100, 200)]:
        rows = [r for r in trial['records'] if low <= r['start'] < high]
        record['windows'].append({'messageStartRange': [low, high], 'count': len(rows),
            'nearestRankP95Seconds': {**{name: p95([r[end] - r[start] for r in rows if end in r and start in r])
                                        for name, (end, start) in metrics.items()},
                                      'delivery': p95([r['delivery_seconds'] for r in rows])}})
    result.append(record)
(out / 'stage-comparison.json').write_text(json.dumps(result, indent=2) + '\n')
for trial in result:
    print(trial['path'], trial['reportedDeliveryP95'], trial['windows'][1])
