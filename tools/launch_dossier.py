#!/usr/bin/env python3
"""Record existing acceptance gates; never infer or grant launch authorization.

--write captures local, read-only gate commands. --check checks a retained snapshot
against current requirement/checker bytes. Neither command replaces make verify.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
from datetime import datetime, timezone

ROOT = Path(__file__).resolve().parents[1]
FLAGS = ('IMPLEMENTATION_COMPLETE', 'AUTOMATED_ACCEPTANCE_PASS', 'SECURITY_QUALIFIED',
         'PHYSICAL_PLATFORM_QUALIFIED', 'OPERATIONAL_READY', 'DISTRIBUTION_READY',
         'MARKETING_CLAIMS_VERIFIED', 'EXTERNAL_AUDIT_PASS', 'OWNER_LAUNCH_APPROVED',
         'PUBLIC_LAUNCH_READY', 'PRODUCTION_APPROVED')
COMMANDS = (
    ('requirements', ['python3', 'tools/check_requirements.py']),
    ('at', ['python3', 'tools/check_completion.py']),
    ('v2', ['python3', 'scripts/check_v2_completion.py']),
    ('v3_full', ['python3', 'scripts/check_v3_completion.py', '--stage', 'full']),
    ('v3_production', ['python3', 'scripts/check_v3_completion.py', '--stage', 'production']),
)


def run(root, argv):
    p = subprocess.run(argv, cwd=root, capture_output=True, text=True, timeout=120)
    return {'argv': argv, 'exit_code': p.returncode, 'stdout': p.stdout, 'stderr': p.stderr}


def source_hashes(root):
    # Includes the original briefs, every docs/checks file, all gate implementations,
    # and canonical matrices. No second acceptance register is introduced.
    listing = run(root, ['git', 'ls-files', '-z', '--', '[0-9][0-9]*.md', 'AGENTS.md',
                         'PLAN.md', 'docs', 'checks', 'tools', 'scripts',
                         'reports/*ACCEPTANCE_MATRIX.csv', 'site/product-status.json'])
    if listing['exit_code']:
        raise ValueError('cannot enumerate canonical sources')
    paths = sorted(filter(None, listing['stdout'].split('\0')))
    return {p: hashlib.sha256((root / p).read_bytes()).hexdigest() for p in paths}


def source_state(root):
    """Bind tracked non-report bytes and visible untracked paths, including dirty app edits.

    Reports are excluded to avoid recursively hashing the snapshot itself. This is
    source consistency metadata, never build provenance or qualification.

    The secret-history gate is excluded for the same reason: it holds the reviewed
    finding count and fingerprint digest, and its own file hash appears as an entry
    in this snapshot. Recording that hash would make the two mutually dependent —
    every pin update rewrites the hash, which changes the reviewed set, which
    requires a new pin. `docs/quality/profiles/AT023_SUPPLY_CHAIN_RU.md` still
    carries the reviewed procedure, and Git history carries the gate.
    """
    excluded = [':!:reports', ':!:tests/quality/secret_history.py']
    listing = run(root, ['git', 'ls-files', '-z', '--', '.', *excluded])
    if listing['exit_code']:
        raise ValueError('cannot enumerate candidate source')
    hashes = {}
    for name in sorted(filter(None, listing['stdout'].split('\0'))):
        path = root / name
        # Gitlinks are directories or absent when uninitialized. Their index SHA
        # and dirty state are included separately, not read as ordinary files.
        if path.is_file():
            hashes[name] = hashlib.sha256(path.read_bytes()).hexdigest()
        elif path.is_symlink():
            hashes[name] = 'broken-symlink'
        else:
            hashes[name] = 'not-a-regular-file'
    status = run(root, ['git', 'status', '--porcelain=v1', '-z',
                        '--untracked-files=all', '--', '.', *excluded])
    untracked = run(root, ['git', 'ls-files', '--others', '--exclude-standard',
                           '-z', '--', '.', *excluded])
    index = run(root, ['git', 'ls-files', '--stage', '-z', '--', '.', *excluded])
    if any(item['exit_code'] for item in (status, untracked, index)):
        raise ValueError('cannot inspect candidate source state')
    gitlinks = [line for line in index['stdout'].split('\0') if line.startswith('160000 ')]
    return {'scope': 'tracked non-report files except the secret-history gate; '
                     'visible untracked paths; gitlink index and dirty status',
            'tracked_sha256': hashes, 'status_porcelain_z': status['stdout'],
            'untracked_paths': sorted(filter(None, untracked['stdout'].split('\0'))),
            'gitlinks': gitlinks}


def capture(root):
    revision = run(root, ['git', 'rev-parse', 'HEAD'])
    if revision['exit_code']:
        raise ValueError('cannot identify baseline')
    return {'schema': 'securemesh.launch-dossier.v1',
            'observed_at': datetime.now(timezone.utc).isoformat(),
            'baseline_commit': revision['stdout'].strip(),
            'scope': 'Source and recorded gate consistency only; no app execution or external audit.',
            'consistency_is_qualification': False, 'source_state': source_state(root),
            'flags': dict.fromkeys(FLAGS, False), 'source_sha256': source_hashes(root),
            'checks': {name: run(root, argv) for name, argv in COMMANDS}}


def validate(root, doc):
    errors = []
    if doc.get('consistency_is_qualification') is not False:
        errors.append('metadata consistency must not be presented as qualification')
    if doc.get('source_state') != source_state(root):
        errors.append('candidate source state changed; capture fresh observations')
    if doc.get('schema') != 'securemesh.launch-dossier.v1':
        errors.append('unsupported schema')
    flags = doc.get('flags')
    if not isinstance(flags, dict) or set(flags) != set(FLAGS) or any(v is not False for v in flags.values()):
        errors.append('snapshot cannot attest any positive launch flag')
    sha = doc.get('baseline_commit', '')
    if not isinstance(sha, str) or len(sha) != 40 or any(c not in '0123456789abcdef' for c in sha):
        errors.append('invalid baseline commit')
    elif run(root, ['git', 'merge-base', '--is-ancestor', sha, 'HEAD'])['exit_code']:
        errors.append('baseline is not in current candidate ancestry')
    if doc.get('source_sha256') != source_hashes(root):
        errors.append('canonical inputs changed; capture fresh gate observations')
    checks = doc.get('checks')
    if not isinstance(checks, dict) or set(checks) != {name for name, _ in COMMANDS}:
        errors.append('missing or unexpected gate command')
    else:
        for name, argv in COMMANDS:
            record = checks[name]
            if not isinstance(record, dict) or record.get('argv') != argv or type(record.get('exit_code')) is not int:
                errors.append(name + ': invalid command receipt')
            elif any(not isinstance(record.get(field), str) for field in ('stdout', 'stderr')):
                errors.append(name + ': missing raw output')
            else:
                current = run(root, argv)
                if current != record:
                    errors.append(name + ': observed result differs; capture fresh observations')
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--write', type=Path)
    group.add_argument('--check', type=Path)
    args = parser.parse_args()
    try:
        if args.write:
            args.write.parent.mkdir(parents=True, exist_ok=True)
            args.write.write_text(json.dumps(capture(ROOT), indent=2, ensure_ascii=False) + '\n')
            print('Recorded gate observations; all launch flags remain false.')
            return 0
        problems = validate(ROOT, json.loads(args.check.read_text()))
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        problems = [str(exc)]
    if problems:
        print('\n'.join(problems))
        return 1
    print('Snapshot consistent with canonical inputs and repeated gate results. Release remains on hold.')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
