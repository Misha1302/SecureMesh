## Пейзаж на всей странице, 15 декабря 2026

При добавлении разделов проверять переходы фоновых иллюстраций, положение заголовков под меню и ширину страницы при открытых инструкциях. [Отчёт](reports/SITE_PANORAMA_20261215_RU.md).

## Единая страница SecureMesh, 15 декабря 2026

При обновлении выпуска сверить единый блок установки, адрес QR, размеры файлов, старые ссылки и раскрытие вложенных инструкций. [Отчёт](reports/SITE_SCROLL_20261215_RU.md).

## Внутренние страницы сайта, 15 декабря 2026

При смене версии перепроверить ссылки на пакеты и QR, сверить команды установки на главной и в руководстве. [Отчёт](reports/SITE_PAGES_20261215_RU.md).

## Публикация клиентов 2005 — 2026-12-15

Следующий отдельный этап — согласованное обновление API и обработчиков почты и проверка доставки на разрешённый адрес. Предыдущий выпуск 2003.1 сохранён. [Сводка проверки](reports/ALPHA_2005_PUBLICATION_RU.md).

## Очередь писем и повторы, сборка 2005 — 2026-12-15

Для выпуска согласованно обновить API и обработчики почты, проверить статус домена в рабочей команде Resend и получить тестовое письмо на разрешённый адрес. Проверить длительную нагрузку с реальными квотами на отдельном стенде. [Проверки и ограничения](reports/EMAIL_QUEUE_20261215_RU.md).

## UX регистрации и первого диалога, кандидат 2004 — 2026-12-14

До замены публичной сборки проверить отправителя и события очереди почты, подтверждение в реальном почтовом ящике, доступность через TalkBack и обновление с заполненным профилем. Повторить основные задания с участниками. [Программа и ограничения проверки](reports/UX_AUDIT_20261214_RU.md).

## Публикация страницы установки — 2026-12-14

До следующего выпуска разобрать шесть прежних сбоев общей проверки main, подтвердить вложения и звонки на физических устройствах. [Детали и порядок обновления установщиков](reports/SITE_PUBLICATION_20261214_RU.md). `PRODUCTION_APPROVED=false`.

## После публикации alpha 2003.1 — 2026-12-14

Проверить обновление заполненного профиля на физических устройствах и запуск AppImage с FUSE. До независимых аудитов и полной проверки кандидата сохранять `PRODUCTION_APPROVED=false`. [Результаты и ограничения](reports/ALPHA_2003_DOWNLOADS_RU.md).

## После обновления интерфейса Android — 2026-12-14

- Передать владельцу тестовую сборку 2003 и [результаты проверок](reports/ANDROID_UX_20261214_RU.md). Провести наблюдение с новыми пользователями на двух физических устройствах. Проверить, находят ли они создание чата, запрос, сверку ключей и перенос истории без подсказок разработчика.
- Проверить TalkBack, появление клавиатуры на компактном экране, ухудшение связи при регистрации и обновление заполненного профиля. Подтвердить поведение на других платформах отдельно. Полная проверка кандидата и независимые аудиты остаются обязательными. `PRODUCTION_APPROVED=false`.

## После доработки UX — 2026-12-13

- Первый диалог, вход, возврат к профилю, заявка на подключение и остановка отправки обновлены. Сценарии и границы проверок приведены в [отчёте](reports/UX_FOLLOWUP_20261213_RU.md).
- Дальше провести первый диалог и замену устройства на двух физических телефонах. Проверить передачу истории, истечение заявки, повторную сверку ключей и доступность с экранным диктором. Для V3-10 требуется отдельная квалификация подписанного QR и SAS.
- На одном зафиксированном кандидате выполнить полный `make verify`, сетевые испытания, смену состава групп, установку и откат подписанных сборок. Независимые аудиты, PQ и платформенная приёмка остаются открытыми. `PRODUCTION_APPROVED=false`.

## Текущая очередь — 2026-12-11

