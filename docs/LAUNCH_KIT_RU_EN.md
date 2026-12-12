# NoData — launch copy and review kit / материалы для review

**DRAFT • NOT FOR PUBLICATION • 11 December 2026**

`PUBLIC_LAUNCH_READY=false`; `PRODUCTION_APPROVED=false`.
This kit describes a development candidate. It is not a store submission, legal
opinion, privacy policy, audited security claim or announcement of availability.
The product facts remain in [product status](../site/product-status.json),
[platform release instructions](PLATFORM_RELEASE_RU.md), the
[working V3 register](../reports/V3_ACCEPTANCE_MATRIX.csv) and
[release dossier](../reports/mass-launch/20261211/BASELINE.md).
Historical status text and downloaded alpha packages do not describe the current
integration candidate automatically. Resolve that mismatch before publication.

## Short value copy — two positioning variants

**A · повседневное удобство**

NoData — личные сообщения без лишних действий. Мы создаём понятный мессенджер,
который сохраняет очередь, когда связь пропадает, и помогает продолжить разговор
после подключения. Сейчас NoData проходит испытания; публичный выпуск ещё не готов.

**A · everyday use**

NoData is being built to make private conversations simple. Keep a message queued
when your connection drops and continue the conversation when it returns.
NoData is in testing; the public release is not ready yet.

**B · слабая связь и приватность**

Разговор не должен заканчиваться вместе с хорошим интернетом. В NoData мы проверяем
зашифрованную переписку и сохранность очереди на медленной и прерывающейся связи.
Это цель и результаты отдельных испытаний, а не обещание доставки в любой сети.

**B · weak connections and privacy**

A conversation should survive a weak connection. We are testing NoData's encrypted
messaging and persistent queue under slow and interrupted connectivity.
These are scoped tests, not a promise of delivery on every network.

Review choice: A for first-time onboarding; B for an engineering/test-program page.
Neither variant claims a qualified shipping feature or invites sensitive use.
No competitive superiority, universal anonymity or guaranteed censorship bypass.

## Store copy — review draft, RU

**Название:** NoData Messenger

**Короткое описание:** Личные сообщения. Разработка и испытания на слабой связи.

**Описание:**

NoData — мессенджер в разработке с привычными личными диалогами и вниманием к
медленному интернету. Мы проверяем, как зашифрованные сообщения сохраняются в
очереди, переживают разрывы соединения и поступают собеседнику после восстановления
связи.

В лабораторных сборках испытаны личные сообщения, доверие устройств и локальное
зашифрованное хранение. Отдельные испытания Android и Linux не заменяют приёмку
всех платформ. Группы, медиа, звонки, доставка в фоне и автономная mesh-связь имеют
собственные незавершённые проверки.

Это не готовый массовый релиз. Независимые аудиты и полная квалификация подписанных
сборок ещё не завершены. Не используйте тестовые сборки для чувствительной
переписки. Сведения о доступной версии, её ограничениях и способе установки должны
сопровождать каждый распространяемый пакет.

Вход в аккаунт не даёт новому устройству доступ к прежней зашифрованной истории.
Для допуска устройства и восстановления истории нужны отдельные проверяемые
действия и доступные средства восстановления.

**Черновик release notes:** Подготовка кандидата к квалификации. Перечень изменений,
версия, подпись и ограничения будут привязаны к конкретному пакету до передачи
reviewer. Этот текст не описывает обновление опубликованной iPhone alpha.

## Store copy — review draft, EN

**Name:** NoData Messenger

**Short description:** Private messaging in development, tested on weak connections.

**Description:**

NoData is a messenger in development, with familiar private conversations and a
focus on slow internet connections. We test how encrypted messages stay queued,
survive connection interruptions and reach the other participant after connectivity
returns.

Laboratory builds have exercised private messaging, device trust and encrypted
local storage. Separate Android and Linux trials do not qualify every platform.
Groups, media, calls, background delivery and offline mesh communication each have
outstanding acceptance work.

This is not a public release. Independent audits and full qualification of signed
packages are incomplete. Do not use test builds for sensitive conversations.
Every distributed package needs version-specific installation instructions and
limitations.

Signing into an account does not give a new device access to earlier encrypted
history. Device approval and history recovery require separate verified steps and
available recovery material.

**Draft release notes:** Candidate qualification work. Changes, version, signature
and limitations must be bound to the exact package before reviewer distribution.
This copy does not describe an update to the published iPhone alpha.

**Store submission fields still requiring real inputs:** qualified package/version;
verified publisher identity and store account; privacy/support/security URLs;
app-specific data and retention disclosures; age/content declarations; actual
permission screens; jurisdiction/export review; original candidate screenshots;
reviewer installation and synthetic account instructions. No fake URL, account,
release date or compliance answer is supplied here. Store-specific field lengths
and policies must be checked at actual submission time.

