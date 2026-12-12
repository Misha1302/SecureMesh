"""Run the named native recovery criterion and bind the actual Rust result to its inputs."""
from hashlib import sha256
import json
from pathlib import Path
import platform
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
FRAMEWORK = ROOT / ".engineering/framework"
CORE = ROOT / "src/crypto_core"
TARGET = "interrupted_archive_copy_retries_without_changing_original_or_pending_message"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def main():
    subprocess.run(["bash", "scripts/engineering-route.sh", "restore"], cwd=ROOT,
                   check=True, stdout=subprocess.DEVNULL)
    sys.path.insert(0, str(FRAMEWORK / "scripts"))
    from trace import validate

    path = ROOT / ".compilationlab/archive-trace.json"
    row, = json.loads(path.read_bytes())
    if row["test"] != {"path": "src/crypto_core/tests/profile_archive.rs", "symbol": TARGET}:
        raise ValueError("Unexpected archive test locator")
    def input_digests():
        inputs = {path, Path(__file__).resolve(), ROOT / row["test"]["path"], ROOT / row["spec"],
                  ROOT / row["contract"], CORE / "Cargo.toml", CORE / "Cargo.lock",
                  *(CORE / "src").rglob("*.rs"), *(CORE / "profile_migrations").rglob("*.sql")}
        if (CORE / "build.rs").exists():
            inputs.add(CORE / "build.rs")
        return {p.relative_to(ROOT).as_posix(): sha256(p.read_bytes()).hexdigest() for p in sorted(inputs)}

    snapshot = input_digests()
    revision = git("rev-parse","HEAD")
    dirty = bool(git("status","--porcelain","--", *snapshot.keys()))
    receipt = ROOT / ".local/quality/archive-trace-receipt.json"
    if ROOT / row["evidence"] != receipt:
        raise ValueError("Unexpected archive receipt path")
    receipt.unlink(missing_ok=True)
    command = ["cargo", "+1.94.1", "test", "--locked", "--manifest-path", str(CORE / "Cargo.toml"),
               "--test", "profile_archive", "--", "--exact", TARGET, "--color", "never"]
    # A cargo test filter matching zero tests also exits successfully.
    result = subprocess.run(command, cwd=ROOT, check=True, stdout=subprocess.PIPE, text=True)
    lines = result.stdout.splitlines()
    if [line for line in lines if line.startswith("test ") and " ... " in line] != [f"test {TARGET} ... ok"]:
        raise ValueError("Cargo did not execute exactly the expected test")
    payload = {
        "requirements": [row["id"]], "status":"PASS", "exit_code":result.returncode,
        "executed_tests":[row["test"]], "runner":"tests/quality/archive_trace.py",
        "product_commit":revision, "modified_inputs":dirty, "framework_commit":git("rev-parse",":.engineering/framework"),
        "platform":platform.platform(), "toolchain":subprocess.check_output(
            ["rustc","+1.94.1","--version"], text=True).strip(),
        "trace_digests":{row["id"]:sha256(json.dumps(row, sort_keys=True, ensure_ascii=False,
            separators=(",",":")).encode()).hexdigest()},
        "inputs":snapshot
    }
    if input_digests() != snapshot or revision != git("rev-parse", "HEAD"):
        raise ValueError("Inputs changed during archive qualification")
    receipt.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=receipt.parent, delete=False) as out:
        json.dump(payload, out, indent=2)
        out.write("\n")
    Path(out.name).replace(receipt)
    validate(ROOT, path)
    print(f"{row['id']} PASS on {payload['product_commit']} ({payload['toolchain']}); {row['evidence']}")


if __name__ == "__main__":
    main()
