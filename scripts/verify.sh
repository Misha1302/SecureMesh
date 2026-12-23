#!/usr/bin/env bash
set -uo pipefail
ulimit -c 0
cd "$(dirname "$0")/.."
# Compose publishes non-default loopback ports from .env; the integration fixtures
# read SECUREMESH_* variables, so an unloaded .env sends every test to a closed port.
if [[ -f .env ]]; then
  set -a
  source .env
  set +a
fi
mkdir -p .local/tmp
export TMPDIR="$PWD/.local/tmp"
failures=0
check() {
  if python3 scripts/record.py "$@"; then
    return 0
  else
    failures=$((failures+1))
    return 1
  fi
}
# The committed P0 index is a projection over receipts that this run is about to
# rewrite with new UTC stamps. Validate the committed index first, while it still
# describes the committed receipts: at the end of the run it must be refreshed, so
# a check placed after the refresh would only compare the file with itself.
check p0-inventory python3 tools/p0_inventory.py
check bundle python3 tools/verify_bundle.py
check requirements-inventory python3 tests/quality/requirements_inventory.py
check public-guide python3 tests/quality/site_status.py
check nuget-audit dotnet restore src/SecureMesh.Api --locked-mode --force -p:NuGetAudit=true -p:NuGetAuditMode=all -p:NuGetAuditLevel=low -warnaserror:NU1900,NU1901,NU1902,NU1903,NU1904,NU1905
check build dotnet build src/SecureMesh.Api --no-restore
check crypto-build cargo build --locked --manifest-path src/crypto_core/Cargo.toml
# Discover integration targets from Cargo, including newly added storage contracts.
check native-crypto-tests cargo test --locked --manifest-path src/crypto_core/Cargo.toml
check key-directory-proofs cargo test --locked --manifest-path src/key_directory/Cargo.toml
check founding-public-validator cargo build --locked --manifest-path src/key_directory/Cargo.toml --bin founding_public
check reordered-delivery python3 tests/crypto/reordered_delivery.py
check profile-wal-recovery python3 tests/crypto/profile_wal_recovery.py
check message-action-crash python3 tests/crypto/message_actions_crash.py
check message-action-boundaries python3 tests/crypto/message_action_boundaries.py
check profile-release-gate python3 tests/quality/profile_release.py
check crypto python3 tests/crypto/process_spike.py
check device-roster python3 tests/crypto/device_roster.py
check smoke-readiness python3 tests/quality/smoke_readiness.py
check health-approval .local/venv/bin/python tests/integration/health_approval.py
check smoke python3 tests/integration/smoke.py
check delivery .local/venv/bin/python tests/integration/delivery.py
check message-reactions .local/venv/bin/python tests/integration/message_reactions.py
check envelope-budget .local/venv/bin/python tests/integration/envelope_budget.py
check credential-versions .local/venv/bin/python tests/integration/credential_versions.py
check account-usernames .local/venv/bin/python tests/integration/account_usernames.py
check queued-invitations .local/venv/bin/python tests/integration/queued_invitations.py
check session-inactivity .local/venv/bin/python tests/integration/session_inactivity.py
check epochs .local/venv/bin/python tests/integration/epochs.py
check device-enrollment .local/venv/bin/python tests/integration/enrollment.py
check linked-device .local/venv/bin/python tests/integration/linked_device.py
check roster-revoked-unsaved .local/venv/bin/python tests/integration/linked_device.py --reconcile-unsaved
check roster-contention .local/venv/bin/python tests/integration/roster_contention.py
check enrollment-quota .local/venv/bin/python tests/integration/enrollment_quota.py
check migrations .local/venv/bin/python tests/integration/migrations.py
check account-removal .local/venv/bin/python tests/integration/account_removal.py
check conversation-message-blocks .local/venv/bin/python tests/integration/conversation_message_blocks.py
check call-relay-authorization .local/venv/bin/python tests/integration/call_relay.py
check private-blobs .local/venv/bin/python tests/integration/private_blobs.py
check verification-email-queue .local/venv/bin/python tests/integration/verification_email_queue.py
check account-recovery .local/venv/bin/python tests/integration/account_recovery.py
check session-delivery-order .local/venv/bin/python tests/integration/delivery_recovery_serialization.py
check security-email .local/venv/bin/python tests/integration/security_email.py
check profile-text .local/venv/bin/python tests/integration/profile_text.py
check contact-blocks .local/venv/bin/python tests/integration/contact_blocks.py
check mls-directory .local/venv/bin/python tests/integration/directory.py
check group-pending-server .local/venv/bin/python tests/integration/group_founding_pending.py
check group-activation-server .local/venv/bin/python tests/integration/group_founding_activation.py
check public-channels .local/venv/bin/python tests/integration/public_channels.py
check channel-comments .local/venv/bin/python tests/integration/channel_comments.py
check crawlable-channels .local/venv/bin/python tests/integration/crawlable_channels.py
check restore-v2 .local/venv/bin/python tests/integration/restore_v2.py
check replacement-host-restore bash -c 'bash scripts/install-age.sh && exec .local/venv/bin/python tests/integration/replacement_host_restore.py'
check secrets python3 scripts/scan_secrets.py
check pub-osv python3 tools/audit_pub_osv.py
check rust-format cargo fmt --manifest-path src/crypto_core/Cargo.toml -- --check
if [[ -x .local/security/bin/cargo-audit ]]; then
  check rustsec-current .local/security/bin/cargo-audit audit --file src/crypto_core/Cargo.lock --db .local/advisory-db --json
  check rustsec-browser .local/security/bin/cargo-audit audit --file src/browser_crypto/Cargo.lock --db .local/advisory-db --no-fetch --json
  check rustsec-directory .local/security/bin/cargo-audit audit --file src/key_directory/Cargo.lock --db .local/advisory-db --no-fetch --json
