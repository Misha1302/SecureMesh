#!/usr/bin/env python3
"""Conservative, non-authoritative gate for the optional bounded runner.

This checks recorded statuses and evidence paths; 'make verify' runs actual tests.
"""
import csv
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
if subprocess.run([sys.executable, str(root / "tools/check_requirements.py")]).returncode:
    raise SystemExit(1)
matrix = root / "reports" / "ACCEPTANCE_MATRIX.csv"
with matrix.open(encoding="utf-8", newline="") as file:
    rows = list(csv.DictReader(file))
def has_evidence(reference):
    # The AT register uses both repository-relative and reports-relative paths.
    relative = Path((reference or "").strip())
    if relative.is_absolute() or ".." in relative.parts:
        return False
    for base in (root, matrix.parent):
        artifact = (base / relative).resolve()
        if (artifact.is_relative_to(root) and ".git" not in artifact.relative_to(root).parts
                and artifact.is_file() and artifact.stat().st_size > 0):
            return True
    return False


incomplete = []
for row in rows:
    if row["priority"] not in ("P0", "P1"):
        continue
    if row["status"] != "PASS":
        incomplete.append(f"{row['id']}:{row['status']}")
    elif not has_evidence(row["evidence"]):
        incomplete.append(f"{row['id']}:INSUFFICIENT_EVIDENCE")
if incomplete:
    print(f"Completion NOT REACHED: {len(incomplete)} P0/P1 tests not PASS; examples: {', '.join(incomplete[:8])}")
    raise SystemExit(1)
print('All AT P0/P1 recorded PASS; actual make verify still required.')
