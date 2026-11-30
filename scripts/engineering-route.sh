#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
framework=tooling/compilationlab
expected=$(git rev-parse ":$framework")
if [[ ! -e "$framework/.git" ]] || [[ "$(git -C "$framework" rev-parse HEAD)" != "$expected" ]]; then
  echo 'Restore the pinned checkout with git submodule update --init tooling/compilationlab.' >&2
  exit 1
fi
if [[ -n "$(git -C "$framework" status --porcelain --untracked-files=all)" ]]; then
  echo 'The methodology checkout has local edits. Preserve them before running a pinned route.' >&2
  exit 1
fi
exec python3 -B "$framework/scripts/route.py" "${1:-feature}" --project-config .compilationlab/project.json
