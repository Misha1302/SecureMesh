#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
framework=.engineering/framework
bash scripts/engineering-pin.sh >/dev/null
exec python3 -B "$framework/scripts/route.py" "${1:-feature}" --project-config .engineering/project.json
