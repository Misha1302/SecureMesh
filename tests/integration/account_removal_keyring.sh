#!/usr/bin/env bash
# Invoked inside a private session bus, with disposable XDG directories.
set -euo pipefail
umask 077
control="$XDG_RUNTIME_DIR/keyring"
printf %s "$SECUREMESH_REMOVE_PASSPHRASE" |
  gnome-keyring-daemon --foreground --unlock --components=secrets --control-directory="$control" >/dev/null 2>&1 &
daemon=$!
trap 'kill "$daemon" 2>/dev/null || true; wait "$daemon" || true' EXIT

bus_has_keyring() {
  gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
    --method org.freedesktop.DBus.NameHasOwner org.freedesktop.secrets | grep -q true
}
for _ in {1..60}; do
  if bus_has_keyring; then break; fi
  sleep 0.1
done
bus_has_keyring
profile_id=$(printf %s "$(realpath "$SECUREMESH_PROFILE")" | sha256sum | cut -d' ' -f1)
attrs=(application org.securemesh.profile.v1 profile "$profile_id")
# The fixture creates the same credential payload as LinuxProfileKeyring.enable.
credential=$(python3 -c 'import json,os,sys; print(json.dumps(dict(profile=sys.argv[1],deviceId=os.environ["SECUREMESH_REMOVE_DEVICE"],passphrase=os.environ["SECUREMESH_REMOVE_PASSPHRASE"])))' "$profile_id")
printf %s "$credential" | secret-tool store --label='Disposable SecureMesh unlock' "${attrs[@]}"
test "$(secret-tool lookup "${attrs[@]}")" = "$credential"

if [[ "$SECUREMESH_REMOVE_KEYRING" == unavailable ]]; then
  DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/unavailable" "$@"
  test "$(secret-tool lookup "${attrs[@]}")" = "$credential"
else
  "$@"
  bus_has_keyring
  remaining=$(gdbus call --session --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets \
    --method org.freedesktop.Secret.Service.SearchItems "{'application':'org.securemesh.profile.v1','profile':'$profile_id'}")
  [[ "$remaining" == '(@ao [], @ao [])' ]]
fi
