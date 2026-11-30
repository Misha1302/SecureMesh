#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
framework=tooling/compilationlab
bash scripts/engineering-pin.sh >/dev/null
exec python3 -B "$framework/scripts/route.py" "${1:-feature}" --project-config .compilationlab/project.json
