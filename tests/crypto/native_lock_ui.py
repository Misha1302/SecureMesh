"""Exercise the Flutter UI lock against a disposable real SQLCipher profile."""
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]

with tempfile.TemporaryDirectory(prefix="securemesh-lock-") as folder:
    env = dict(os.environ, SECUREMESH_PROFILE=str(Path(folder) / "profile.db"),
               SECUREMESH_PROFILE_DIRECTORY=folder,
               SECUREMESH_CRYPTO_LIB=str(ROOT / "src/crypto_core/target/debug/libsecuremesh_crypto.so"))
    subprocess.run([str(ROOT / ".local/flutter/bin/flutter"), "test", "--no-pub",
                    "--reporter", "expanded", "integration/vault_lock_hosted_test.dart",
                    "integration/archive_lock_hosted_test.dart"],
                   cwd=ROOT / "apps/client_flutter", env=env, check=True, timeout=120)
