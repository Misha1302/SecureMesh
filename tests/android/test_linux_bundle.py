import hashlib
from pathlib import Path
import tempfile
import unittest
import zipfile

from linux_bundle import restore


class LinuxBundleIdentityTest(unittest.TestCase):
    def test_exact_merge_checkout_and_immutable_artifact_digest(self):
        with tempfile.TemporaryDirectory() as dirname:
            directory = Path(dirname)
            archive, output = directory / 'candidate.zip', directory / 'bundle'
            commit = 'a' * 40
            with zipfile.ZipFile(archive, 'w') as package:
                package.writestr('securemesh-linux-x64.tar.gz', b'fixture bytes')
            def digest():
                return 'sha256:' + hashlib.sha256(archive.read_bytes()).hexdigest()

            self.assertFalse(restore(archive, digest(), commit, output))
            with zipfile.ZipFile(archive, 'a') as package:
                package.writestr('linux-checkout.txt', commit + '\n')
            self.assertFalse(restore(archive, digest(), 'b' * 40, output))
            with self.assertRaisesRegex(ValueError, 'digest mismatch'):
                restore(archive, 'sha256:' + '0' * 64, commit, output)
            self.assertFalse(output.exists())
            self.assertTrue(restore(archive, digest(), commit, output))
            self.assertEqual(output.read_bytes(), b'fixture bytes')