- Проверки API-образа на `1f08f6f` завершены: обновление 42→43 миграций и повторный запуск прежнего бинарника прошли. Новые миграции потребуют отдельного прогона.
- Подтверждения вступления, активация группы, текст в эпохе 1 и реальная передача через Dart TLS/WSS проверены. Отдельная проверка личных сообщений сохранена. Дефекты часов и собственного pin исправлены с RED/GREEN и интеграционной проверкой.
- Начальная публикация корня аккаунта реализована как native intent и атомарная запись AKD с исторической квитанцией. Следующий шаг — API, durable outbox, generation fence и защита от оставшегося дочернего publisher-процесса. Публикация не заменяет независимую проверку корня и свежести состава.
- Android с объединённой библиотекой собран: общий профиль Rust/Dart и сценарий личного чата на установленном APK прошли. Объединить исходники и квитанции, повторить общие Linux-регрессии. Отказы без KT-доказательств не считать положительной квалификацией групп или физических устройств.
- Завершить жалобы на публичные комментарии, очередь владельца и неизменяемые решения. Проверить квоты, логический срок 30 дней и фоновую очистку. Приватный контент, роли глобального администратора и MFA в этот срез не входят.
- После Android-прогона выполнить полный `make verify`. Затем зафиксировать артефакты для всех шести сетевых испытаний. Исходный GPRS seed 19 FAIL и отсутствие seed 41 на том кандидате не заменять удачным тихим повтором.
- Передача custody под проверкой доверия и writer lock испытана. Маршрутизация DTN, физические ретрансляторы, допуск через KT и общие лимиты копий остаются отдельными задачами.
- Все четыре native-платформы, групповой rekey, полный UX, PQ и независимые аудиты обязательны. `PRODUCTION_APPROVED=false`.

## Mass launch execution — 2026-12-11

Active worktree: `.local/mass-launch` under the original repository; branch `mass-launch/integration-20261211`, baseline `d5f89787b63055036c0d47c3ddf757e8188b5f89`. Current owner instructions supersede the historical standing-approval clause: `PRODUCTION_APPROVED=false`.

1. Preserve original dirty tree; inventory PR DAG, existing requirements and honest failing completion gates (done).
2. Bootstrap isolated Compose `sm_mass_launch_20261211`, no production access; bootstrap/demo/smoke executed successfully; full verify completed with six failed groups; retain raw evidence and fix actionable failures.
3. Implement MLS-encrypted message reactions with durable queue, authenticated actor, reorder/restart checks and native controls (core: quality agent; Flutter/integration: root).
4. Extend canonical private profile release gate with mandatory PQ/NET evidence and adversarial tests (security agent).
5. Release dossier and RU/EN launch drafts prepared, false flags retained. Reactions and author-device text edit/delete integrated; core/PQ95 + UI33 + real API and GPRS action-restart integration passed. Runtime profile guard and journal controls integrated; full verification recorded; installed Linux/Android action journeys and actual defects are being resolved.
6. Continue remaining mandatory groups/multidevice/DTN/platform/operations work according to verified gaps; physical devices, external audits and owner launch authorization remain separate gates.

# SecureMesh — execution plan

## Следующий проверяемый срез P0

- V3-13 / NET-04. Проверить доставку подтверждённого отзыва и порядка Commit по независимым маршрутам. На 0b2dd0f проверены ранний и запоздалый подписанный Remove, конкурирующее обновление эпохи и открытие ранее созданного SQLCipher-профиля. На 297133a испытан SIGKILL отправителя после принятия Add до записи подтверждения. При потере связи одна копия Commit или квитанция ретранслятора не доказывают, какой переход принят при конкуренции. Нужны проверяемое свидетельство, защита от устаревших сведений и физический тест через посредника.

- V3-12. Перед продлением разрешения на выдачу истории получить независимое подтверждение актуального доверия устройству. Вариант `f41d890` в исследовательской ветке прошёл проверку с честным каталогом. При повторной выдаче старого свидетельства каталогом устройство может ещё не знать об отзыве. Действующий срок разрешения сохранён.