## 45-second demo script — record only after the actual run

Use two synthetic accounts and a visibly named candidate build. Do not use personal
contacts, private messages, notification content or account secrets. The following
is a filming script, not a claim that the footage exists.

| Time | Actual action / image | RU voice or caption | EN voice or caption |
|---|---|---|---|
| 0–5 s | Show candidate label and two running clients | «NoData: тестовая сборка. Проверяем разговор при разрыве связи.» | “NoData test build. A conversation through a connection interruption.” |
| 5–12 s | Open an already verified test conversation on both clients | «Это два заранее проверенных тестовых устройства.» | “These two test devices are already verified.” |
| 12–20 s | Disable the sender's IP connection in the isolated lab; type one message | «Связи нет. Сообщение остаётся в очереди.» | “The connection is down. The message stays queued.” |
| 20–29 s | Close and reopen the sender with the documented safe test method; show the same queued message | «Открываем приложение снова и проверяем очередь.» | “Reopen the app and check the queue.” |
| 29–38 s | Restore IP; wait for actual receiver plaintext and retained single message ID | «После подключения проверяем сообщение у собеседника и отсутствие дублей.» | “Reconnect, then check delivery at the other device without duplicates.” |
| 38–45 s | End card showing actual build, platforms, network and report link | «Лабораторный пример. Физические платформы и независимый аудит ещё требуют проверки.» | “A laboratory example. Physical-platform qualification and independent audits remain open.” |

Do not speed up a delay without an on-screen elapsed-time label. Do not substitute
“server accepted” for receiver delivery or “read.” If the run fails, keep the failure
as evidence and fix the issue before producing the demonstration. Do not stage a
BLE/DTN demonstration using the IP route. A future mesh video needs its own physical
transport evidence, independent devices and disclosure of remaining limitations.

## Telegram post — unsent draft

Делаем NoData — мессенджер с понятными диалогами и вниманием к плохой связи.

Сейчас проверяем зашифрованную переписку, сохранность очереди и восстановление после
разрыва соединения. В отчётах разделяем лабораторные испытания, эмуляторы и реальные
телефоны: успешная сборка ещё не означает готовность приложения.

До массового выпуска остаются приёмка платформ, проверка автономной доставки и
независимые аудиты. Поэтому пока не обещаем «работает без интернета везде» или
«невзламываемую защиту» и не зовём переносить чувствительную переписку.

Следующий публичный материал — демонстрация конкретной сборки с условиями теста и
ссылкой на результаты. Дата выпуска пока не объявлена.

Editorial hold: add a real reviewed demo/report link only when available. Do not
post this draft or imply a test program/support commitment exists without its owner.

## FAQ / ответы для пользователей

**Можно ли уже пользоваться каждый день? / Is it ready for everyday use?**

RU: Массовый выпуск не готов. Исторические alpha и лабораторные кандидаты имеют
разные функции и ограничения; выбирайте только явно указанную тестовую сборку.
EN: The public release is not ready. Historical alpha packages and laboratory
candidates have different features and limits. Use only an explicitly identified
test package.

**Что значит «зашифрованный чат»? / What does an encrypted chat mean here?**

RU: Личный чат использует MLS на клиентах; сервер принимает зашифрованные сообщения.
Это не скрывает автоматически метаданные и не защищает открытый экран или
скомпрометированное устройство. Полная независимая квалификация ещё открыта.
EN: Private chats use MLS on the clients; the server receives encrypted messages.
That does not automatically hide metadata or protect an unlocked screen or a
compromised device. Full independent qualification is still open.

**Что видит сервер? / What can the server see?**

RU: Он обслуживает аккаунты, устройства, маршрутизацию и публичный контент. Личные
сообщения и вложения передаются в зашифрованном виде. Публичные каналы не надо
считать личным E2EE-чатом. Состав метаданных, сроки хранения и внешние получатели
должны быть раскрыты для фактической конфигурации сервиса до запуска.
EN: It handles accounts, devices, routing and public content. Private messages and
attachments are transferred encrypted. Public channels are not private E2EE chats.
Metadata, retention and external recipients must be disclosed for the actual
service configuration before launch.

**Можно ли восстановить историю через email? / Can email restore my history?**

RU: Восстановление входа не равно восстановлению ключей истории. Нужен разрешённый
перенос от доверенного устройства или поддерживаемая зашифрованная копия с отдельным
секретом. Проверенный сценарий чтения копии не означает восстановление всех функций.
EN: Recovering account access does not recover history keys. You need an authorized
transfer from a trusted device or a supported encrypted backup with a separate
secret. A verified backup-reading scenario does not restore every application feature.

**Сообщения доходят совсем без интернета? / Does it work with no internet at all?**

