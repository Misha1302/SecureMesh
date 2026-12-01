#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
framework=.engineering/framework
expected=$(git rev-parse ":$framework")
if [[ ! -e "$framework/.git" ]]; then
  echo 'Restore the pinned checkout with git submodule update --init .engineering/framework.' >&2
  exit 1
fi
if [[ "$(git -C "$framework" rev-parse HEAD)" != "$expected" ]]; then
  echo 'Framework HEAD differs from the indexed gitlink. Review git diff --submodule before selecting a revision.' >&2
  exit 1
fi
if [[ -n "$(git -C "$framework" status --porcelain --untracked-files=all)" ]]; then
  echo 'The methodology checkout has local edits. Preserve them before running a pinned route.' >&2
  exit 1
fi
python3 -B - "$expected" <<'PYTHON'
import json
import sys
from pathlib import Path

if json.loads(Path(".engineering/lock.json").read_bytes())["commit"] != sys.argv[1]:
    sys.exit("CompilationLab lock and project gitlink differ.")
PYTHON
printf '%s\n' "$expected"