- V3-13. Передавать подписанное намерение владельца отозвать устройство между его доверенными устройствами. Локальное автоматическое исключение использует намерение, записанное на устройстве до DELETE и подтверждённое ответом сервера или последующим состоянием отзыва. Проверен собеседник с сохранённым точным допуском Add, получивший Commit после отзыва. Для собеседника без такого допуска по-прежнему требуется независимо проверяемое основание. [Автоматическое исключение](reports/evidence/integration-20261204/automatic-recovery-remove.txt)
- V3-14 / NET-12. Согласовать доказательство актуального доверия для Add из профиля с закреплённым KT. Нативный HTTPS-клиент удерживает Welcome такого Add до появления проверки перехода. Проверка уже наблюдённого отзыва в профиле Standard выполняется перед передачей тела запроса под транзакцией SQLCipher. [Испытание передачи состава](reports/evidence/integration-20261204/roster-native-enqueue.txt)
- NET-12. После локальной проверки однозначной привязки устройств испытать отзыв и смену идентичности через подписанный реестр, KT и независимые свидетели при отключённой сети и восстановлении связи. [Срез native/PWA](reports/evidence/browser-device-key-ownership.md)
- NET-02 / NET-T05. Для Nearby в профиле с закреплённым KT требуется проверка актуального состава по свидетельствам. Пока её нет, нативный профиль удерживает как диагностический обмен, так и передачу сообщений. [Проверка локального допуска](reports/evidence/integration-20261204/nearby-native-owner.txt)
- NET-T01/08. Связать проверку собеседника из выбранного диалога с обменом BLE. Передавать через общую очередь только допустимый для текущей эпохи MLS-конверт. Проверить блокировку, отзыв, потерю ACK, перезапуск, повтор через IP и две физические платформы.
- PQ-06/12. Привязать несколько логических ID к одной атомарной записи ratchet, с независимой дедупликацией, TTL и подтверждениями. Перед межпровайдерским испытанием сверить несовместимые номера наборов из закреплённой версии OpenMLS и IETF draft-08. [ADR 012](docs/ADR/012-pq-boundaries.md)
- NET-T17. Испытать переход со старой установки, очистку временного видео и работу системного хранилища ключей на физическом Android и iOS. [Реестр P0 и зависимости](reports/P0_INVENTORY.json)

## P0 — автономная мультитранспортная доставка (04.12.2026)

