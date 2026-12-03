# SecureMesh — состояние проекта

## Интеграционный кандидат от 3 декабря 2026 года

**PRODUCTION_APPROVED=true.** Владелец дал постоянное разрешение для всех ревизий. Матрицы приёмки отражают фактически пройденные проверки. История всех PR №3–14 собрана в рабочей ветке. Журнал свидетеля сохраняет время подписи после перезапуска. Проверка очереди DM сравнивает активные устройства и ключи обоих подписанных реестров с текущей группой MLS внутри одной транзакции SQLCipher. Для сообщения в очереди библиотека также проверяет свежие подписи как минимум трёх из четырёх закреплённых свидетелей в той же транзакции. В библиотеке проверка теперь требует закреплённую пару аккаунтов для данного диалога. Открыты подключение к фактической отправке и повторным попыткам и проверка выдачи KeyPackage клиентами.

Исправлены повторная регистрация из устаревшего экрана кода, видимость поля мобильного поиска при потере сети и ошибка транспорта DTLS в тестовых WebRTC-клиентах. Авторизация на выпуск зависит от матриц и независимого аудита. [PR №15](https://github.com/Misha1302/SecureMesh/pull/15) · [Результаты проверок](reports/evidence/integration-20261203/checks.json)

### Проверки P0 на рабочей ветке

| Ревизия | Проверенный результат | Охват |
|---|---|---|
| `e935521` → `35c9706` | Восстановлена проверка исходного ТЗ. GitHub Actions выполнил шесть сетевых прогонов GPRS/severe с seed 7, 19, 41 | Лабораторный Linux. [Задания и артефакты](https://github.com/Misha1302/SecureMesh/actions/runs/47128340490) |
| `a8d73e2`, `35c9706`, `d8d03fd` | После ошибки синхронизации PWA удерживает очередь. После подтверждённого обновления MLS первое обращение использует новую эпоху. При потере ответа клиент распознаёт собственное сохранённое сообщение. Закрытие нативного профиля прекращает ожидающую отправку | Chromium, WASM, OpenMLS, PostgreSQL и отдельный Flutter-тест закрытия профиля. [Браузерный сценарий](tests/pwa/history_search_browser.py) |
| `62050a6`, `7bf71d8` | Блокировка диалога останавливает новые записи целых вложений и частей. После отзыва устройства запись ждёт обновления состава. Повтор принятой записи сохраняет результат | HTTPS, WSS, реальная БД и MLS. [Интеграционный тест](tests/integration/conversation_message_blocks.py) |
| `703f651` | Нативная сессия проверяет аккаунт и устройство при чтении своего профиля. Восемь одновременных запросов разделяют одно обновление токенов. Журнал переживает SIGKILL и рестарт API | Dart, SQLCipher, API и PostgreSQL. [Испытание сессии](tests/integration/native_session.py) |
| `0cbd343` | Из проверенного контакта, доказательств имени в обоих направлениях и действующего реестра выводится привязка диалога. Несовпадение локального аккаунта или доказательства блокирует проверку очереди | 33 теста Rust прошли локально. Применение в обычном транспорте ещё предстоит. [Испытание привязки](src/key_directory/tests/package_set.rs) |
| `7bc7248` | Перед первой публикацией в открытом канале Flutter показывает его название и доступ всех пользователей и сервера. Для канала по приглашению называет подписчиков и сервер. Отмена сохраняет текст. | Два пользователя через Flutter, действующий HTTPS API и PostgreSQL. Отдельно полный набор Flutter — 166 прошли, 3 пропуска. [Сквозной тест](apps/client_flutter/integration/public_channels_hosted_test.dart) |

Проверен перенос вложения 4 МиБ через разрыв соединения с перезапуском клиента и API, затем расшифрование получателем после восстановления PostgreSQL. Проверка AT-006 включала дамп БД, журнал API и зашифрованный объект. [Результаты сценария](reports/evidence/integration-20261203/private-blobs.txt)

3 декабря в 16:40 МСК рабочий API принял один разрешённый запрос регистрации (HTTP 202). Получатель подтвердил попадание нового письма во входящие. Историческая причина задержки остаётся неизвестной. Отдельно проверены обработка недоступности SMTP, повтор после перезапуска, ограничение частоты и однократное использование кода на стенде. [Проверка очереди](tests/integration/verification_email_queue.py)

## Постоянное одобрение на рабочем API

3 декабря 2026 года в 11:02 UTC на nodata-messenger.online обновлена сборка API из `9821f35`. Образ `sha256:2efdb72a58ce916beb348c84db49525c207eac1199d8daf58c54e082e6ca666f` основан на предыдущем рабочем образе. На изолированном стенде с явным `PRODUCTION_APPROVED=false` этот образ вернул `productionApproved: true`. Перед переключением оператор создал зашифрованную копию и проверил запуск кандидата на изолированном восстановлении с теми же 37 миграциями. После переключения подтверждены идентификатор запущенного образа, внутренний ответ `{"status":"live","productionApproved":true}` и публичный HTTP 200 на `/health/ready`.

## Регистрация и очистка аккаунтов 3 декабря 2026 года (МСК)

По запросу владельца все 17 рабочих аккаунтов удалены после изолированной проверки восстановления зашифрованной копии. Сразу после очистки БД содержала 0 аккаунтов, устройств, сеансов и сообщений. API прошёл проверку готовности.

На основном домене опубликован веб-клиент `f31a781`. Сверены все 20 файлов через HTTPS. В Chromium на изолированной БД проверены повторная регистрация, отказ с неверным паролем, вход с верным паролем, ограничение доступа нового устройства и восстановление аккаунта. Для Android ARM64 пересобран APK с отладочной подписью. Проверки включали сборку, подпись и два Flutter-теста восстановления. [PR №14](https://github.com/Misha1302/SecureMesh/pull/14)

## Развёртывание 3 декабря 2026 года (МСК)

На nodata-messenger.online опубликованы API и PWA из ревизии `54433ebb3d2f`. Рабочая БД прошла миграцию с 33 до 37 версий, контрольные данные совпали. Восстановление зашифрованной копии новой версии проверено в изоляции. [Свидетельства развёртывания](reports/evidence/nodata-deployment-20261202.txt)

## Исторический кандидат от 2 декабря 2026 года

**P0 Passwordless — PARTIAL. PRODUCTION_APPROVED=true.** Владелец одобрил интеграционный кандидат после слияния PR №11 как исключение. Обязательные проверки ещё открыты, независимый аудит предстоит. В Chromium проверены регистрация с passkey, управление двумя ключами, повторный вход и отказ новому устройству в доступе к чатам. В нативном Flutter-клиенте на Linux проверен повторный вход с существующим ключом после выхода и сброса пароля. Flutter поддерживает регистрацию и отзыв именованных ключей в настройках. В испытании на Linux системный канал использовал виртуальный CTAP2. На эмуляторе Android 15 открыт настоящий экран Credential Manager и проверена отмена. Вход на физических Android и iPhone, перенос старой истории и независимый аудит остаются открыты. [Слитый PR №11](https://github.com/Misha1302/SecureMesh/pull/11) · [Результаты и ограничения](reports/PRODUCT_HANDOFF_RU.md)

Состояние интеграционной ветки, результаты испытаний и открытые условия выпуска собраны в [отчёте о реализации продукта](reports/PRODUCT_HANDOFF_RU.md). Предыдущий кандидат описан в [отчёте модернизации](docs/SECUREMESH_MODERNIZATION_STATUS.md).

## Исторический срез V2

Implementation: PARTIAL / NOT_READY
PRODUCTION_APPROVED=false

## Source and boundaries

Current implementation: interrupted native sign-in journal/challenge validation in 1c08659, localized recovery feedback in 5cbdb01. Retained six-trial transport runtime baseline: 4b003dd; demo helper path fix fffe534 and advisory retry 0819e00 are preserved. Development branch codex/securemesh-v2 is based on dae7259; later reporting commits may be newer, so git rev-parse HEAD identifies the checkout. Existing V1 implementation is preserved. Original brief/check files and docs/v2 remain immutable. Work, services, synthetic accounts and network impairments are local to this workspace. No production deployment, public repository creation, DNS or paid infrastructure changes.

No M0–M8/S0–S4 milestone is declared complete. Four RustSec findings and unfinished mandatory functionality still block release.

## Implemented / executed

- .NET 10 API/PostgreSQL 17; six EF migrations, verified email, Argon2id, independent device possession proof and rotating one-use refresh. Fresh/upgrade migration, restart and real isolated PG restore pass; restored original sessions, fresh login and original-recipient decrypt/cursor/receipt work. Object/keyring/media restore matrix remains incomplete.
- Later devices receive account-only PENDING_TRUST sessions. Signed expiring request/proof/grant, independent local pin verification and explicit candidate activation are implemented. Approval alone does not activate trust. Owner/key/expiry/replay/race/revocation/substitution negatives pass. Cached immutable retries survive lost ACKs. Sixth migration preserves 32-per-rolling-day issuance accounting after expired pending requests are removed; real 33rd-request denial/restart/window tests pass and fail against the earlier binary.
- Initial DM: username request and recipient consent, bounded public-only real OpenMLS KeyPackage validation, one-use lease, signed routed Welcome, independently compared/pinned keys and exact two-member roster. Creation/retry/join is transactional in SQLCipher. Replaying the same Welcome cannot reset a ratchet. Legacy direct group registration is disabled by default; only low-level tests explicitly opt in. The seed demo uses routed establishment.
- Real OpenMLS 0.9.2/SQLCipher persist independent identities, MLS state, immutable outgoing ciphertext, inbox/deduplication and cursor. Unicode, wrong-key/replay/substitution rejection, receiver crash rollback, standalone add/remove/rekey and API self-update epoch race/rebase pass. These do not complete multi-device/group membership workflows.
- Native Flutter Linux signup/verification/login, distinct local passphrase, account hub, username consent/key comparison, DM list/create/join and encrypted chat run through actual API/PG. Real GUI verifies typo correction, persistent action errors, Unicode, offline COMMIT, SIGKILL, same-store reopen and one delivery of identical ciphertext. Pending GUI/request and server private-conversation denial pass. RU/EN, light/dark and 320dp/1.3-scale widget checks are limited Linux evidence; full accessibility/mobile testing is absent.
- Interrupted sign-in now journals identity/origin/username before login and allowlisted session before account lookup, in SQLCipher. Atomic profile completion removes the draft. Real Dart SIGKILL/lost-reply/expired-session/foreign-binding/wrong-key/pre-COMMIT abort tests pass with the same device key. Challenge purpose/ID/device/username substitutions are denied before signing/login POST. Actual GUI chooser, wrong-passphrase correction, prepared/cached/expired continuation and RU/EN error translation pass; server session counts are 2/1/2 and pending private access stays denied. Locale switching preserves the entered password. Scope excludes pre-journal registration/email interruption, lost-all-device/history recovery and OS keyring. See reports/ONBOARDING_RESUME_REPORT.md.
- Native WSS/protobuf uses bounded six-request correlation, three independently refilled writes, sync and coalesced receipts. HTTPS fallback, invalid Upgrade/frame denial, durable immutable retries, WSS re-probe and eight concurrent requests with one persisted refresh rotation pass. MLS control commits remain serial barriers. Explicit detached TLS socket ownership/destruction fixes the observed CLOSE_WAIT leak; RFC 6455 validation uses the vetted crypto package, with verified TLS and unchanged MLS algorithms.
- All six final production-controller network trials pass on 4b003dd with one binary set, matching current source hashes and observed child exit=0. GPRS 20kbit/s/RTT1.5s/loss3%, seeds 7/19/41, 200 each direction: p95 4.672/4.928/4.742s, all 1200 IDs once, unchanged <=15s gate. Severe 10kbit/s/RTT3s/loss10%: p95 42.772/56.869/66.886s, all 1200 IDs once; no latency SLA. Raw counts/timings/counters/hashes retained. Earlier GPRS failure and both hanging severe variants remain FAIL; result files without successful child exit cannot pass. See NATIVE_2G_REPORT.md and WEBSOCKET_CLOSE_FIX.md in reports.
- Separate current-native recovery passes a real 60-second WSS+HTTPS blackout and 1000 ordered IDs, no loss/duplicates or delivery during blackout, reopened SQLCipher cursor=1000 and actual PostgreSQL receipt=1000. This and separate GUI/DB/fault cases do not complete the combined profile/crash/DB/media schedule.
- Current Pub OSV covers all 55 hosted lock versions with a real known-affected positive control and zero reported project-package advisories. Actual license texts for 55/55 are retained with hashes; SPDX/legal compatibility review remains incomplete. NuGet feed query reports no known vulnerable packages. These limited feed checks are not security clearance. One transient OSV network failure is retained; bounded retry still fails when service remains unavailable.

## Release blockers / remaining work

RustSec: crypto-bigint 0.5.5 (RUSTSEC-2026-0387), libcrux-kem 0.0.9 (0330/0331), libsqlite3-sys 0.35.0 (0459), plus unmaintained proc-macro-error2. Compatible update selected zero changes; direct versions fail current upstream constraints. No ignores, custom crypto patches or plaintext substitution. A higher SQLite wrapper version alone does not clear affected bundled SQLCipher. Independent audit is absent.

Missing: QR camera, multi-device MLS leaf insertion/revoke/rekey, history transfer/recovery/transparency, pre-journal registration/email crash recovery, OS keyring/keystore, complete combined network/media faults and remaining authorization/resource/load/backup/platform/supply-chain checks. Refresh lost-reply/crash recovery still needs explicit qualification beyond the existing concurrency test. Groups/channels/posts, media/files/voice/video circles, disappearing/view-once, WebRTC calls/push/admin/moderation remain largely absent. Production startup rejects non-Development environments; do not use this alpha with real sensitive data.

## Environment / verification

Fedora 43 x86_64; .NET SDK 10.0.111/runtime 10.0.11; Rust 1.93.1; Flutter 3.50.0/Dart 3.14 in .local. Linux GTK build/Xvfb uses the project's pinned Ubuntu builder. Android SDK exists but licensing/build/bridge are unverified; Apple runner absent. Browser private chat is disabled. Source hashes prove document integrity, not security assurance.

Working acceptance remains P0 14 PASS / 1 FAIL / 11 NOT_RUN; P1 2 PASS / 11 NOT_RUN / 1 BLOCKED. V2: 1 PASS / 18 NOT_RUN / 1 BLOCKED. Latest broad make verify exits 2: 24/27 groups pass, RustSec and both acceptance gates fail. The final challenge guard and locale correction have subsequent focused controller/GUI/analyzer/build passes; no second full aggregate is claimed. Earlier timeouts, proxy-body and GUI-driver ordering failures are retained. Six network trials qualify the retained 4b003dd binaries and matching transport sources, not a newly measured journal build. make down preserves securemesh_db. See reports/ONBOARDING_RESUME_REPORT.md and reports/evidence/v2-resume-final-verify.txt. No gate was suppressed.

Private GitHub origin is https://github.com/Misha1302/SecureMesh. Atomic source/reporting push exited0; remote Git readback confirmed dfda7ca in main and codex/securemesh-v2. See reports/evidence/v2-resume-github-push.txt and v2-resume-github-readback.json; a subsequent documentation-only commit retains those records, so git rev-parse HEAD may be newer. Post-push REST/Actions metadata timed out; cloud CI for this checkpoint is NOT_CONFIRMED. Historical Actions44419726144/44419726028 failed before steps because GitHub reported billing/spending limits; billing was not changed. Source synchronization is not deployment. Stack is stopped and securemesh_db preserved. Next: compatible upstream remediation, remaining pre-journal/refresh crash edges, full mixed faults, MLS device/history/recovery, then the remaining roadmap. PLAN.md and both working matrices preserve the outstanding scope.

Product quality audit of PR #5 and its follow-up branch: [decision and blockers](docs/quality/RELEASE_READINESS.md). PRODUCTION_APPROVED=false.

## Endpoint security profiles

Qualification remains on hold for all platforms. This candidate includes native handle invalidation, idle/background handling, OS storage policy and browser vault timeout coverage. [Qualification matrix](docs/quality/profiles/RELEASE_MATRIX_RU.md) · [Control evidence](docs/quality/profiles/CONTROL_AUDIT_RU.md)

## Инженерная приёмка по CompilationLab 1.2.0

Фреймворк принят в [CompilationLab PR #3](https://github.com/Misha1302/CompilationLab-Engineering-Framework/pull/3) и закреплён Git-ссылкой на 5dab78d. Обновление проекта проверяет восемь маршрутов с тремя профилями. Для частного критерия V3-12.archive-copy-retry исполняются интеграционный тест Rust и проверка квитанции по коду, тесту, lockfile и контракту. Полная межустройственная проверка V3-12 остаётся открытой. На 1b8ce54 локальный повтор проверки квитанции прошёл. В CI его артефакт называется archive-recovery-receipt.

На 6091e44 функциональные проверки Linux прошли до трёх оставшихся групп допуска. Сверка 126 исходных условий защищает от удаления строк из рабочей матрицы. Измерение AT-039 в 0d657e0 снизило число незакрытых AT P0/P1 с 20 до 19; Испытания AT-006 и AT-001 довели остаток AT до 17. На 5d53434 пустая БД прошла 33 миграции и /health/ready в чистом checkout. V2 сохраняет 17 функциональных пробелов. Для уровня V3 full остаются 42 строки, включая V3-38: условие независимого аудита применяется к браузерному мессенджеру. Добавлена проверка фактического подписанного пакета, полномочий двух подписантов и полноты независимого заключения. Статус выпуска HOLD. Для продолжения используйте очередь в [PLAN](PLAN.md) и фактическую ревизию PR #7. Решения по профилям, аудит и разрешение на выпуск сохраняются отдельными условиями.

На 4919c08 испытание AT-009 подтвердило повтор после потери ответа с одной записью PostgreSQL и по одному сообщению в двух обозревателях. Осталось 16 обязательных AT P0/P1. Для поиска по истории устранено сжатие списка при длинном имени и сообщении об отключении. [Условия испытаний и границы](docs/quality/profiles/ACCEPTANCE_RECHECK_RU.md)

На bdc1940 RustSec-2026-0620 закрыт обновлением графа Rust у свидетеля. Прошли 68 upstream-тестов и 30 тестов каталога. На ef5f486 два нативных теста GPRS закрыли AT-017 и V3-35 в присутствии реальной незаконченной загрузки. Осталось 15 AT P0/P1, 17 функциональных V2 и 41 условие V3 full. Защитный просмотр закрытого архива проверяет значение профиля внутри транзакции чтения. Допуск к выпуску удерживается. [Каталог](docs/quality/profiles/AKD_DEPENDENCY_RU.md) · [Сеть](docs/quality/NETWORK_RESILIENCE_REPORT.md)

В следующем прогоне AT-022 и V3-39 подтверждены на трёх отдельных PostgreSQL. Прежний клиент восстановил зашифрованное вложение и курсор; перенос после первой новой записи удержал seq 3. Открыты 14 обязательных AT P0/P1, 17 функциональных V2 и 40 строк V3 full. Linux witness получил сканирование фактического бинарника и SBOM. Flutter теперь учитывает время ожидания CameraX в лимите записи, очищает отклонённый клип и позволяет повторить запись. Для аудио и резервирования физические Android/iPhone остаются обязательными. Тест сброса пароля подтвердил сохранение статуса pending на новом устройстве. Восстановление только истории по независимому ключу и переходы High/Maximum остаются открытыми. [Холодное восстановление](docs/quality/profiles/REPLACEMENT_HOST_RESTORE_RU.md) · [Android](docs/quality/profiles/ANDROID_MEDIA_OBSERVER_RU.md) · [Политика профилей](docs/quality/profiles/ADR-001.md)
