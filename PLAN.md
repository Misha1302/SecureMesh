# SecureMesh — execution plan

## P0 — автономная мультитранспортная доставка (04.12.2026)

Обязательное дополнение владельца: [V3 ТЗ, NET-01–NET-12 (NET-10 — P2) и NET-T01–NET-T16](docs/v3/PRODUCT_REQUIREMENTS_RU.md#автономная-мультитранспортная-доставка-и-устойчивость-к-блокировкам--net-решение-владельца-от-04122026). P0 — без дополнительных покупок/подписок/специальных SIM/договоров, без ручных подтверждений каждой передачи. Все новые пункты NOT_RUN; не ослаблять P0 passwordless, KT, PQ, E2EE и действующие acceptance gates.

| ID | Приоритет | Следующее инженерное действие | Статус |
|---|---|---|---|
| NET-01 | P0 | Общий transport-neutral ingress/outbox, один ciphertext/ID, MLS epochs/trust, дедупликация и сверка server cursor. | NOT_RUN |
| NET-02 | P0 | Связать проверку ключа собеседника в Rust с BLE на Android, передавать кадры при минимальном ATT MTU, затем подключить зашифрованную очередь и подписанное подтверждение получателя. Проверить автоматический обмен на Android/iOS в физических испытаниях. | NOT_RUN |
| NET-03 | P0 | Wi-Fi Direct на Android, Apple P2P Wi-Fi/Wi-Fi Aware при поддержке, BLE fallback; автоматическое использование повторных встреч. | NOT_RUN |
| NET-04 | P0 | Транзитивная DTN A⇝B через 0, 1, 2 или больше согласившихся relay; автоматический store–carry–forward одного MLS ciphertext/ID без ключей у посредников, bounded routing, TTL/epoch policy, ACK по независимому маршруту; NET-T03/NET-T07 на нескольких независимых устройствах. | NOT_RUN |
| NET-05 | P0 | Фоновое обнаружение, передача и приём без действий пользователя после первоначальных разрешений; screen-lock, OS lifecycle, key-store-safe spool. | NOT_RUN |
| NET-06 | P0 | Adaptive Transport Manager: автоматическое переключение WSS/HTTPS, Tor/proxy, BLE, P2P Wi-Fi и DTN, возврат к здоровому разрешённому IP и восстановление очереди. | NOT_RUN |
| NET-07 | P0 | Встроенный Tor/runtime и bridges obfs4, Snowflake, WebTunnel; оценка meek и актуальных альтернатив, автоматический fallback, проверка профилей блокировки, platform feasibility. | NOT_RUN |
| NET-08 | P0 | Автоматический authenticated end-to-end ACK, отдельный от ACK транспорта/relay; честные статусы, retries без дублей. | NOT_RUN |
| NET-09 | P0 | NET-T01–NET-T16, реальные устройства и E2E/chaos/negative/performance evidence; интегрировать в verify/приёмку до release. | NOT_RUN |
| NET-10 | P2 | Зашифрованные SMS — только отложенное исследование/резерв; исключить из P0 и автоматического fallback, не допускать скрытых расходов. | NOT_RUN |
| NET-11 | P0 | Автономный первый контакт без предыдущего диалога/ключей/доступного сервера: проверяемый discovery, контактные запросы и KeyPackage/Welcome через DTN, безопасные локальные identity до регистрации, одноразовые пакеты, согласие/trust/KT, NET-T09–NET-T12. | NOT_RUN |
| NET-12 | P0 | Anti-impersonation: канонический username→постоянный AccountId→проверяемый корень→owner-signed device roster, proof of possession, Key Transparency/independent witnesses, pin/QR, Unicode UTS #39, recovery/revoke и общий Rust trust gate для IP/DTN; NET-T13–NET-T16. | NOT_RUN |

Порядок: сразу и параллельно с существующими P0 проверить BLE/Wi-Fi/Tor PoC, фоновые ограничения и интеграцию trust/epoch; затем общий ingress/scheduler, прямую локальную доставку и DTN, автоматизацию/ACK, переключение и комплексную приёмку. Обязательные P0 не переносятся в P1/P2 из-за сложности. Отсутствие физического маршрута или разрешения ОС — честный BLOCKED/ожидание связи, не fake PASS. SMS не блокирует P0. Изменения касаются требований, не подтверждают реализацию и не разрешают deployment.

## Следующие проверки после цикла 4 декабря

Для NET-02 следующий этап — привязать найденного соседа к уже доверенному устройству перед передачей шифротекста. Диагностический сигнал Android доступен любому устройству рядом. Допуск к передаче должен проверять идентичность, актуальность состава чата и точный конверт из локальной очереди. Испытание двух физических телефонов с отключёнными сетями и подтверждением приёма остаётся открытым. [Испытания Android](reports/evidence/android-nearby-capabilities.md)

Для NET-T13 проверена регистрация по каноническому имени. Следующий сценарий — повторная выдача имени при наличии старого приглашения в локальной очереди. При повторе исходный адресат должен остаться привязан к прежнему AccountId. [Границы проверки](reports/evidence/integration-20261203/account-usernames.md)

1. V3-14. Продолжить обновление каталога с доказательством перехода на новую контрольную точку. Проверить обе стороны и KeyPackage/Welcome при изменении состава. Тот же сценарий требуется в PWA.
2. NET-08. Проверить подпись получателя для устройств, добавленных после начала переписки, и подтверждение по другому маршруту DTN. Измерить расход энергии и трафик на телефоне с подтверждениями при одинаковой нагрузке. Квалификация нативных личных чатов с двумя исходными устройствами приведена в [журнале](reports/evidence/integration-20261203/net08-device-ack.txt).
3. V3-07/12. Квалифицировать системные хранилища и выбор файлов на целевых ОС, проверить безопасный перенос разрешённой истории в действующий чат. Для чтения копии после потери телефона уже проверен отдельный ключ. Для устройства, подключённого более пяти минут назад, требуется свежее подтверждение допуска к конкретному чату.
4. PQ-03/06. Для гибридного профиля с Ed25519 остаются версия протокола допуска, 48-байтовая ссылка KeyPackage, межпровайдерная совместимость и измерения полного стека. При испытанном темпе шифротекст с ML-DSA-44 превысил пропускную способность GPRS. [Сырые измерения](reports/evidence/pq-link-20261204/README.md)

## Приоритет интеграционного кандидата от 3 декабря

1. Подключить получение пары доказательств каталога к Flutter и PWA. Нативный клиент уже проверяет локальную эпоху перед записью. В этой точке требуется применять проверку точного конверта, привязки аккаунтов и свежести независимых наблюдений. Использовать проверенную в библиотеке привязку диалога к аккаунтам при открытии существующих чатов и проверять наборы KeyPackage при изменении состава. При отсутствии подтверждённой привязки сохранить очередь и показать действие для продолжения. Проверять каждый путь фактической отправки, включая повтор после отключения сети.
2. Проверить выдачу и отзыв на нескольких устройствах, смену эпохи и повторное подключение при оборванной передаче. Открытые проверки звука Android и нативных хранилищ вынесены в реестр испытаний.
3. Для нового кандидата нужны независимый аудит и квалификация профилей на физических устройствах. [Проверки рабочего цикла](reports/evidence/integration-20261203/checks.json)

## Очередь P0 с 2 декабря 2026 года

Вход с passkey, безопасная системная разблокировка, повторный вход с сохранённым ключом и восстановление доступа входят в P0. Условия выпуска V1–V3 и требования Standard, High и Maximum действуют одновременно с [дополнением владельца](docs/P0_PASSWORDLESS_CONTINUATION_RU.md).

1. Проверять совместно сервер WebAuthn, браузерный профиль и повторный вход нативного клиента в сохранённую базу. При сбросе пароля сохранять действующую идентичность устройства и отзывать старые сеансы.
2. Завершить приёмку нативных церемоний passkey с реальными провайдерами, ассоциации RP с подписанными приложениями и испытания смены биометрии, PIN, срока сеанса и переустановки на Android и iPhone. Проверить Windows и Linux отдельно для каждого профиля безопасности.
3. Завершить проверяемый перенос истории, восстановление из разрешённой зашифрованной копии и отзыв MLS-устройств с обновлением эпох. Привязка участников группы к проверенному аккаунту и независимым свидетельствам Key Transparency остаётся обязательной.
4. Продолжить сетевые и платформенные испытания и оставшуюся очередь после проверки зависимостей. [Отчёт рабочего цикла](reports/PRODUCT_HANDOFF_RU.md)

В c202c34 срок действия свидетельства повторно проверяется после проверки обоих реестров в той же транзакции. Следующий шаг V3-14 — подключить парное доказательство реестров к штатной отправке обоих клиентов, включая превышение срока свидетельства между постановкой в очередь и повторной передачей. После этого проверить с независимыми свидетелями подмену одного из реестров и возобновление после получения свежего checkpoint. Для V3-12 остаётся отдельный перенос разрешённой истории на чистое устройство с ключом восстановления. [Матрица](reports/V3_ACCEPTANCE_MATRIX.csv)

Source brief remains immutable. Implementation work used `codex/securemesh-build`, which is retained. At the user's explicit request on 2026-11-18, `main` was created from that branch for synchronization with the private repository https://github.com/Misha1302/SecureMesh. Runtime resources remain local; no deployment.

1. M0: pin available SDK, API, PostgreSQL migrations, isolated Compose, health, Make/CI.
2. M1: real OpenMLS independent processes, Welcome, add/remove/rekey, encrypted durable state, restart, replay and pinned identity rejection. Probe Flutter/native/WASM tooling.
3. M2: Argon2id accounts, local email verification, rotating sessions, device identity/trust.
4. M3: transactional opaque message/outbox, idempotence/digest conflicts, bounded sync/cursors, encrypted client outbox, WSS/protobuf and HTTPS fallback. Exercise crashes before claiming reliability.
5. Run specified 2G profiles with raw measurements; preserve all original gates (200 each direction, three seeds).
6. M4–M6 only after foundations: groups/public spaces, media, native UX, calls.
7. M7–M8: security/restore tests, deployment templates, truthful local handoff. No deployment.

Every verified increment gets a commit. `make verify` must fail if required acceptance gates remain incomplete. Unsupported or unrun checks remain NOT_RUN/BLOCKED, never PASS.


## Модернизация от 27 ноября

Приоритеты, зависимости и критерии выпуска перечислены в [ТЗ](docs/SECUREMESH_MODERNIZATION_TZ.md). Текущий результат и оставшиеся работы — в [статусе](docs/SECUREMESH_MODERNIZATION_STATUS.md).
## P0 — постквантовая готовность и криптографическая адаптивность (2026-12-03)

Приоритет владельца: **P0, обязательный блок безопасности до production**. Статус всех новых пунктов: NOT_RUN (требования, не реализация). Не откладывать исследование до завершения остальных фич; выполнять совместно с устранением RustSec и Key Transparency. Существующий E2EE и все исходные security/2G/acceptance gates сохраняются. MLS остаётся основой; не изобретать собственную криптографию и не заменять рабочий E2EE экспериментальным кодом.

Угроза: harvest now, decrypt later; будущие квантовые атаки на X25519/Ed25519, новые классические методы криптоанализа и компрометация отдельных алгоритмов. Не предполагать, что ИИ уже умеет практически взламывать AES или стандартизированный PQC. Исходный baseline при постановке задачи: OpenMLS 0.9.2, MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519. IETF draft-ietf-mls-pq-ciphersuites-08 (18.11.2026) — активный проект, не окончательный RFC; проверять актуальные стандарт, registry, API, upstream поддержку и зависимости перед выбором реализации.

| ID | Приоритет | Требование и проверяемый результат | Статус |
|---|---|---|---|
| PQ-01 | P0 | Threat model и inventory всех криптографических границ (MLS/HPKE, подписи устройств и Key Transparency, TLS, local storage, recovery, media/calls). Сопоставить конфиденциальность записанного трафика, активную аутентификацию и компрометацию endpoint; ADR с альтернативами, актуальными RFC/FIPS/draft и совместимостью реальных OpenMLS provider/storage. | NOT_RUN |
| PQ-02 | P0 | Crypto agility: versioned allowlist и политика минимального security profile, криптографически аутентифицированные suite/version/capabilities и bindings идентичности/членства/контекста чата. Любые unsupported/malformed/mixed-policy suites и попытки downgrade/replay/rollback fail-closed. Реальные два клиента и malicious server tests. | NOT_RUN |
| PQ-03 | P0 | Гибридный MLS KEM: оценить стандартизованный/поддерживаемый ML-KEM-768 + X25519, альтернативы с ML-KEM-1024 и более сильным симметричным профилем AES-256-GCM/соответствующим hash по выбранному MLS suite. Только совместимые vetted upstream реализации и стандартизованный combiner; никаких самодельных гибридов. KAT/interoperability, подписанный KeyPackage/Welcome, add/remove/update/rekey, FS/PCS, persistence, invalid ciphertext/key tests. Документировать точный профиль и ограничения. | NOT_RUN |
| PQ-04 | P0 | Постквантовая аутентификация: оценить ML-DSA или стандартизованные hybrid signatures; защищать bindings account/device, directory/Key Transparency, MLS credentials и все управляющие сообщения. Гибридный KEM с классическими подписями даёт только целевую PQ-конфиденциальность против пассивной HNDL-атаки, не полную PQ-аутентификацию. Проверить подмену, revoked devices, forged/mismatched credentials, split-view и алгоритмическую миграцию. | NOT_RUN |
| PQ-05 | P0 | Безопасная миграция и crypto diversity: не менять suite существующей MLS-группы на месте; использовать поддерживаемую стандартом reinitialization или новую аутентифицированную группу с точным составом, привязкой старого/нового чата и сериализацией перехода. Проверить offline/old clients, race, lost ACK, replay, restart, revocation, queued ciphertext, idempotence; исключить silent downgrade, reuse ключей/nonce и утечку истории. Не обещать ретроактивную защиту ранее перехваченных сообщений. При отсутствии поддержки — BLOCKED, без неявного fallback. План смены/отзыва алгоритмов при новом криптоанализе. | NOT_RUN |
| PQ-06 | P0 | Сравнить реальный baseline и candidate на одинаковых сборках/оборудовании: байты KeyPackage/Welcome/Commit, CPU/RAM/energy, latency/throughput, startup, group/device scaling, quota/DoS; неизменные GPRS p95 <=15s (20 kbit/s, RTT1.5s, loss3%, seeds7/19/41, 200 в каждом направлении), severe eventual no loss/duplicates и отдельные combined fault gates. Увеличение лимитов только по измерениям и с bounded resource/negative tests. | NOT_RUN |
| PQ-07 | P0 | Независимый crypto/mobile/infra audit выбранного профиля и миграции, воспроизводимые сборки/версии/SBOM, отсутствие release-blocking advisories, raw positive/negative/interoperability/performance evidence. Перед production обязательны все предыдущие критерии и отдельное разрешение владельца; до этого PRODUCTION_APPROVED=false. Не заявлять абсолютную или полную PQ-защиту без доказательств. | NOT_RUN |

Порядок исполнения: PQ-01 и PQ-02 начать сейчас параллельно с dependency remediation и KT; PQ-03/PQ-04 после проверки upstream и точных стандартов, PQ-05 до rollout, PQ-06 на каждом кандидатном профиле, PQ-07 до production. Если совместимый стандарт/provider не готов, документировать точный блокер и продолжать независимую работу; не отключать текущие security checks. Клиенту показывать только понятные security/profile changes, не перекладывать выбор алгоритмов на обычного пользователя.

PQ-01–PQ-07 и NET-T01–NET-T16 включены в рабочую матрицу V3. Для PASS проверяются ревизия, сборка, условия испытания, команды и контрольные суммы артефактов. Следующий шаг PQ — испытание гибридной группы на двух клиентах с повторным открытием хранилища и замером трафика. [Решение по криптографическим границам](docs/ADR/012-pq-boundaries.md)

Нормативные ориентиры: [RFC 9420 (MLS)](https://www.rfc-editor.org/rfc/rfc9420.html), [IETF MLS PQ cipher suites](https://datatracker.ietf.org/doc/draft-ietf-mls-pq-ciphersuites/), [NIST FIPS 203 (ML-KEM)](https://doi.org/10.6028/NIST.FIPS.203), [NIST FIPS 204 (ML-DSA)](https://doi.org/10.6028/NIST.FIPS.204). Перепроверять revisions и advisories при реализации.


## Checkpoint / next execution order

Verified components and known failures are in STATUS.md and reports. No M0–M8 milestone is declared fully complete.

- [x] Immutable brief integrity; safe local branch; real API/PG health/migrations.
- [x] OpenMLS/SQLCipher process spike and Linux Dart/FRB test.
- [x] Core auth/device possession/refresh and durable text/cursor/epoch tests.
- [x] GPRS and severe steady baselines: 200 each direction, three seeds each.
- [x] Native Linux build/launch, real two-GUI messaging, offline kill/reopen, body RU/EN/themes, layout tests.
- [x] Execute security scans and record failures; raw evidence preserved.
- [ ] Remediate four RustSec findings through compatible upstream/provider/storage versions; no suppressions/custom primitives.
- [x] Consented initial-DM directory/KeyPackage/Welcome, signed manual device activation, native signup/trust/DM UX and real Linux GUI recovery tests.
- [x] Native WSS-first reconnect/HTTPS fallback with real Dart fault and concurrent session tests.
- [x] Encrypted interrupted-sign-in journal, same-key crash/lost-reply continuation, strict challenge bindings and actual GUI prepared/cached/expired resume with persistent RU/EN feedback. This does not complete device/history recovery or earlier registration/email interruption.
- [ ] Complete QR camera, multi-device MLS leaf enrollment/rekey, history transfer/recovery and trust transparency.
- [ ] Full native 2G regressions and mixed blackout/crash/half-open/DB/media fault schedule; all remaining P0.
- [ ] M4 groups/public channels/moderation, M5 all media, M6 calls/full native UX/platforms.
- [ ] M7 complete security/resource/load/backup/retention/supply-chain matrix; independent audit remains future external gate.
- [ ] M8 full local delivery candidate and approved future-deployment documentation; current handoff is a partial checkpoint.

Continue from existing code, not a new skeleton. make verify must remain nonzero while RustSec or required acceptance rows are red. Current source checkpoint is recorded in reports/FINAL_HANDOFF_RU.md; git rev-parse HEAD is authoritative for the checkout.

## V2 execution — starting at dae7259 (2026-11-18)

Working branch: codex/securemesh-v2; original V1/V2 requirements stay immutable. Preserve existing implementation and tests. Source updates are not deployment; PRODUCTION_APPROVED=false.

1. S0 dependency audit: inspect current upstream constraints and actual bundled SQLCipher version; compatible dependency updates only, no ignores. Re-run crypto/persistence and RustSec; retain failures (AT-023, SEC-V2-08).
2. S0/S1 account/device boundary: pending sessions cannot access private delivery; signed, expiring, single-use enrollment with existing trusted device, owner/key binding and client verification. Test replay, substitution, race, revoked approver, cross-account and independent client keys (V2-01/02; V2-03/07 remain incomplete until MLS enrollment/rekey).
3. S0 directory: authenticated signed one-use KeyPackage publication/leasing and routed Welcome with client pin verification, bounded quotas and transaction tests. Stage MLS membership commits until durable acceptance; preserve epoch conflict behavior (AT-007/040).
4. S0 native transport: one bounded WSS protobuf connection, HTTPS fallback, timeouts/backoff and recovery with the same durable outbox/cursor. Exercise the actual Dart implementation against real API/MLS stores (AT-016).
5. S0 native registration: connect account verification/login and device states to Flutter; no seed-only registration; honest partial chat availability. Preserve 320dp/RU/EN/theme behavior.
   Current UI and encrypted draft resume are connected and tested. Identity+journal precede login; session precedes account fetch; profile+journal deletion commit together. Real process kills and GUI prepared/cached/expired cases pass. Remaining S0 edges: registration/email interruption before journal creation and explicit refresh lost-reply/crash qualification.
6. S0/S1 network: warm GPRS/severe regressions and mixed blackout/lost-ACK/SIGKILL/half-open/DB interruptions, then media competition when real media exists (V2-08). Never promote partial coverage to PASS.
7. S1 history transfer/recovery: independent user recovery secret, encrypted eligible-history snapshots, integrity/freshness/TTL exclusions; no live MLS secrets in archives. Test wrong-key/rollback and lost-all-devices trust reset (V2-04/05/06/09).
8. Only after foundations: S2 DM/groups/public modes and ACL; S3 real E2EE media/capture/calls/push; S4 platform/load/restore/release provenance; S5 optional features. Missing stages retain NOT_RUN.

Each completed component gets executed positive/negative tests, evidence, a meaningful commit and current STATUS/TEST_RESULTS/V2 matrix. Cloud billing, unavailable upstream fixes or platform runners do not justify bypassing gates; continue independent local S0 work. Exact continuation commands will be recorded at the checkpoint.

V2 current component checkpoint: signed pending-device enrollment/activation, persistent issuance quota (sixth migration), consented one-use KeyPackage/Welcome API, native registration/DM UI, WSS/HTTPS faults and session concurrency are implemented and exercised. True GUI offline/SIGKILL/reopen and current 60-second/1000-event recovery pass. NativeDelivery shares production code with the network driver. Both SDK-close attempts that leaked CLOSE_WAIT remain FAIL; explicit detached TLS socket ownership now passes all six final trials on 4b003dd (2400 IDs, normal process exit, matching source/binary provenance). GPRS p95 4.672/4.928/4.742s; severe eventual with no latency SLA. Actual make-demo DM launch is fixed/tested in fffe534.

Latest broad aggregate: make verify exits2, 24/27 groups pass, three mandatory red groups (RustSec and both acceptance matrices). Subsequent focused tests cover the final challenge guard and localized recovery feedback; no second full aggregate is claimed. Current hosted Pub OSV positive-control scan and 55 retained license texts do not clear the four RustSec findings or complete supply-chain review.

Current source: 1c08659 adds the tested journal and challenge binding, 5cbdb01 fixes language changes without clearing entered credentials. Independent UI verdict ship covers only its scored Linux correction. Read reports/ONBOARDING_RESUME_REPORT.md for exact scope and retained failures.

Next order: compatible upstream dependency/provider/storage remediation; remaining pre-journal and refresh lost-reply/crash edges; complete combined 2G blackout/lost-ACK/SIGKILL/half-open/DB/media schedule; then MLS multi-device leaf/rekey/history transfer/recovery and remaining S2–S4 features. No stage is complete, no production approval, no public deployment. Continue from reports/FINAL_HANDOFF_RU.md and the exact working matrices; do not recreate completed modules.

Product integration follow-up: execute the remaining device, dependency and delivery qualifications in [the quality backlog](docs/quality/IMPROVEMENT_BACKLOG.md).

Endpoint profiles are being qualified incrementally. Next gates cover native-device backup/restore, key invalidation and crash-safe migration before enabling stricter modes. [Decision and sequence](docs/quality/profiles/ADR-001.md)

## Очередь инженерной приёмки

| Приоритет | Ответственный компонент и следующая проверка | Условие закрытия |
|---|---|---|
| P0, V3-14 | Автоматизировать получение свежих доказательств, интегрировать остальные клиенты и проверку KeyPackage/Welcome. В Linux для явно привязанного профиля проверка выполняется при каждой записи в WSS и HTTPS. | При просроченном свидетельстве отправка приостанавливается. Свежий проверенный реестр позволяет безопасно продолжить. |
| P0, AT-023 / V3-36 | Каталог ключей. Привязать прошедшую проверки сборку witness к SBOM и подписанному кандидату. [Сверка с upstream](docs/quality/profiles/AKD_DEPENDENCY_RU.md). | Привязка результата к lockfile, toolchain и подписанному кандидату, затем независимое review. |
| P0, V2-04/05, V3-12 | Восстановление. Перенос раннего текста между доверенными профилями проверен. Реализовать восстановление после утраты исходного устройства по пользовательскому секрету и проверить прерывание, повторы и вложения. | На исходном endpoint сохранена идентичность, получатель читает только разрешённую историю, ключи будущих эпох независимы. [Сценарии A–F](docs/quality/RECOVERY_LIFECYCLE_RU.md) |
| P0, SEC-01–22 | Платформенная квалификация. Выполнить физический прогон backup, video и lock на подписанном артефакте. | Сохранены подписанный SHA, модель устройства, версия ОС, ограниченные результаты и независимое заключение. [Протокол](docs/quality/profiles/QUALIFICATION_RUNBOOK_RU.md) |
| P0, V3-40 | UX. Сравнить отправку ответа, поиск, возврат к исходной реплике, фокус и доступность на целевых клиентах. | Полный маршрут пройден при согласованных viewport, языке и вводе; зафиксированы измерения с участниками. [Референсы и визуальные свидетельства](docs/MODERNIZATION_REFERENCE_RU.md) |
