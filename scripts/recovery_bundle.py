#!/usr/bin/env python3
"""Seal or open a quiesced SecureMesh server backup on a trusted Linux operator host."""
import argparse
import io
import os
import shutil
import subprocess
import tarfile
import tempfile
from pathlib import Path

AGE_DIR = Path(__file__).resolve().parents[1] / '.local/age-v1.3.2'


def ring_member(name):
    parts = name.split('/')
    return len(parts) == 2 and parts[0] == 'cursor-keys' and parts[1].endswith('.xml') and '\\' not in parts[1]


def add_regular(archive, path, name):
    with path.open('rb') as src:
        info = tarfile.TarInfo(name)
        info.size = os.fstat(src.fileno()).st_size
        archive.addfile(info, src)


def seal(dump, ring, discriminator, recipient, output):
    if not discriminator or ring.is_symlink() or dump.is_symlink() or not dump.is_file():
        raise ValueError('Expected a database dump, original key directory and application discriminator')
    files = sorted(ring.iterdir())
    if not any(path.match('key-*.xml') for path in files):
        raise ValueError('Backup lacks Data Protection keys')
    if any(path.is_symlink() or not path.is_file() or not ring_member('cursor-keys/' + path.name) for path in files):
        raise ValueError('Unexpected entry in key ring')
    with tempfile.TemporaryFile() as plain, tempfile.NamedTemporaryFile(dir=output.parent) as sealed:
        with tarfile.open(fileobj=plain, mode='w') as archive:
            add_regular(archive, dump, 'database.dump')
            domain = discriminator.encode('utf-8')
            info = tarfile.TarInfo('application-discriminator')
            info.size = len(domain)
            archive.addfile(info, io.BytesIO(domain))
            for path in files:
                add_regular(archive, path, 'cursor-keys/' + path.name)
        plain.seek(0)
        subprocess.run([AGE_DIR / 'age', '-e', '-r', recipient], stdin=plain, stdout=sealed, check=True)
        sealed.flush()
        os.fsync(sealed.fileno())
        os.link(sealed.name, output)  # Preserve any existing backup.
        directory = os.open(output.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)


def open_bundle(bundle, identity, destination):
    # age can emit plaintext chunks before it authenticates the final chunk.
    # Hold them in a private anonymous file until the entire ciphertext verifies.
    with tempfile.TemporaryFile() as plain:
        subprocess.run([AGE_DIR / 'age', '-d', '-i', identity, bundle], stdout=plain, check=True)
        plain.seek(0)
        with tarfile.open(fileobj=plain, mode='r:') as archive:
            members = archive.getmembers()
            names = {m.name for m in members}
            required = {'database.dump', 'application-discriminator'}
            if (not required <= names or len(names) != len(members)
                    or not any(name.startswith('cursor-keys/key-') for name in names)
                    or any(not m.isfile() or (m.name not in required and not ring_member(m.name)) for m in members)):
                raise ValueError('Unexpected contents of recovery bundle')
            destination.mkdir(mode=0o700)
            try:
                (destination / 'cursor-keys').mkdir(mode=0o700)
                for member in members:
                    with archive.extractfile(member) as src, (destination / member.name).open('xb') as dst:
                        os.fchmod(dst.fileno(), 0o600)
                        shutil.copyfileobj(src, dst)
            except BaseException:
                shutil.rmtree(destination)
                raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    pack = commands.add_parser('seal')
    pack.add_argument('--dump', required=True, type=Path)
    pack.add_argument('--ring', required=True, type=Path)
    pack.add_argument('--discriminator', required=True)
    pack.add_argument('--recipient', required=True)
    pack.add_argument('--output', required=True, type=Path)
    unpack = commands.add_parser('open')
    unpack.add_argument('--bundle', required=True, type=Path)
    unpack.add_argument('--identity', required=True, type=Path)
    unpack.add_argument('--destination', required=True, type=Path)
    args = vars(parser.parse_args())
    command = args.pop('command')
    os.umask(0o077)
    (seal if command == 'seal' else open_bundle)(**args)


if __name__ == '__main__':
    main()
