# Native group handoff through Dart TLS transports

The production Linux directory bridge now has explicit `tryOpenGroup` and `acceptGroupActivation` entrypoints. They require the separate native group symbols and never substitute the existing DM gate. The native store validates the certificate, saved own receipt and current root/KT state. This is a bridge prerequisite; group creation/consent UI and complete Flutter delivery orchestration are not enabled.

The first actual execution used the source-bound real group fixture's private encrypted export after fresh witness renewal, a compiled Dart driver and the integrated release library built at fb48bbe. `group-dart-handoff-first.log` records exit0. It rejected an incomplete certificate, adopted the exact certificate, rejected a changed envelope before write, sent immutable ciphertext through real WSS, lost the observer ACK, denied a changed HTTPS retry, then sent the same bytes through real HTTPS. Pending-owner and locked-profile checks wrote no further ciphertext. The observer deliberately returns403 and does not claim storage or decryption. The separate group server fixture tests real PostgreSQL delivery/sync and recipient decryption.

Provenance: GROUP_DART_HANDOFF_FIRST.json, group-dart-handoff-binaries.sha256, compiler/analyzer logs and integrated-group-native-release-build.log. The fixture uses synthetic accounts and a private loopback TLS certificate. No trust bypass or public service is involved. The first run predates the separately identified invitation clock-floor/self-pin fixes; it does not qualify those failure cases, general crypto security, Android/iOS/Windows or 2G performance.

Reproduction after bootstrap/building the current API, native CLI, founding helper and combined Linux library:

```sh
CARGO_BUILD_JOBS=1 TMPDIR="$PWD/.local/tmp" \
  tests/transport/group_handoff.sh /absolute/path/to/libsecuremesh_key_directory.so
```

The wrapper compiles Dart before the full synthetic formation fixture, generates a private ephemeral TLS identity, exports an encrypted profile only into an empty0700 temporary directory, prints input/binary hashes, executes the transport driver and deletes only its owned temporary directory. If the helper is not at the default debug location, set FoundingValidator to its absolute built path. The wrapper itself has syntax validation; an integrated wrapper execution after the pending fixes remains to run.

PRODUCTION_APPROVED=false; PUBLIC_LAUNCH_READY=false.
