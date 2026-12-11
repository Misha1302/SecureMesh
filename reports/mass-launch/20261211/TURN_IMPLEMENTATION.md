# Implemented local TURN path — 2026-12-11

Real API credentials and real MLS signaling carried synthetic audio/video through coturn4.6.1-1build4. Each of two peers decoded3audio+3video frames; actual nominated ICE pairs were relay-only and DTLS connected. The same authenticated account/device profiles used for API issuance exchanged MLS signaling through HTTPS delivery/sync. Wrong and expired credentials produced no candidate; a subsequent valid capability still allocated relay candidates. This is a local aiortc integration test, not a Flutter hardware/NAT qualification.

The native Flutter path now obtains bounded temporary credentials only after accepted call signaling and before peer/capture creation. Missing configuration, errors and cancellation fail closed; no direct ICE fallback. A monotonic receipt budget prevents wall-clock rollback from extending the30-minute limit. UI consent states the duration limit and operator IP/traffic visibility. Existing MLS signaling and WebRTC DTLS-SRTP remain unchanged; no PQ media claim is made.

Server admission checks trusted current session, exact membership, conversation writeability and current roster under existing locks. Twelve grants per account per5minutes are persisted across restart. Misconfigured/partial/invalid secret configuration rejects API startup, without logging secret bytes or operator path. `/health/live` remains productionApproved=false independently of configuration.

Validation: API authorization/revocation/block/read-only/unconfigured/budget/restart controls PASS; four invalid startup configurations rejected;5Flutter tests PASS; analyzer PASS; existing host-only synthetic regression PASS. Commands, exit codes and raw retry history are in TURN_CHECKPOINT.json; exact source/binary hashes are in turn-execution-inputs.json. `make verify-call-relay` is a repeatable optional lab target after bootstrap; ordinary verify includes relay authorization and liveness approval assertions.

## Retained failures and corrections

The first media fixture reopened SQLCipher for each operation and therefore lost intentionally connection-local call state. It was corrected to hold two actual native clients open. No product persistence requirement was bypassed: transient calls intentionally do not resume after process death.

The first coturn fixture mounted an owner-only file but ran as root with all capabilities dropped. That process could not read another UID's0600file; coturn logged fallback to defaults and enumerated host interfaces. The fixture stopped and removed the container. This failed run did not meet the intended loopback-only boundary; no claim about external reachability or observed external traffic is made. The corrected image requires a nonempty readable private `/run/securemesh-turn.conf` before executing coturn, runs with the owning UID, and checks every actual owned IPv4/IPv6 socket for loopback binding. Missing/unreadable config negative controls exit1 before the server starts, in a network-disabled container. Do not copy lab loopback permission to production.

The IPv6 deny-all range also matched IPv4-mapped loopback in coturn. An explicit sole127.0.0.1allow overrides it; all other peer addresses remain denied. A private writable tmpfs SQLite path replaces the distro database path. Both failures remain recorded; final positive and negative controls pass with exact image SHA recorded in turn-media-final.log.

All4native capture/playback paths, secure TLS relay transport, network handover, resource/text-priority measurements, metadata disclosure, PQ profile and independent audits remain open. PRODUCTION_APPROVED=false; PUBLIC_LAUNCH_READY=false.

## Expiry boundary measured after peer review

The later real probe in turn-media-refresh-boundary.log issued a separate5-second lab capability. After its timestamp expired, a new allocation was rejected, but the already authenticated allocation successfully refreshed for600seconds. A30-minute credential timestamp is therefore not a hard server-side session duration. The app's monotonic timer is a cooperative client control; abrupt suspension and hostile clients are not bounded by that test. Hard server enforcement, global/per-user allocation and bandwidth quotas, credential rotation and termination require operational qualification before public use.

This matches the cached-authentication and REST-key lookup paths in [coturn4.6.1 server](https://raw.githubusercontent.com/coturn/coturn/4.6.1/src/server/ns_turn_server.c) and [user database](https://raw.githubusercontent.com/coturn/coturn/4.6.1/src/apps/relay/userdb.c). The probe records this limitation explicitly with hardServerSessionDeadlineQualified=false. No full-security PASS or release gate was promoted.
