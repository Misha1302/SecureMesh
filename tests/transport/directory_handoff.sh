#!/usr/bin/env bash
# Run the production Linux verifier and both transport writes in one disposable trial.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/../.." && pwd)
# Local checkouts publish non-default loopback ports from an untracked .env; CI has
# no such file and relies on the defaults, so this must not be unconditional.
if [[ -f "$root/.env" ]]; then
  set -a
  source "$root/.env"
  set +a
fi
# The handoff ABI (securemesh_kt_*) ships in the combined directory library that
# the Linux bundle installs; the crypto core alone does not export it.
library=$(realpath "${1:?supply the packaged libsecuremesh_key_directory.so}")
trial=$(mktemp -d)
trap 'rm -rf -- "$trial"' EXIT
mkdir "$trial/lib" "$trial/profile"
cp "$library" "$trial/lib/libsecuremesh_crypto.so"
(
  cd "$root/apps/client_flutter"
  # Repository convention: use the pinned local SDK, never an ambient `dart`.
  # CI installs Flutter into PATH through flutter-action instead and has no
  # .local/flutter, so the pinned path is a preference, not a requirement.
  dart_bin="$root/.local/flutter/bin/dart"
  [[ -x "$dart_bin" ]] || dart_bin=dart
  "$dart_bin" compile exe tool/directory_transport_trial.dart -o "$trial/transport"
)
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=localhost' \
  -addext 'subjectAltName=IP:127.0.0.1' -keyout "$trial/tls.key" -out "$trial/tls.pem" 2>/dev/null
SECUREMESH_KT_TRIAL_DIR="$trial/profile" cargo test --locked --release \
  --manifest-path "$root/src/key_directory/Cargo.toml" --test package_set queued_dm
"$trial/transport" "$trial/profile" "$trial/tls.pem" "$trial/tls.key"
