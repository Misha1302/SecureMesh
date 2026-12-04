#!/usr/bin/env bash
# Real Secret Service on a private session bus and a disposable keyring.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export XDG_DATA_HOME="$scratch/data" XDG_CONFIG_HOME="$scratch/config" XDG_RUNTIME_DIR="$scratch/runtime"
mkdir -m 700 "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$XDG_RUNTIME_DIR"
unset GNOME_KEYRING_CONTROL
export SECUREMESH_ISOLATED_KEYRING=1 SECUREMESH_CRYPTO_LIB="$PWD/src/crypto_core/target/debug/libsecuremesh_crypto.so"
dart="$PWD/.local/flutter/bin/cache/dart-sdk/bin/dart"
cd apps/client_flutter
dbus-run-session -- bash -eu -o pipefail -c '
  head -c 32 /dev/urandom | base64 | gnome-keyring-daemon --foreground --unlock --components=secrets --control-directory="$XDG_RUNTIME_DIR/keyring" >/dev/null &
  daemon=$!
  trap "kill $daemon 2>/dev/null || true; wait $daemon || true" EXIT
  for _ in {1..100}; do
    if gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.NameHasOwner org.freedesktop.secrets | grep -q true; then break; fi
    sleep 0.1
  done
  "$1" tool/linux_keyring_smoke.dart
' _ "$dart"
