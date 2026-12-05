# Linux native network trials for V3-27 and V3-28

The six CI trials used two headless Linux Dart clients running NativeDelivery, MeshTransport, OpenMLS and SQLCipher against the HTTPS API and PostgreSQL. The runner measured time from local enqueue through recipient decryption and inbox commit. The tested merge commit `3ee3553a68e7dd9fff2e468874512027d078083d` and PR head `26d90a9a230157ef386f4a80ed9eaaa2d9dd6c42` have the same Git tree, `3d07f23b5acc70ba128f3081b889c5c2735e902a`. [CI run](https://github.com/Misha1302/SecureMesh/actions/runs/47154492440)

| Profile | Seed | Distinct delivered IDs | p95 seconds | Raw measurements |
| --- | ---: | ---: | ---: | --- |
| GPRS | 7 | 400 | 4.105 | [Artifact](https://github.com/Misha1302/SecureMesh/actions/runs/47154492440/artifacts/15752072881) |
| GPRS | 19 | 400 | 4.714 | [Artifact](https://github.com/Misha1302/SecureMesh/actions/runs/47154492440/artifacts/15752481342) |
| GPRS | 41 | 400 | 5.037 | [Artifact](https://github.com/Misha1302/SecureMesh/actions/runs/47154492440/artifacts/15750339960) |
| Severe | 7 | 400 | 162.160 | [Artifact](https://github.com/Misha1302/SecureMesh/actions/runs/47154492440/artifacts/15751693995) |
| Severe | 19 | 400 | 136.098 | [Artifact](https://github.com/Misha1302/SecureMesh/actions/runs/47154492440/artifacts/15752096692) |
| Severe | 41 | 400 | 92.541 | [Artifact](https://github.com/Misha1302/SecureMesh/actions/runs/47154492440/artifacts/15752775180) |

The GPRS link used 20 kbit/s per direction, 1.5 s RTT and 3% loss. All three p95 values met the 15 s gate. Severe used 10 kbit/s, 3 s RTT and 10% loss. Counting IDs across seeds confirmed 1,200 distinct deliveries per profile. Each seed delivered 200 messages in each direction and exited with code 0, with zero missing IDs, duplicates or watchdog timeouts. Review checked the six archive hashes against GitHub metadata, matched recorded source hashes to the candidate tree, compared binary hashes across trials and recalculated p95 from the 400 individual records per seed.

Both matrix rows require additional clients. The archived trials cover Linux only. Additional-platform network runs remain open for both rows. The Linux verification job also recorded a failed rekey fixture and the three incomplete product acceptance gates. [Linux job log](https://github.com/Misha1302/SecureMesh/actions/runs/47154492440/job/144440602022)

### Повтор на кандидате fd960e8

Все шесть артефактов повторно проверены на дереве CI `a5d1162`. В каждом профиле получено по 1 200 уникальных сообщений. Для seed 7, 19 и 41 p95 в GPRS составил соответственно 4,822, 5,319 и 4,623 с. В severe — 153,105, 127,700 и 205,865 с. Проверены сырые задержки каждого сообщения и p50/p95/p99 каждого прогона. Контроль с повторённым между прогонами ID, отрицательной задержкой и изменённым p99 был отклонён. [Артефакты шести Linux-прогонов](https://github.com/Misha1302/SecureMesh/actions/runs/47205607882)
