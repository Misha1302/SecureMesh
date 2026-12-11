#!/usr/bin/env python3
"""Synthetic receipt validation only, not a network or cryptography trial."""
import hashlib
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts'))
from native_trial_provenance import LINUX_BINARIES, LINUX_SOURCES, current_linux_provenance


class Provenance(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        for name in LINUX_SOURCES | LINUX_BINARIES:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(('fixture ' + name).encode())
        self.sources = self.hashes(LINUX_SOURCES)
        self.binaries = self.hashes(LINUX_BINARIES)

    def hashes(self, names):
        return {name: hashlib.sha256((self.root / name).read_bytes()).hexdigest() for name in names}

    def check(self):
        return current_linux_provenance(self.root, self.sources, self.binaries)

    def test_exact_current_inventory_passes(self):
        self.assertEqual(self.check(), [])

    def test_same_receipt_hashes_cannot_qualify_replaced_current_binary(self):
        for name in LINUX_BINARIES:
            with self.subTest(name=name):
                path = self.root / name
                old = path.read_bytes()
                path.write_bytes(b'different candidate')
                self.assertTrue(self.check())
                path.write_bytes(old)

    def test_omitted_source_and_binary_rejected(self):
        for mapping in (self.sources, self.binaries):
            name = next(iter(mapping))
            digest = mapping.pop(name)
            self.assertTrue(self.check())
            mapping[name] = digest

    def test_extra_receipt_paths_rejected_without_reading_them(self):
        for mapping in (self.sources, self.binaries):
            mapping['/must-not-read-this-unknown-artifact'] = '0' * 64
            self.assertTrue(self.check())
            del mapping['/must-not-read-this-unknown-artifact']

    def test_missing_current_artifact_rejected(self):
        (self.root / next(iter(LINUX_BINARIES))).unlink()
        self.assertTrue(self.check())

    def test_malformed_inventory_and_digests_rejected(self):
        for bad in (None, [], 'not a map'):
            self.assertTrue(current_linux_provenance(self.root, bad, self.binaries))
            self.assertTrue(current_linux_provenance(self.root, self.sources, bad))
        for bad in (None, 42, '0', 'G' * 64):
            key = next(iter(self.binaries))
            self.binaries[key] = bad
            self.assertTrue(self.check())

    def test_changed_source_rejected(self):
        (self.root / next(iter(LINUX_SOURCES))).write_bytes(b'changed source')
        self.assertTrue(self.check())


if __name__ == '__main__':
    unittest.main()
