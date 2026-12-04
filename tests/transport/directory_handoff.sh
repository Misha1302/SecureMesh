#!/usr/bin/env bash
# Run the production Linux verifier and both transport writes in one disposable trial.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/../.." && pwd)
library=$(realpath "${1:?supply the packaged libsecuremesh_crypto.so}")
trial=$(mktemp -d)
trap 'rm -rf -- "$trial"' EXIT
mkdir "$trial/lib" "$trial/profile"
cp "$library" "$trial/lib/libsecuremesh_crypto.so"
(
  cd "$root/apps/client_flutter"
  dart compile exe tool/directory_transport_trial.dart -o "$trial/transport"
)
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=localhost' \
  -addext 'subjectAltName=IP:127.0.0.1' -keyout "$trial/tls.key" -out "$trial/tls.pem" 2>/dev/null
SECUREMESH_KT_TRIAL_DIR="$trial/profile" cargo test --locked --release \
  --manifest-path "$root/src/key_directory/Cargo.toml" --test package_set queued_dm
"$trial/transport" "$trial/profile" "$trial/tls.pem" "$trial/tls.key"
