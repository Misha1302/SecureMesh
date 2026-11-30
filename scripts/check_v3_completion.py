"""Check the owner's cumulative V3 stages and recorded evidence, without authorizing release."""
import argparse
import csv
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
STAGES = {"core":{"CORE","CONDITIONAL"}, "full":{"CORE","FULL","CONDITIONAL"},
          "production":{"CORE","FULL","CONDITIONAL","PRODUCTION"}}


def pending(rows, stage, root):
    gaps = []
    for row in rows:
        if row["Stage"] not in STAGES[stage]:
            continue
        if row["Status"] != "PASS":
            gaps.append((row["ID"], row["Status"]))
            continue
        path = (root / row["Evidence"]).resolve()
        sha = row["Commit"]
        if (row["ExitCode"] != "0" or not row["Environment"].strip() or
                not path.is_relative_to(root) or not path.is_file() or path.stat().st_size == 0 or
                not re.fullmatch(r"[a-f0-9]{7,40}", sha) or
                subprocess.run(["git","cat-file","-e",sha+"^{commit}"],cwd=root,
                               stderr=subprocess.DEVNULL).returncode):
            gaps.append((row["ID"], "INSUFFICIENT_EVIDENCE"))
    return gaps


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stage", choices=STAGES, default="full")
    stage = parser.parse_args().stage
    # Check every original ID, platform, stage and criterion before filtering.
    subprocess.run([sys.executable, ROOT/"tools/check_requirements.py"], check=True)
    with (ROOT/"reports/V3_ACCEPTANCE_MATRIX.csv").open(newline="", encoding="utf-8") as file:
        gaps = pending(csv.DictReader(file), stage, ROOT)
    print(f"V3 {stage}: {len(gaps)} open. " + ", ".join(f"{key}={status}" for key,status in gaps))
    return int(bool(gaps))


if __name__ == "__main__":
    sys.exit(main())