RU: Без доступного маршрута сообщение должно ждать в локальной очереди. BLE/Wi-Fi и
передача через посредников требуют совместимых устройств, разрешений и реальных
встреч. Полная физическая mesh-приёмка не завершена; гарантировать доставку нельзя.
EN: Without an available route, a message must remain queued locally. BLE/Wi-Fi and
relay delivery need compatible devices, permissions and actual encounters. Full
physical mesh qualification is incomplete; delivery cannot be guaranteed.

**Что доказано на 2G? / What has been shown on 2G?**

RU: В отдельных лабораторных прогонах измерена доставка на заданных профилях GPRS и
severe. У каждого результата есть сборка, условия и ограничения. Это не испытание
всех операторов, физических телефонов или текущего выпуска.
EN: Separate laboratory trials measured delivery under specified GPRS and severe
profiles. Each result has a build, conditions and limits. They do not test every
carrier, physical phone or the current release.

**Будет ли всё приходить при закрытом приложении? / What about background delivery?**

RU: Это отдельная приёмка с ограничениями ОС, блокировкой экрана и энергосбережением.
Успех в открытом приложении не доказывает фоновую доставку.
EN: Background delivery has separate acceptance tests for OS restrictions, screen
lock and power saving. Success while the app is open does not prove background delivery.

**ECC уже взломана? / Has ECC been broken?**

RU: Этот проект не представляет доказательств такого общего утверждения. Сообщение
о конкретной атаке нужно проверять по первоисточнику, модели угроз и затронутым
параметрам. Не используем слухи о взломе других мессенджеров для рекламы.
EN: This project does not provide evidence for that blanket claim. A specific
attack must be assessed against its primary source, threat model and affected
parameters. Rumors about other messengers are not a marketing claim.

**NoData уже постквантово защищён? / Is NoData already post-quantum secure?**

RU: Нет квалифицированного сквозного обещания для выпуска. Испытания отдельных
гибридных KEM и подписей не доказывают защиту входа, доверия устройств, обновлений,
восстановления и всех клиентов. PQC-first остаётся обязательным незакрытым gate.
EN: There is no qualified end-to-end release claim. Individual hybrid-KEM and
signature tests do not establish protection for sign-in, device trust, updates,
recovery and every client. PQC-first remains a mandatory open gate.

**Был независимый аудит? / Has there been an independent audit?**

RU: Завершённый независимый аудит точного кандидата не представлен. Внутренние тесты
и review кода не подменяют его. Не публикуем значок «аудировано» без проверяемого
отчёта, области аудита, списка исправлений и повторных проверок.
EN: A completed independent audit of the exact candidate has not been supplied.
Internal tests and code review do not replace it. No “audited” badge should appear
without a verifiable scope, report, remediation and retesting.

**Как удалить аккаунт? / How do I delete my account?**

RU: В текущем коде документирована операция удаления тестового аккаунта при
включённой серверной настройке Development. Это не доказательство готовой публичной
процедуры удаления, сроков очистки резервных копий или выполнения юридических норм.
EN: The current code documents test-account deletion behind a Development server
setting. That does not establish a public deletion workflow, backup-erasure timing
or legal compliance.

**Как сообщить об ошибке? / How do I report a problem?**

RU: Подготовьте версию, платформу, время, действия и обезличенный результат. Не
прикладывайте ключи, пароль, токены, базу профиля или личную переписку. Для обычных
ошибок в существующем руководстве указан GitHub Issues; доступность приёма и
публичную видимость нужно проверить перед запуском. Канал безопасного раскрытия
уязвимостей и ответственный пока требуют назначения.
EN: Include the version, platform, time, steps and a redacted result. Do not attach
keys, passwords, tokens, profile databases or private conversations. The existing
guide points routine bugs to GitHub Issues; intake access and public visibility need
verification before launch. A private vulnerability-reporting channel and owner
still need to be assigned.

## Claims ledger — scope, sources and review

These are copy claims, not acceptance IDs. No row constitutes release approval.
Review date: 2026-12-11. Reviewer: drafting agent, internal source review only.
Expiry: before any publication, any candidate change or a new relevant advisory,
whichever occurs first. A human/product and security reviewer are still unassigned.

