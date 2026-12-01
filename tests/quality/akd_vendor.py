#!/usr/bin/env python3
"""Compare the directory's manifest-only adaptation with the published AKD crate."""
import argparse
import hashlib
import subprocess
from pathlib import Path
import tarfile
import tomllib

ROOT = Path(__file__).resolve().parents[2]
VENDOR = ROOT / "src/key_directory/vendor/akd_core"
ARCHIVE = "ce56523cc567545912841354a5efe22db939f87eb4e817372466491c7845053f"
LICENSES = {
    "LICENSE-APACHE": "62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a",
    "LICENSE-MIT": "da6d3703ed11cbe42bd212c725957c98da23cbff1998c05fa4b3d976d1a58e93",
}


def verify(archive, vendor):
    if hashlib.sha256(archive.read_bytes()).hexdigest() != ARCHIVE:
        raise ValueError("unexpected upstream archive digest")
    expected = set(LICENSES)
    for name, digest in LICENSES.items():
        if hashlib.sha256((vendor / name).read_bytes()).hexdigest() != digest:
            raise ValueError(f"{name} differs from upstream commit 43a60cc")

    with tarfile.open(archive, "r:gz") as crate:
        for member in crate:
            name = Path(member.name).relative_to("akd_core-0.13.0").as_posix()
            if not member.isfile() or name in {"Cargo.lock", "Cargo.toml.orig", ".cargo_vcs_info.json"}:
                continue
            expected.add(name)
            released = crate.extractfile(member).read()
            shipped = (vendor / name).read_bytes()
            if name == "Cargo.toml":
                manifest = tomllib.loads(released.decode())
                manifest["package"]["version"] = "0.13.0+securemesh.1"
                curve = manifest["dependencies"]["curve25519-dalek"]
                curve.update(version="=5.1.0", features=["legacy_compatibility"])
                signing = manifest["dependencies"]["ed25519-dalek"]
                signing.update(version="=3.0.0", features=["digest"])
                if manifest != tomllib.loads(shipped.decode()):
                    raise ValueError("unexpected manifest change")
            elif released != shipped:
                raise ValueError(f"source differs from upstream: {name}")
    actual = set()
    for path in vendor.rglob("*"):
        if path.is_symlink():
            raise ValueError(f"unexpected symlink: {path.name}")
        if path.is_file():
            actual.add(path.relative_to(vendor).as_posix())
    if actual != expected:
        raise ValueError(f"unexpected vendor file set: {sorted(actual ^ expected)}")
    # Cargo unifies dependency features. AKD only requires the legacy scalar
    # constructor in curve25519, never the legacy Ed25519 signature verifier.
    tree = subprocess.check_output(
        ["cargo", "tree", "--locked", "--manifest-path", str(ROOT / "src/key_directory/Cargo.toml"),
         "-e", "features", "-i", "ed25519-dalek"], text=True,
    )
    if 'ed25519-dalek feature "legacy_compatibility"' in tree:
        raise ValueError("the directory dependency graph enables legacy signature verification")
    print(f"Verified {len(expected)} AKD files and strict Ed25519 dependency features")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    verify(parser.parse_args().archive, VENDOR)
