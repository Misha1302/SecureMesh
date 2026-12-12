#!/usr/bin/env bash
# Run with two authorized API 35 test guests after installing the app and instrument.
set -euo pipefail
cd "$(dirname "$0")/../../.."
adb=${SECUREMESH_TEST_ADB:-adb}
client=${SECUREMESH_TEST_ANDROID_AIR_CLIENT:?set the central ADB serial}
server=${SECUREMESH_TEST_ANDROID_AIR_SERVER:?set the peripheral ADB serial}
test "$client" != "$server"
out=$(mktemp -d)
printf 'Instrumentation output directory %s\n' "$out"
app=com.example.securemesh_client
instrument=local.securemesh.wire.test/com.example.securemesh_client.NearbyWireInstrumentation
cargo_args=(--locked --manifest-path src/crypto_core/Cargo.toml --test nearby_android_air)
cargo test "${cargo_args[@]}" --no-run
for serial in "$client" "$server"; do
    "$adb" -s "$serial" shell "run-as $app sh -c 'mkdir -p cache/nearby-wire-test && cd cache/nearby-wire-test && for f in ready hello challenge response incoming outgoing read-hello read-response; do if test -f \"\$f\"; then unlink \"\$f\" || exit 1; fi; done'"
done
"$adb" -s "$server" shell am instrument -w -e role server -e bridge 1 "$instrument" >"$out/server.log" 2>&1 &
server_pid=$!
"$adb" -s "$client" shell am instrument -w -e role client -e bridge 1 "$instrument" >"$out/client.log" 2>&1 &
client_pid=$!
cleanup() {
    kill "$server_pid" "$client_pid" 2>/dev/null || :
}
trap cleanup EXIT
cargo test "${cargo_args[@]}" -- --ignored --nocapture
wait "$server_pid" "$client_pid"
trap - EXIT
for log in "$out/server.log" "$out/client.log"; do
    cat "$log"
    grep -Fxq 'INSTRUMENTATION_CODE: -1' "$log"
done
