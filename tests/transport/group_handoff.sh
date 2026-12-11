#!/usr/bin/env bash
# Full synthetic group formation fixture followed by real Dart TLS writes.
# Requires the isolated Compose environment, built API/helper and matching library.
set -Eeuo pipefail
umask 077
root=$(cd "$(dirname "$0")/../.." && pwd)
set -a
source "$root/.env"
set +a
library=$(realpath "${1:?supply the built libsecuremesh_key_directory.so}")
trial=$(mktemp -d)
trap 'rm -rf -- "$trial"' EXIT
mkdir "$trial/lib" "$trial/profile"
cp "$library" "$trial/lib/libsecuremesh_crypto.so"
(
  cd "$root/apps/client_flutter"
  "$root/.local/flutter/bin/dart" compile exe tool/group_transport_trial.dart -o "$trial/transport"
)
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=localhost' \
  -addext 'subjectAltName=IP:127.0.0.1' -keyout "$trial/tls.key" -out "$trial/tls.pem" 2>/dev/null
(
  cd "$root"
  SECUREMESH_GROUP_TRIAL_DIR="$trial/profile" \
    "$root/.local/venv/bin/python" tests/integration/group_founding_activation.py
)
# The exported quorum was renewed near fixture completion. Compile before that
# fixture so compilation cannot consume its bounded freshness lifetime.
sha256sum "$trial/transport" "$trial/lib/libsecuremesh_crypto.so" \
  "$trial/profile/profile.db" "$trial/profile/fixture.json" "$trial/profile/fresh.bundle"
"$trial/transport" "$trial/profile" "$trial/tls.pem" "$trial/tls.key"
