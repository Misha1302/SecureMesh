"""Adversarial checks for the non-authoritative launch dossier snapshot."""
import copy
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('dossier', ROOT / 'tools/launch_dossier.py')
dossier = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dossier)


class DossierTests(unittest.TestCase):
    def setUp(self):
        self.hashes = {'docs/criterion.md': 'a' * 64}
        self.doc = {'schema': 'securemesh.launch-dossier.v1', 'baseline_commit': 'b' * 40,
                    'flags': dict.fromkeys(dossier.FLAGS, False), 'source_sha256': self.hashes,
                    'checks': {name: self.receipt(None, argv) for name, argv in dossier.COMMANDS}}

    def receipt(self, root, argv):
        return {'argv': argv, 'exit_code': 0 if argv[0] == 'git' else 1,
                'stdout': 'open criteria', 'stderr': ''}

    def check(self, doc):
        with patch.object(dossier, 'source_hashes', return_value=self.hashes), patch.object(dossier, 'run', side_effect=self.receipt):
            return dossier.validate(ROOT, doc)

    def test_honest_incomplete_snapshot_is_valid(self):
        self.assertEqual(self.check(self.doc), [])

    def test_each_promoted_flag_is_rejected(self):
        for flag in dossier.FLAGS:
            with self.subTest(flag=flag):
                doc = copy.deepcopy(self.doc)
                doc['flags'][flag] = True
                self.assertIn('snapshot cannot attest any positive launch flag', self.check(doc))

    def test_changed_requirement_bytes_rejected(self):
        self.doc['source_sha256'] = {}
        self.assertIn('canonical inputs changed; capture fresh gate observations', self.check(self.doc))

    def test_rewritten_failure_exit_is_rejected(self):
        self.doc['checks']['v3_full']['exit_code'] = 0
        self.assertIn('v3_full: observed result differs; capture fresh observations', self.check(self.doc))

    def test_missing_gate_is_rejected(self):
        del self.doc['checks']['at']
        self.assertIn('missing or unexpected gate command', self.check(self.doc))

    def test_unrelated_baseline_rejected(self):
        def unrelated(root, argv):
            result = self.receipt(root, argv)
            if argv[0] == 'git':
                result['exit_code'] = 1
            return result
        with patch.object(dossier, 'source_hashes', return_value=self.hashes), patch.object(dossier, 'run', side_effect=unrelated):
            self.assertIn('baseline is not in current candidate ancestry', dossier.validate(ROOT, self.doc))


if __name__ == '__main__':
    unittest.main()
