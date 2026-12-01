#!/usr/bin/env python3
"""Verify the resolved key-directory dependencies and the published AKD sources."""
import argparse
import hashlib
import json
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
TARGET = "x86_64-unknown-linux-gnu"  # release host for kt-witness
REGISTRY = "registry+https://github.com/rust-lang/crates.io-index"


def verify_resolution(vendor):
    manifest = ROOT / "src/key_directory/Cargo.toml"
    graph = json.loads(subprocess.check_output([
        "cargo", "metadata", "--locked", "--format-version", "1",
        "--filter-platform", TARGET, "--manifest-path", str(manifest),
    ]))
    nodes = {node["id"]: node for node in graph["resolve"]["nodes"]}
    packages = {p["id"]: p for p in graph["packages"] if p["id"] in nodes}

    def package(name, version, source):
        matches = [p for p in packages.values() if p["name"] == name]
        if len(matches) != 1 or (matches[0]["version"], matches[0]["source"]) != (version, source):
            raise ValueError(f"expected a single resolved {name} {version} from {source}")
        return matches[0]

    root = packages[graph["resolve"]["root"]]
    if Path(root["manifest_path"]).resolve() != manifest.resolve():
        raise ValueError("unexpected key-directory root manifest")
    akd = package("akd", "0.13.0", REGISTRY)
    core = package("akd_core", "0.13.0+securemesh.1", None)
    if Path(core["manifest_path"]).resolve() != (vendor / "Cargo.toml").resolve():
        raise ValueError("unexpected resolved akd_core manifest")
    curve = package("curve25519-dalek", "5.1.0", REGISTRY)
    signing = package("ed25519-dalek", "3.0.0", REGISTRY)

    for parent, children in ((root, (akd, signing)), (akd, (core,)), (core, (curve, signing))):
        normal_deps = {
            edge["pkg"] for edge in nodes[parent["id"]]["deps"]
            if any(kind["kind"] is None for kind in edge["dep_kinds"])
        }
        for child in children:
            if child["id"] not in normal_deps:
                raise ValueError(f"missing production dependency {parent['name']} -> {child['name']}")
    if not {"vrf", "whatsapp_v1"} <= set(nodes[core["id"]]["features"]):
        raise ValueError("missing AKD VRF features")
    if "legacy_compatibility" not in nodes[curve["id"]]["features"]:
        raise ValueError("missing AKD scalar compatibility")
    signing_features = nodes[signing["id"]]["features"]
    if "digest" not in signing_features or "legacy_compatibility" in signing_features:
        raise ValueError("unexpected Ed25519 verification features")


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
    verify_resolution(vendor)
    print(f"Verified {len(expected)} AKD files and resolved Dalek dependencies for {TARGET}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    verify(parser.parse_args().archive, VENDOR)
