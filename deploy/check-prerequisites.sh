#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 tools/verify_bundle.py
dotnet --version
cargo --version
docker compose version
echo 'Local read-only inspection. Release NOT_READY; no remote actions.'
python3 -c 'import json; print("PRODUCTION_APPROVED=" + json.dumps(json.load(open("site/product-status.json"))["productionApproved"]))'
python3 tools/check_completion.py
