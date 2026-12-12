# TURN integration — development runbook, not deployment approval

Status: API issuance/startup negatives, monotonic lease client tests, analyzer and actual coturn synthetic media/credential controls passed. Full product/call-platform qualification remains open. PRODUCTION_APPROVED=false.

The API defaults to relay unavailable when neither CallRelay:Urls nor CallRelay:SecretFile is configured. Partial/malformed configuration rejects startup. A trusted conversation member can request a temporary lease only while its conversation is writable and its entire device roster remains trusted/current. The account budget is twelve issuances per five minutes across API restarts. Credential timestamps limit new allocation authentication to thirty minutes; existing allocation Refresh can outlive that timestamp. Revocation blocks new API grants, but does not instantly revoke an existing coturn allocation. The client deadline is a separate cooperative control, not a hard server-side session cap. The client closes its call before its bounded monotonic lease deadline. The initial UI discloses the limit and operator IP/traffic visibility before consent.

Operator configuration keys (no credentials in this document):

- CallRelay__Urls__0: turn:host:port?transport=udp or turns:host:port?transport=tcp; at most two explicit URLs.
- CallRelay__SecretFile: absolute path to a private32–256-byte printable ASCII secret file, with no trailing newline. Use the same secret in the operator's coturn REST authentication configuration. Never put it in a client, source, command-line argument, screenshot or log.

Production provisioning is intentionally not performed here. Before such provisioning, qualify certificate validation for turns on all four native platforms; quota/bandwidth abuse controls; allowed relay peer ranges excluding private/loopback/multicast service targets; failure/restart/rotation; UDP/TCP/TLS reachability; capacity, retention and monitoring; credential expiry; network handover and text-priority coexistence. The lab permits loopback solely to test two local synthetic peers and must never be copied into an internet-facing service configuration.

Commands from this worktree for local tests, after the network diagnostic quiet window:

```bash
set -a
source .env
set +a
export TMPDIR="$PWD/.local/tmp"
# Set these to the exact built candidate when using an isolated worktree:
export SECUREMESH_TEST_NATIVE_DIR=/absolute/path/to/candidate/src/crypto_core/target/debug
export KeyPackageValidator="$SECUREMESH_TEST_NATIVE_DIR/securemesh-crypto"
export SECUREMESH_CRYPTO_BIN="$KeyPackageValidator"
dotnet restore src/SecureMesh.Api/SecureMesh.Api.csproj --locked-mode
dotnet build src/SecureMesh.Api/SecureMesh.Api.csproj --no-restore
.local/venv/bin/python tests/integration/call_relay.py
docker build -f tests/integration/Dockerfile.turn-lab -t securemesh-turn-lab:local tests/integration
python3 -m venv .local/calls-venv
.local/calls-venv/bin/pip install -r requirements-call-lab.txt
.local/calls-venv/bin/python tests/integration/turn_call.py
```

The local media test creates a short-lived named container on loopback34783, relay ports55300–55320, its own synthetic database/accounts, a private temporary secret/config file, real API-issued credentials, two real MLS stores and synthetic audio/video. It asserts relay-only nominated pairs and decoded media in both directions. Invalid and expired credentials must yield no fallback candidate. It removes its container/config/database on exit and records redacted coturn logs plus exact image/package identity. This is not a physical Flutter call, NAT/roaming measurement, or an external security audit.
