"""Verify a committed synthetic draft survives process death without plaintext in DB/WAL."""
import secrets
import sqlite3
import tempfile
from pathlib import Path

from process_spike import Device, PersistentDevice


def contains(path, marker):
    return marker.encode("utf-8") in path.read_bytes()


def check_store(device, marker):
    for path in device.path.parent.glob(device.path.name + "*"):
        assert not contains(path, marker), f"draft marker in {path.suffix}"
        assert not contains(path, device.password), f"store credential in {path.suffix}"


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        marker = "smesh-draft-" + secrets.token_hex(32)
        # An ordinary live SQLite WAL contains this exact marker after commit.
        control = sqlite3.connect(root / "control.db")
        try:
            assert control.execute("PRAGMA journal_mode=WAL").fetchone() == ("wal",)
            control.execute("CREATE TABLE drafts(body TEXT)")
            control.execute("INSERT INTO drafts VALUES (?)", (marker,))
            control.commit()
            assert contains(root / "control.db-wal", marker)
        finally:
            control.close()
        device = Device(root)
        live = PersistentDevice.wrap(device)
        try:
            live.call("draft_put", group="local", text=marker)
            assert Path(str(device.path) + "-wal").stat().st_size > 32
            assert live.call("draft_get", group="local")["text"] == marker
            check_store(device, marker)
        finally:
            live.process.kill()
            live.process.wait(timeout=10)
        check_store(device, marker)
        assert device.call("draft_get", group="local")["text"] == marker
        check_store(device, marker)
    print("PASS: plaintext WAL control; live and killed SQLCipher store; committed draft reopened")


if __name__ == "__main__":
    main()