else
  check rustsec-tool test -x .local/security/bin/cargo-audit
fi
if [[ -x .local/flutter/bin/flutter ]]; then
  check linux-keyring-migration bash tests/integration/linux_keyring_migration.sh
  check native-roster-enqueue env SECUREMESH_TEST_FLUTTER="$PWD/.local/flutter/bin/flutter" .local/venv/bin/python tests/integration/linked_device.py --reconcile-unsaved --flutter-guard
  check automatic-roster-remove .local/venv/bin/python tests/integration/linked_device.py --reconcile-automatic
  check automatic-roster-approved-delayed .local/venv/bin/python tests/integration/linked_device.py --reconcile-approved-delayed
  check automatic-roster-accepted-control .local/venv/bin/python tests/integration/linked_device.py --reconcile-controls-accepted
  check automatic-roster-absent-control .local/venv/bin/python tests/integration/linked_device.py --reconcile-rekey-absent
  check detached-roster-revocation .local/venv/bin/python tests/integration/linked_device.py --reconcile-detached-notice
  check automatic-roster-add-ack-loss .local/venv/bin/python tests/integration/linked_device.py --reconcile-add-lost-ack
  check automatic-roster-remove-ack-loss .local/venv/bin/python tests/integration/linked_device.py --reconcile-remove-lost-ack
  check automatic-roster-contention .local/venv/bin/python tests/integration/linked_device.py --reconcile-contention
  check native-peer-revocation env SECUREMESH_TEST_FLUTTER="$PWD/.local/flutter/bin/flutter" .local/venv/bin/python tests/integration/linked_device.py --flutter-notice
  check native-linked-history env SECUREMESH_TEST_FLUTTER="$PWD/.local/flutter/bin/flutter" .local/venv/bin/python tests/integration/native_history_transfer.py --flutter
  check native-account-recovery env SECUREMESH_TEST_FLUTTER="$PWD/.local/flutter/bin/flutter" .local/venv/bin/python tests/integration/native_account_recovery.py
  check pub-dependency-graph bash -c 'cd apps/client_flutter && PUB_CACHE="$PWD/../../.local/pub-cache" ../../.local/flutter/bin/dart pub deps --json > ../../reports/evidence/v2-pub-deps.json'
  check pub-license-inventory python3 tools/inventory_pub_licenses.py
  check flutter-check bash -c 'FLUTTER_SUPPRESS_ANALYTICS=true PUB_CACHE="$PWD/.local/pub-cache" .local/flutter/bin/flutter analyze --no-pub apps/client_flutter'
  check flutter-layout bash -c 'cd apps/client_flutter && FLUTTER_SUPPRESS_ANALYTICS=true PUB_CACHE="$(pwd)/../../.local/pub-cache" ../../.local/flutter/bin/flutter test --no-pub test'
  check native-vault-lock python3 tests/crypto/native_lock_ui.py
  check tls-timeout python3 tests/integration/tls_timeout.py
  check native-transport .local/venv/bin/python tests/integration/native_transport.py
  check native-session .local/venv/bin/python tests/integration/native_session.py
  check onboarding-recovery .local/venv/bin/python tests/integration/onboarding_recovery.py
else
  check flutter-sdk test -x .local/flutter/bin/flutter
fi
check network-report python3 scripts/render_network_report.py
check native-network-provenance python3 tests/quality/native_trial_provenance.py
check native-network-report python3 scripts/render_native_network_report.py
check acceptance-gate python3 tools/check_completion.py
check v2-acceptance-gate python3 scripts/check_v2_completion.py
check v3-stage-controls python3 tests/quality/v3_completion.py
check v3-acceptance-gate python3 scripts/check_v3_completion.py --stage full
# The P0 index is a projection over receipts this run rewrites (each carries a UTC
# stamp), so refresh it from the receipts just produced. The semantic invariants
# (unmapped requirement, missing artifact, PASS without receipt) still fail loudly
# in the refresh itself; the committed-index freshness was checked at the start.
# The tamper control stays in the unit test.
check p0-inventory-refresh python3 tools/p0_inventory.py --write
check p0-inventory-tests python3 tests/quality/p0_inventory.py

if (( failures > 0 )); then
  echo "Verification failed: $failures check groups failed; see reports/evidence."
  exit 1
fi
