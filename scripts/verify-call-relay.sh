#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
ulimit -c 0
umask 077
if [[ -f .env ]]; then
  set -a
  source .env
  set +a
fi
mkdir -p .local/tmp
export TMPDIR="$PWD/.local/tmp"
python3 -m venv .local/calls-venv
.local/calls-venv/bin/pip install -r requirements-call-lab.txt
.local/calls-venv/bin/python -m grpc_tools.protoc -Icontracts/runtime --python_out=.local contracts/runtime/wire.proto
dotnet restore src/SecureMesh.Api --locked-mode
dotnet build src/SecureMesh.Api --no-restore
.local/calls-venv/bin/python tests/integration/call_relay.py
docker build -f tests/integration/Dockerfile.turn-lab -t securemesh-turn-lab:local tests/integration
.local/calls-venv/bin/python tests/integration/turn_call.py
