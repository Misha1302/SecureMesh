# Linux native delivery, 4 December 2026

[GitHub Actions run 47377791657](https://github.com/Misha1302/SecureMesh/actions/runs/47377791657) exercised the six standard Linux network jobs for PR 15 at head `dd3f60e4e53785500897a792bb9e2db34f8052ea`. Each raw receipt records the tested checkout `d7672679db3658016e0192c486aa5aa027358372`, binary and source digests, Linux queue counters and per-message delivery observations.

Two native clients used the production Dart transport, OpenMLS, SQLCipher, API and PostgreSQL over shaped network links. Each seed carried 200 texts in each direction. All six client runs exited 0 with zero missing IDs, zero duplicates and no timeout. The GPRS link used 20 kbit/s in each direction, 1500 ms RTT and 3% loss. The severe link used 10 kbit/s, 3000 ms RTT and 10% loss. Only GPRS has the 15 s warm p95 threshold.

| Profile and seed / raw artifact | p50, s | p95, s | p99, s | Client CPU, s | Peak RSS, MiB | SHA-256 of raw JSON |
|---|---:|---:|---:|---:|---:|---|
| [gprs-7](https://github.com/Misha1302/SecureMesh/actions/runs/47377791657/artifacts/15864215981) | 2.789 | 3.929 | 4.773 | 20.79 | 335.4 | `983319719512281e583bd4f2ee741d7a131b1f89d15eaf68142f1e4bc9cae78b` |
| [gprs-19](https://github.com/Misha1302/SecureMesh/actions/runs/47377791657/artifacts/15864495837) | 3.051 | 5.854 | 7.961 | 26.75 | 337.6 | `7bd6c2f5781f512867c96c17d4e12403d92ae4fc4243a93a4335ffedecfe3a55` |
| [gprs-41](https://github.com/Misha1302/SecureMesh/actions/runs/47377791657/artifacts/15864772135) | 2.863 | 4.736 | 5.605 | 20.57 | 332.4 | `7b48c11f80ccd173e1833763f524affdf2cd4419466204e6d1e421f61fd1d351` |
| [severe-7](https://github.com/Misha1302/SecureMesh/actions/runs/47377791657/artifacts/15862388190) | 60.461 | 154.451 | 160.209 | 31.54 | 324.7 | `1d9e724ef23d106936c9e7669ff2a789dfc1f68fc922af2c54955f5f274c3f86` |
| [severe-19](https://github.com/Misha1302/SecureMesh/actions/runs/47377791657/artifacts/15863167288) | 52.825 | 127.814 | 131.815 | 29.03 | 332.1 | `6b5464c952e69f283e85dfe6cea07ebdaa4262cb852582f9fd17a9ddb75ab44b` |
| [severe-41](https://github.com/Misha1302/SecureMesh/actions/runs/47377791657/artifacts/15861889579) | 62.954 | 205.606 | 212.752 | 54.28 | 334.8 | `bcff6a250c614406b94bbaf3d08dab4decf4681961922f67109273deb52d07dd` |

Use `make native-network-gprs` followed by `make native-network-severe` on an isolated Linux runner to exercise all six conditions. The [workflow](../../.github/workflows/local.yml) invokes the same production trial for each seed. The reported CPU and RSS apply to the instrumented client process. Battery draw and physical radio performance require device measurements. The separate [PQ wire experiment](pq-endpoint-suites-20261204/README.md) measured a different client stack and does not qualify the production PQ migration.
