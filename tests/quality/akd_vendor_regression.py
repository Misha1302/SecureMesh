"""Regression for a Cargo configuration selecting a different local AKD copy."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from akd_vendor import VENDOR


def test_overridden_vendor(archive):
    with tempfile.TemporaryDirectory() as temp_dir:
        temp = Path(temp_dir)
        alternate = temp / "alternate"
        shutil.copytree(VENDOR, alternate)
        (temp / ".cargo").mkdir()
        (temp / ".cargo/config.toml").write_text(
            '[patch.crates-io]\nakd_core = { path = "alternate" }\n'
        )
        guard = Path(__file__).with_name("akd_vendor.py").resolve()
        result = subprocess.run(
            [sys.executable, str(guard), str(archive.resolve())], cwd=temp,
            text=True, capture_output=True,
        )
        if result.returncode == 0 or "unexpected resolved akd_core manifest" not in result.stderr:
            raise AssertionError(f"guard did not reject the alternate manifest: {result.stdout} {result.stderr}")


if __name__ == "__main__":
    test_overridden_vendor(Path(sys.argv[1]))
    print("PASS: Cargo's alternate local AKD manifest was rejected")
