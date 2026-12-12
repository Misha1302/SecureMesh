"""Verify the Flutter notices physically present in a candidate APK against its locked SDK cache."""
import argparse
import gzip
from hashlib import file_digest, sha256
import json
from pathlib import Path
import zipfile

from pub_lock import hosted_packages

SEPARATOR = '\n' + '-' * 80 + '\n'
LIMIT = 16 * 1024 * 1024
ASSET = 'assets/flutter_assets/NOTICES.Z'


def digest(path):
    with path.open('rb') as stream:
        return file_digest(stream, 'sha256').hexdigest()


def check(apk, lock, cache):
    with zipfile.ZipFile(apk) as archive:
        if archive.namelist().count(ASSET) != 1 or archive.getinfo(ASSET).file_size > LIMIT:
            raise ValueError('Expected one bounded Flutter notice asset')
        with archive.open(ASSET) as asset, gzip.GzipFile(fileobj=asset) as stream:
            raw = stream.read(LIMIT + 1)
    if len(raw) > LIMIT:
        raise ValueError('Expanded notice exceeds limit')
    sections = raw.decode().replace('\r\n', '\n').split(SEPARATOR)
    bodies = {}
    for section in sections[1:]:
        names, separator, body = section.strip().partition('\n\n')
        if not separator or not body:
            raise ValueError('Malformed Flutter notice section')
        for name in names.splitlines():
            bodies.setdefault(name, set()).add(body.strip())
    matched = {}
    for name, (version, locked_hash) in hosted_packages(lock).items():
        local = cache / 'hosted/pub.dev' / f'{name}-{version}'
        hash_record = cache / 'hosted-hashes/pub.dev' / f'{name}-{version}.sha256'
        if hash_record.read_text().strip() != locked_hash:
            raise ValueError(f'Pub cache archive hash record differs from lock for {name}')
        paths = [local / n for n in ('LICENSE', 'LICENSE.md', 'COPYING') if (local / n).is_file()]
        if len(paths) != 1:
            raise ValueError(f'Expected one primary license for {name}')
        text = paths[0].read_text(encoding='utf-8').strip()
        if not text:
            raise ValueError(f'Empty license for {name}')
        if text in bodies.get(name, set()):
            kind = 'named'
        elif SEPARATOR in text:
            # Flutter flattens compound notices. The leading license is anonymous
            # and each subsequent attribution must survive with the same body.
            preamble, *parts = text.split(SEPARATOR)
            if preamble.strip() != sections[0].strip():
                raise ValueError(f'Compound notice preamble differs for {name}')
            for part in parts:
                labels, sep, body = part.strip().partition('\n\n')
                if not labels.strip() or not body.strip() or not sep or not all(
                        body.strip() in bodies.get(k, set()) for k in labels.splitlines()):
                    raise ValueError(f'Missing compound notice in APK for {name}')
            kind = 'compound'
        else:
            raise ValueError(f'APK lacks the locked package notice for {name}')
        matched[name] = {'version': version, 'archive_hash_in_lock': locked_hash,
                         'license_sha256': digest(paths[0]), 'notice_match': kind}
    return {'apk_sha256': digest(apk), 'pubspec_lock_sha256': digest(lock),
            'decompressed_notices_sha256': sha256(raw).hexdigest(), 'packages': matched}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk', type=Path)
    parser.add_argument('--pub-cache', type=Path, required=True)
    parser.add_argument('--lock', type=Path, default=Path('apps/client_flutter/pubspec.lock'))
    args = parser.parse_args()
    print(json.dumps(check(args.apk, args.lock, args.pub_cache), indent=2))