Обязательное дополнение владельца: [V3 ТЗ, NET-01–NET-13 (NET-10 — P2) и NET-T01–NET-T24](docs/v3/PRODUCT_REQUIREMENTS_RU.md#автономная-мультитранспортная-доставка-и-устойчивость-к-блокировкам--net-решение-владельца-от-04122026). P0 — без дополнительных покупок/подписок/специальных SIM/договоров, без ручных подтверждений каждой передачи. Все новые пункты NOT_RUN; не ослаблять P0 passwordless, KT, PQ, E2EE и действующие acceptance gates.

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
| NET-09 | P0 | NET-T01–NET-T24, реальные устройства и E2E/chaos/negative/performance evidence; интегрировать в verify/приёмку до release. | NOT_RUN |
| NET-10 | P2 | Зашифрованные SMS — только отложенное исследование/резерв; исключить из P0 и автоматического fallback, не допускать скрытых расходов. | NOT_RUN |
| NET-11 | P0 | Автономный первый контакт без предыдущего диалога/ключей/доступного сервера: проверяемый discovery, контактные запросы и KeyPackage/Welcome через DTN, безопасные локальные identity до регистрации, одноразовые пакеты, согласие/trust/KT, NET-T09–NET-T12. | NOT_RUN |
| NET-12 | P0 | Anti-impersonation: канонический username→постоянный AccountId→проверяемый корень→owner-signed device roster, proof of possession, Key Transparency/independent witnesses, pin/QR, Unicode UTS #39, recovery/revoke и общий Rust trust gate для IP/DTN; NET-T13–NET-T16. | NOT_RUN |
| NET-13 | P0 | Defense in depth: endpoint/vault, secure updates и SBOM, metadata privacy, hostile mesh/Sybil и bounded ingress, root recovery/offline revoke/KT witnesses, model checking/fuzzing, private web qualification и независимый аудит; NET-T17–NET-T24. | NOT_RUN |

Порядок: сразу и параллельно с существующими P0 проверить BLE/Wi-Fi/Tor PoC, фоновые ограничения и интеграцию trust/epoch; затем общий ingress/scheduler, прямую локальную доставку и DTN, автоматизацию/ACK, переключение и комплексную приёмку. Обязательные P0 не переносятся в P1/P2 из-за сложности. Отсутствие физического маршрута или разрешения ОС — честный BLOCKED/ожидание связи, не fake PASS. SMS не блокирует P0. Изменения касаются требований, не подтверждают реализацию и не разрешают deployment.

## Следующие проверки после цикла 4 декабря

Для NET-02 подключить нативный обмен текстом к радиоканалу. Rust уже проверяет обе стороны, окно очереди и текущую эпоху, сохраняет принятый текст и сверяет его с последующим серверным журналом. Подтверждённое изменение существующей блокировки применяется при получении. Далее нужны передача изменений по DTN, допуск конкретного соединения, ограниченная сборка кадров и повторная проверка в момент передачи. После этого проверить Bluetooth при выключенном IP на двух телефонах. [Испытания](reports/evidence/android-nearby-capabilities.md)

Для NET-T13 проверены регистрация по каноническому имени и сохранение адресата отложенного приглашения при повторной выдаче имени в тестовой БД. Открыты пользовательское переименование, автономные одноимённые аккаунты, различимость контактов и проверка корня. [Границы проверки](reports/evidence/integration-20261203/account-usernames.md)

1. V3-14. Продолжить обновление каталога с доказательством перехода на новую контрольную точку. Проверить обе стороны и KeyPackage/Welcome при изменении состава. Тот же сценарий требуется в PWA.
2. NET-08. Проверить подтверждение по другому маршруту DTN и измерить расход энергии и трафик на телефоне при одинаковой нагрузке. Подпись устройства, добавленного после начала переписки, проверена в нативном личном чате через HTTPS и WSS. [Журнал позднего подключения](reports/evidence/integration-20261204/net08-linked-device.txt) Подпись по идентификатору сообщения без серверного номера проверена через нативную операцию. [Прямое подтверждение](reports/evidence/integration-20261204/net08-direct-device-receipt.txt)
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

PQ-01–PQ-13 и NET-T01–NET-T24 включены в рабочую матрицу V3. Для PASS проверяются ревизия, сборка, условия испытания, команды, exit codes, контрольные суммы артефактов и соответствующие тесты; отсутствие evidence означает NOT_RUN/BLOCKED. Регистрация строк не означает, что автоматический gate уже реализован: пока проверки не пройдены, пункт остаётся NOT_RUN/BLOCKED. Не менять immutable V1/V2 briefs/checks. Следующий шаг PQ — испытание гибридной группы на двух клиентах с повторным открытием хранилища и замером трафика. [Решение по криптографическим границам](docs/ADR/012-pq-boundaries.md)

Нормативные ориентиры: [RFC 9420 (MLS)](https://www.rfc-editor.org/rfc/rfc9420.html), [IETF MLS PQ cipher suites](https://datatracker.ietf.org/doc/draft-ietf-mls-pq-ciphersuites/), [NIST FIPS 203 (ML-KEM)](https://doi.org/10.6028/NIST.FIPS.203), [NIST FIPS 204 (ML-DSA)](https://doi.org/10.6028/NIST.FIPS.204). Перепроверять revisions и advisories при реализации.


## P0 — обязательная PQC-first защита и аварийная криптографическая устойчивость (04.12.2026)

Решение владельца: проектировать SecureMesh также для сценариев неподтверждённой или внезапно обнаруженной компрометации целых криптографических семейств. Это дополнение к PQ-01–PQ-07, NET-12/13 и действующим Standard/High/Maximum, а не утверждение о состоявшемся взломе. Статус PQ-08–PQ-13 — NOT_RUN. Не менять существующие критерии и не объявлять готовность по лабораторному PoC.

**Модель и границы.** Раздельно квалифицировать (H0) пассивное накопление трафика/HNDL, (H1) активного противника, способного вычислить секреты RSA/ECC, подделывать Ed25519/ECDSA и соответствующие classical credentials, (H2) компрометацию структурированных решёток и одного или нескольких PQC-семейств, включая совместную H1+H2, (H3) серьёзный криптоанализ AEAD/hash/KDF и (H4) компрометацию корня доверия/обновлений либо endpoint. H1/H2/H3 — стрессовые допущения, не вывод из новости; отличать математическую атаку, параметры/сложность, доступность реализации и прикладную уязвимость. При H1 считать стойкими только отдельно обоснованные PQC и симметричные примитивы; при H3 не предполагать, что AES-256 либо SHA автоматически сохраняют стойкость. При компрометации всех допустимых криптографических оснований или unlocked endpoint гарантировать конфиденциальность невозможно. Режимы тестировать независимо и в применимых комбинациях.

| ID | Приоритет | Требование и проверяемый результат | Статус |
|---|---|---|---|
| PQ-08 | P0 | PQC-first как обязательный минимальный уровень всех приватных профилей: защищённое согласование ключей и аутентификация должны выдерживать H1, включая MLS credentials, identity/roster, KeyPackage/Welcome/Commit, KT witnesses, recovery, DTN control/ACK и прикладную цепочку обновления. Проверить TLS, passkeys/OS trust, HPKE history, WebRTC media и платформенные ограничения отдельно; classical-only зависимость не считать PQ-защищённой. При отсутствии квалифицированного профиля ограничить затронутую функцию, сохранить очередь, запретить silent downgrade. | NOT_RUN |
| PQ-09 | P0 | Crypto diversity: инвентарь математических зависимостей, испытание полной компрометации ECC/RSA и решёточного семейства раздельно и совместно. Оценить ML-KEM/ML-DSA, независимые hash-based SLH-DSA для критичных корней/политик, code-based HQC после стандартизации/поддержки, альтернативные допустимые AEAD/hash/KDF; только проверенные стандартные протоколы и combiner с доказанной моделью. Наличие двух алгоритмов не равно стойкости обоих и не устраняет коррелированные отказы. Зафиксировать BLOCKED, если независимый квалифицированный резерв отсутствует. | NOT_RUN |
| PQ-10 | P0 | Crypto incident response и защита от ложных advisories: evidence ledger с датой события и публикации, первичным источником, точным алгоритмом/версией/параметрами, типом атаки, независимым review и применимостью. Rumor запускает triage/моделирование/подготовку, но не неподписанный downgrade/kill switch. Проверить версионированную заранее закреплённую аварийную политику, авторизованную независимым от затронутого семейства кворумом, anti-replay/rollback/freeze, конфликт, срок, офлайн и распространение через DTN. После принятого запрета исключить новый handoff поражённым профилем. | NOT_RUN |
| PQ-11 | P0 | Emergency migration до и после компрометации: заранее закрепить PQ roots/credentials/политику обновлений; при уже сломанной классической подписи не доказывать преемственность только старым ключом, требовать сохранившийся независимый якорь или повторную проверку. Атомарно мигрировать account/device/KT/group/queue и versioned contracts, сохранить допустимые историю/контакты/черновики, исключить подмену адресата, повтор nonce/ratchet, mixed membership, downgrade и повтор старой эпохи. Проверить offline/old clients, competing migration, crash/restart, compromised former keys, потерянный ACK и DTN replicas. Не обещать защиту ранее перехваченных байтов задним числом. | NOT_RUN |
| PQ-12 | P0 | PQ performance без ослабления качества: реальные полные нативные/квалифицированные web клиенты и физические BLE/Wi-Fi/DTN испытания, неизменные GPRS/severe gates PQ-06 и все NET/SEC gates, измерить handshake, proofs, подписи, ACK, first-contact/rekey, p50/p95/p99, CPU/RAM/battery/storage, loss/retry/resume/fragmentation. Проверить bounded batching коротких логических сообщений внутри штатного MLS-конверта, индивидуальные authenticated IDs/ACK/dedup и задержку flush; кэш только свежих проверенных proofs, бинарную сериализацию и возобновление больших control пакетов. Не удалять подписи, не сокращать security параметры, не менять benchmark задним числом. | NOT_RUN |
| PQ-13 | P0 | AI-assisted cryptographic assurance: регулярная проверка первичных advisories/стандартов и разрешённый аудит собственных протоколов/кода, отдельные сценарии broken-primitive/forged-classical-signature, malicious server/relay, spoofed alerts, cross-family compromise и stale trust. KAT, interoperability, property/model/fuzz/side-channel проверки применимых границ, воспроизводимые доказательства, независимое экспертное подтверждение и regression каждого подтверждённого finding. Модель/новость не является доверенным источником криптографических решений; не передавать приватные ключи/данные пользователей внешним моделям. | NOT_RUN |

**Политика профилей и протоколов.** Standard, High, Maximum сохраняют существующие различия и удобство, но ни один приватный профиль не должен полагаться исключительно на RSA/ECC для конфиденциальности или аутентификации. Кандидаты: ML-KEM-768/1024, ML-DSA-44/65/87 по совместимым наборам MLS, AES-256-GCM либо другой квалифицированный AEAD достаточной стойкости, соответствующие KDF/hash; SLH-DSA и HQC — независимые математические направления, а не автоматически взаимозаменяемые компоненты MLS. Гибрид ML-KEM+X25519 с Ed25519 защищает от некоторых пассивных HNDL-сценариев, но недостаточен против активной H1; при совместной H1+H2 не считать такой гибрид резервом. Для подписи/комбинирования нескольких семейств зафиксировать проверяемое AND-условие или иной доказанный безопасный протокол; OR-fallback на сломанную подпись запрещён. Не конструировать собственный KEM/AEAD/подписи, не объявлять draft стандартом, не требовать произвольной комбинации примитивов, которой не поддерживает проверенная реализация. Если действующая спецификация, библиотека или платформа не позволяют сохранить требуемый security/performance, оформить конкретный blocker, продолжать независимую разработку; не выдавать классический профиль за PQC-first.

**Единый механизм реакции, не отдельные сервисы.** Использовать текущие Rust trust/admission boundary, версионированный registry/allowlist, SQLCipher, outbox, действующие KT и подписанную конфигурацию. Различать UNVERIFIED, CREDIBLE_UNCONFIRMED, CONFIRMED_APPLICABLE и NOT_APPLICABLE с основанием; уведомления и даже правдоподобный публичный advisory не могут сами изменить client policy. Срочное ограничение требует заранее установленной авторизации, проверяемой через независимые сохранившиеся якоря. Проверять авторизованные переходы при компрометации ключа подписи каталога/релиза, устойчивость к ложным срочным сообщениям, отзыв ключей и недоступность контроля во время изоляции. Режим повышенной осторожности может быть заранее утверждён для угрозы H1 и ограничивать classical-only операции независимо от наличия публичного доказательства атаки; не ослаблять его при опровержении слуха. Политика должна быть монотонной/антиrollback, не допускать произвольного массового отключения атакующим сервером. Отдельно различать уже раскрытые ранее шифротексты и будущую защиту. Не обещать мгновенную смену политики у офлайн-устройства.

**Критерии сохранения продукта.** Переиспользовать Flutter/Rust/OpenMLS/PostgreSQL/SQLCipher и единый transport-neutral ingress/outbox; не превращать PQC в новый чат/учётку/сервис. Пользователь не выбирает алгоритмы, повторная регистрация не требуется при доказанной преемственности; исключение — однократная необходимая независимая проверка после компрометации. Сохранить DTN multi-hop, BLE/Wi-Fi, Tor/proxy и автоматический выбор доступных разрешённых маршрутов, не считать внутреннюю classical crypto транспорта достаточной защитой. Учесть классические TLS/PKI, WebAuthn и подписи ОС/магазинов как отдельные зависимости; не обещать full-stack PQ при отсутствии квалификации. Действующие GPRS p95 ≤15s и severe no loss/duplicates не изменять. Сравнить измерения с лабораторным базисом и полным приложением, не подменять однопакетный опыт полной приёмкой. PQ-08–PQ-13 входят в обязательную приёмку full, PQ-07 сохраняет production audit gate, NET-10 (SMS) остаётся P2.

Источники для triage на 04.12.2026: [совместное заявление ONCD/NSA/CISA от 02.12.2026](https://www.nsa.gov/Press-Room/Press-Releases-Statements/Press-Release-View/Article/4662453/joint-statement-from-oncd-nsa-and-cisa-on-recent-advances-in-cryptographic-and/) сообщает о находках, но не называет конкретные взломанные алгоритмы и не устанавливает немедленную повсеместную угрозу; [оценка CIRG от 30.11.2026](https://cirg.org/statements/1/) рассматривает теоретические результаты по решёткам; [NIST PQC](https://csrc.nist.gov/Projects/Post-Quantum-Cryptography/Post_Quantum_Cryptography-Standardization) — FIPS 203/204/205, HQC выбран для стандартизации; [IETF MLS PQ draft-08](https://datatracker.ietf.org/doc/draft-ietf-mls-pq-ciphersuites/08/) — Internet-Draft, не готовый RFC. Перепроверять первоисточники и статусы при реализации; научное исследование/закрытое предупреждение не является доказательством практического взлома AES, RSA, ECC или ML-KEM/ML-DSA.

## Проверка ключей собеседников

Начать с модели отзыва и очереди, затем реализовать вертикальный срез на двух клиентах. Этапы, допущения и критерии приведены в [ТЗ Key Transparency](docs/KEY_TRANSPARENCY_TZ_RU.md).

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
| P0, AT-015 / V3-28 | Проверить native severe для seed 7 и 19 и повторить три seed на объединённой сборке NET-08. В каждом seed измерить контроль и кандидат последовательно на одном выделенном Linux-раннере. Для seed 41 гипотеза «малая страница sync» проверена и отклонена: 2 пары чередующихся прогонов с одинаковыми бинарниками дали p95 −27 с при разбросе ранее записанных p95 sd 31,0 с, трафик не изменился; ограничение — полоса 10 kbit/s (канал занят на 91%) и сериализация записей. [A/B и этапы](reports/evidence/integration-20261205/severe-ab-page-size/README.md) · [Где время](reports/evidence/integration-20261205/SEVERE_LATENCY.md) | Все тексты расшифрованы у получателей и сохранены по одному разу. Сопоставлены p50/p95/p99, очередь, пакеты и фоновые ресурсы. Правку размера страницы не выдавать за улучшение latency. [Протокол измерения](reports/evidence/native-severe-latency-20261204/REPEAT.md) |

## Founding admission component — 2026-12-11

Typed local consent → recipient KeyPackage offer → one actual MLS batch Add → exact Welcome join implemented in the isolated security admission branch. Next: authenticated server lease grants and atomic founding establishment/receipt binding, then separately qualified group dispatch. No two-party or same-account membership checks are relaxed. See `reports/mass-launch/20261211/GROUP_FOUNDING_ADMISSION.md`; PRODUCTION_APPROVED=false.
