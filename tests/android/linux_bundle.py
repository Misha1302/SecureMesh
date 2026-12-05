"""Restore a desktop workflow bundle only for the exact checked-out Git tree."""
import hashlib
from pathlib import Path
import shutil
import sys
import zipfile


def restore(archive, digest, commit, output):
    with archive.open('rb') as stream:
        if 'sha256:' + hashlib.file_digest(stream, 'sha256').hexdigest() != digest:
            raise ValueError('Linux candidate artifact digest mismatch')
        with zipfile.ZipFile(stream) as package:
            # The run head can refer to the unmerged PR. Older uploads lack the
            # checkout identity and require a build from the current checkout.
            marker = 'linux-checkout.txt'
            if marker not in package.namelist():
                return False
            if package.namelist().count(marker) != 1 or package.getinfo(marker).file_size != 41:
                raise ValueError('Invalid Linux checkout marker')
            if package.read(marker) != (commit + '\n').encode('ascii'):
                return False
            name = 'securemesh-linux-x64.tar.gz'
            if package.namelist().count(name) != 1:
                raise ValueError('Expected exactly one Linux bundle')
            with package.open(name) as src, output.open('wb') as dst:
                shutil.copyfileobj(src, dst)
    return True


if __name__ == '__main__':
    ok = restore(Path(sys.argv[1]), sys.argv[2], sys.argv[3], Path(sys.argv[4]))
    sys.exit(0 if ok else 3)