| Surface / proposed claim | Measurable scope and source | Limitation / decision |
|---|---|---|
| Landing/store: development messenger with persistent encrypted queue | [Durable recovery evidence](../reports/evidence/integration-20261204/guarded-delivery.md), [AT register](../reports/ACCEPTANCE_MATRIX.csv); historical native candidates | Keep “in development / tested”; do not imply all-platform release acceptance. |
| PR/demo/FAQ: laboratory GPRS delivery | [Android report](../reports/evidence/v3-android-native-netem.md): APK source 186dd81, harness 0d66ccf, Android 15 emulator, three GPRS seeds, 1,200 unique messages total, worst p95 5.045 s | Same-process dual profiles; not physical radio, UI or current release. Do not mix with different-build severe metrics. |
| FAQ: private content vs public server data | [Protocol](PROTOCOL.md), [private attachments](PRIVATE_ATTACHMENTS_RU.md), [threat model](THREAT_MODEL.md), [V3 register](../reports/V3_ACCEPTANCE_MATRIX.csv) | Metadata and endpoint risks remain; publication requires actual deployed data-flow inventory. |
| FAQ/store: account access does not restore old history | [Recovery lifecycle](quality/RECOVERY_LIFECYCLE_RU.md), [native recovery](NATIVE_ACCOUNT_RECOVERY.md), V3-08/12 | Reading a backup is narrower than complete account/chat recovery. |
| Store/download: current platform availability | [Platform instructions](PLATFORM_RELEASE_RU.md), [historical site status](../site/product-status.json) | iPhone alpha is unsigned and needs Apple signing/provisioning; Windows CI is not physical qualification; no all-platform availability claim. |
| FAQ: no completed independent release qualification | [SEC matrix](quality/profiles/RELEASE_MATRIX.json), V3-37, PQ-07, NET-T24 | Internal review does not satisfy independent audit. |
| FAQ/PR: mesh, PQC and background scope | [V3 requirements](v3/PRODUCT_REQUIREMENTS_RU.md), [PQ boundaries](ADR/012-pq-boundaries.md), [working V3 register](../reports/V3_ACCEPTANCE_MATRIX.csv) | Keep open/not qualified; do not imply guaranteed offline delivery or quantum-safe release. |
| Competitor comparison | No supported comparative benchmark or security finding supplied | No superiority claim; no claim that Telegram/Signal is broken. |

## Screenshots and review instructions

Existing [Android image](../site/android-chat.png), [Linux image](../site/linux-chat.png)
and [welcome image](../site/welcome.png) are historical references. Their mere
presence does not bind them to the new signed candidate. They are **not approved
store assets** for this release. Use the actual candidate to capture:

1. First launch and simple signup using a synthetic account.
2. Inbox with readable unread/draft state; no technical overlay in the product UI.
3. Verified private conversation and a queued/retried message.
4. Attachment preview and actual receiver rendering.
5. Device approval/revoke state with no QR secret visible.
6. Privacy/settings and account-deletion flow when genuinely available.

Retain source revision, package hash, OS/device, viewport/language/theme and actions
with each capture. Capture Android/iPhone and Windows/Linux separately; do not crop
one platform to suggest another. No borrowed screenshots, synthetic reviews or
“before/after” images presented as runtime evidence. A reviewer package must include
installation, trust setup and cleanup instructions for its exact signed build.

## External actions and safe continuation

| Actual gap | Concrete next action / owner | What can continue locally |
|---|---|---|
| No qualified signed four-platform candidate | Release owner supplies authorized signing identities and appropriate Apple/macOS and physical-device access; bind packages to version and SHA | Build unsigned/test candidates, run emulators/CI, record gaps separately. |
| No independent candidate audit reports | Owner commissions crypto/protocol, endpoint and infrastructure/DTN scope; auditor records findings and retest against exact artifacts | Prepare inventory, threat models, negative tests and reproducible evidence. |
| No complete publisher/privacy/support metadata | Owner identifies publishing entity, target markets, responsible support/security contacts and retention decisions; qualified legal review addresses those actual markets | Complete data-flow inventory and draft plain-language disclosures from it. |
| Public account deletion not qualified | Product/backend owner qualifies real account deletion, session revocation and disclosed retention/backup behavior | Exercise Development deletion and negative tests with synthetic accounts. |
| Store access and reviewer distribution not established | Owner provides authorized store roles and distribution method; release engineer checks current policies and submits only after gates | Prepare field copy, original captures, signing inventory and reviewer instructions. |
| Support promises have no assigned operator | Owner names triage/on-call responsibilities and private security channel; set response targets only after coverage exists | Use a local intake template: version/hash, platform, timestamp, sanitized steps, expected/observed result, consented diagnostics. |
| No approved public launch/audience plan | Owner approves concrete candidate and staged audience after audit/qualification; assign rollback operator and stopping criteria | Prepare a small invited synthetic-data usability session, then limited qualified pilot; no ads or unsolicited invitations. |

Audience sequence after gates: observed onboarding with invited testers → limited
qualified pilot with consent and incident intake → broader distribution after
reviewing delivery failures, crashes and support capacity → paid acquisition only
with explicit budget/authorization. Aggregate activation/delivery/retention metrics
need a documented privacy design; do not infer consent to tracking from this plan.

Publication handoff: reconcile historical website copy with the exact distributed
build; replace draft metadata with verified fields; link real audit/limitations;
review every claim above; verify download signatures and screenshot identity;
then obtain actual publication authority. No content in this file has been posted.
