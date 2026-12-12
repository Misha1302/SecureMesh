"""Adversarial checks for the non-authoritative launch dossier snapshot."""
import copy
import importlib.util
from pathlib import Path
import unittest
import subprocess
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('dossier', ROOT / 'tools/launch_dossier.py')
dossier = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dossier)


class DossierTests(unittest.TestCase):
    def setUp(self):
        self.hashes = {'docs/criterion.md': 'a' * 64}
        self.doc = {'schema': 'securemesh.launch-dossier.v1', 'baseline_commit': 'b' * 40,
                    'consistency_is_qualification': False, 'source_state': {'fixture': 'unchanged'},
                    'flags': dict.fromkeys(dossier.FLAGS, False), 'source_sha256': self.hashes,
                    'checks': {name: self.receipt(None, argv) for name, argv in dossier.COMMANDS}}

    def receipt(self, root, argv):
        return {'argv': argv, 'exit_code': 0 if argv[0] == 'git' else 1,
                'stdout': 'open criteria', 'stderr': ''}

    def check(self, doc):
        with patch.object(dossier, 'source_state', return_value={'fixture': 'unchanged'}), patch.object(dossier, 'source_hashes', return_value=self.hashes), patch.object(dossier, 'run', side_effect=self.receipt):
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

    def test_consistency_cannot_be_qualification(self):
        self.doc['consistency_is_qualification'] = True
        self.assertIn('metadata consistency must not be presented as qualification', self.check(self.doc))

    def test_changed_source_state_rejected(self):
        self.doc['source_state'] = {'fixture': 'modified app bytes'}
        self.assertIn('candidate source state changed; capture fresh observations', self.check(self.doc))

    def test_real_uncommitted_app_edit_and_untracked_source_are_observed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(['git', 'init', '-q', directory], check=True)
            app = root / 'apps' / 'client.dart'
            app.parent.mkdir()
            app.write_text('before')
            subprocess.run(['git', 'add', '.'], cwd=root, check=True)
            subprocess.run(['git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
                            'commit', '-qm', 'fixture'], cwd=root, check=True)
            before = dossier.source_state(root)
            app.write_text('after')
            after = dossier.source_state(root)
            self.assertNotEqual(before['tracked_sha256'], after['tracked_sha256'])
            self.assertIn('apps/client.dart', after['status_porcelain_z'])
            (root / 'new-requirement.md').write_text('must not disappear')
            self.assertIn('new-requirement.md', dossier.source_state(root)['untracked_paths'])

    def test_unrelated_baseline_rejected(self):
        def unrelated(root, argv):
            result = self.receipt(root, argv)
            if argv[0] == 'git':
                result['exit_code'] = 1
            return result
        with patch.object(dossier, 'source_state', return_value={'fixture': 'unchanged'}), patch.object(dossier, 'source_hashes', return_value=self.hashes), patch.object(dossier, 'run', side_effect=unrelated):
            self.assertIn('baseline is not in current candidate ancestry', dossier.validate(ROOT, self.doc))


if __name__ == '__main__':
    unittest.main()
