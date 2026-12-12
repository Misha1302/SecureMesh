
# SecureMesh B1/B2 — фактическая база конкурентного исследования

Срез: **12 декабря 2026**. Уровни доказательности: `VENDOR_CLAIM` (заявление вендора без независимого подтверждения), `DOCUMENTED` (описано в официальной документации/спецификации, проверяемо по тексту), `AUDITED_OR_STANDARD` (независимый аудит, формальное доказательство или опубликованный стандарт).

## 0. Метод и границы

Наблюдение живого UI не проводилось: `adb` отсутствует, эмулятора и разрешённого устройства нет. Пооперационные метрики (тапы, секунды, ошибки) — `NOT_VERIFIED`; вместо них зафиксированы **документированные пути операций** из официальных руководств. Загрузки из Play — бакеты установок, не MAU; MAU, кроме вендорских заявлений, — `NO_MEASURED_DATA`.

## A. Профиль продукта (8 подпунктов)

**A1. Класс конкуренции.** Массовые: Telegram, WhatsApp, Messenger, Viber, LINE, WeChat, iMessage, Discord. Приватные/защищённые: Signal, Threema, SimpleX Chat, Session, Matrix/Element, Wire, Delta Chat. Альтернативные сети и связь при плохом интернете: Briar, Jami, Meshtastic, Reticulum (стек, не мессенджер). Discord отнесён к массовым по роли «сообщества/обсуждения» (B1, строка 118 родительского промпта `SecureMesh_Autonomous_Completion_Market_UX.md`).

**A2. Платформы.** Mobile+desktop: Telegram, WhatsApp, Signal, Element, Wire, Delta Chat, Session, Jami, SimpleX (desktop — тонкий клиент, A5), Threema (desktop 2.0 beta). Только Android: Briar (desktop — 0.6.0-beta, август 2023). Meshtastic — прошивка LoRa-узлов + Android/iOS-клиенты.

**A3. Модель E2EE и её охват.** Разрыв между продуктами — не «есть/нет E2EE», а что именно покрыто.
- Telegram: облачные чаты не E2EE, только Secret Chats, привязанные к устройству: «secret chats are not part of the Telegram cloud and can only be accessed on their devices of origin» (FAQ, стр. 1023) — `DOCUMENTED`.
- iMessage: E2EE по умолчанию; таймстемп и APNs-маршрут не шифруются; вложения сверх 4/16 КБ — в iCloud, ключ в E2EE-сообщении (Apple, «How iMessage sends and receives messages», 13.05.2022) — `DOCUMENTED`.
- Threema: E2EE также для аватаров, имён групп и списка участников (`threema.ch/en/security`) — `VENDOR_CLAIM`.
- SimpleX: direct-чаты и группы E2EE, **каналы — нет**: «Chat relays can see these messages» (`simplex.chat/docs/guide/privacy-security.html`) — `DOCUMENTED`.
- Session: группы до 100 E2EE; communities — «not as private as person-to-person messages or groups» (Session FAQ, стр. 175) — `DOCUMENTED`.
- Matrix: шифрование — состояние комнаты `m.room.encryption`, то есть свойство комнаты, а не аккаунта (Matrix Spec v1.19, Client-Server API) — `DOCUMENTED`.
- Discord: с марта 2026 E2EE у всех голосовых/видео-вызовов, кроме stage-каналов; текст без E2EE — «We have no current plans to extend E2EE to text messages» (Discord Blog, 18.05.2026) — `VENDOR_CLAIM` (аудит DAVE у Trail of Bits заявлен там же).
- Viber: «Your messages are always end-to-end encrypted» (`viber.com/en/security/`) — `VENDOR_CLAIM`; детальные страницы недоступны (403/202), охват не подтверждён.
- WhatsApp: официальные страницы отдавали HTTP 400/403 весь срез — `NOT_VERIFIED`; подтверждается лишь «end-to-end encrypted» в магазине и оценка EFF 2016 года, что используется Signal Protocol — `AUDITED_OR_STANDARD` только для протокола того периода.
- Meshtastic: AES-CTR на PSK канала, заголовок пакета не шифруется, forward secrecy нет; вендор сам пишет: «Is it as secure as Wi-Fi WPA3, HTTPS TLS 1.3, or Signal? No.» (`meshtastic.org/docs/overview/encryption/`) — `DOCUMENTED`.
- Reticulum: E2EE и forward secrecy на уровне стека (v1.6.2) — `VENDOR_CLAIM`.

**A4. Идентификаторы и метаданные.** Без идентификатора: SimpleX («no user identifiers of any kind», описание в Play) и Briar (аккаунт = ключ на устройстве). Jami: аккаунт — асимметричный ключ, e-mail/телефон не требуются (Jami FAQ, «What information is required…»). Session: Account ID + onion routing. Threema: случайный Threema ID, опциональная привязка телефона/e-mail. Telegram, WhatsApp, Viber — телефон; Signal — телефон, с 2024 usernames (Signal Blog, 20.02.2024). Delta Chat: метаданные контактов и групп не хранятся на сервере, группа целиком в E2EE-части сообщений (Delta Chat help, стр. 687–692) — `DOCUMENTED`.

**A5. Мультидевайс и восстановление.** Telegram — синхронизация через облако, Secret Chats не переносятся; вход по passkey (FAQ, стр. 1071, 1261). Signal — linked devices. Wire — до 8 устройств (`wire.com/en/security`). Threema — mobile + до двух компьютеров (desktop 2.0 beta). SimpleX — desktop только через мобильный по локальной сети: «Your profiles, contacts and messages stay on the mobile» (`linked-devices.html`). Session — mnemonic, история 14 дней, контакты 30 дней (FAQ, стр. 55). Delta Chat — backup-файл профиля. Jami — Swarm: каждое устройство хранит копию, недостижимое догоняет позже (FAQ, стр. 899–911). Briar — аккаунт только на устройстве, переноса нет.

**A6. Цена и лицензия.** Бесплатны все, кроме Threema ($7.49 в Play, 12.12.2026); подписки — Wire (business), Telegram Premium, Discord Nitro. Открытый код: Signal, SimpleX, Element/Matrix, Delta Chat, Briar, Jami, Threema (с 2020), Wire (клиенты).

**A7. Масштаб — только бакеты установок Google Play (12.12.2026).** WhatsApp 10B+, Messenger 5B+, Telegram 1B+, Viber 1B+, LINE 1B+, Discord 500M+, Signal 100M+, WeChat 100M+, Session/Threema/Wire 5M+, Element/Delta Chat/Briar/SimpleX 1M+, Jami/Meshtastic 500K+. Это установки, не активные пользователи. MAU — `NO_MEASURED_DATA`, кроме вендорских «over 1 billion active users» у Telegram (FAQ, стр. 259) и «more than 12 million people» у Threema (описание в Play) — оба `VENDOR_CLAIM`.

**A8. Версии (12.12.2026, GitHub releases/latest).** Signal-Android v8.38.4 и libsignal 0.109.3 (10.12), Signal-Desktop v8.38.0; tdesktop v7.5.3 (11.12); SimpleX v7.1.7 (07.12); Delta Chat Android v2.69.0, desktop v2.69.1; Element Web v1.12.36, Element Android v1.6.66; Briar 1.5.24 (30.10), «maintenance mode» с 09.07.2026; Session — репозитории `session-foundation/*`, старые `oxen-io/session-*` архивированы 20.03.2025; Reticulum 1.6.2. Документация Meshtastic помечена v2.8, но последний релиз прошивки — v2.7.26 (24.06.2026). iMessage: страница Published 19.12.2024, издание August 2026.

## B. Пооперационные наблюдения

Ниже — **документированные пути**, не замеры. Число действий, время, ошибки, скрытые жесты — `NOT_VERIFIED`: живого прогона не было.

**B1. Первый контакт.** Telegram: добавить по номеру/username → «Open the profile → … → Start Secret Chat» (FAQ, стр. 1113): E2EE-чат требует отдельного действия поверх обычного. SimpleX: одноразовая ссылка/QR, затем сверка security code — «the connection is secure if you and your contact have the same security code» (`privacy-security.html`); вендор сам предупреждает о риске подмены ссылки (MITM). Briar: `briar://`-ссылка либо QR с двух сторон; при неудаче через 48 часов контакт помечается «Adding contact has failed» и ссылки надо создавать заново (Manual, «Add contact at a distance»). Threema: обмен ID вручную/QR. Delta Chat: Secure-Join (сверка кода), затем Autocrypt.

**B2. Первое сообщение и ответ.** Явная offline-очередь документирована у iMessage: сообщения «queued for delivery to offline devices… stored on Apple servers for up to 30 days» (Apple, 2022). У Briar: «If your contact is offline, your message will be delivered next time you're both online» (Manual) — доставка отложенная, «прочитано» недоступно. Для Telegram/WhatsApp/Signal/Discord публичных гарантий срока хранения очереди в проверенных документах нет — `NOT_VERIFIED`.

**B3. Редактирование/реакции.** Telegram — метка «edited» с временем последней правки (FAQ, стр. 528–532). SimpleX — правка 24 часа, reply/reaction/forward по долгому нажатию, свайп влево (docs). Messenger — правка до 15 минут (Play). Discord — текст без E2EE, значит правка и реакции серверные (Blog, 18.05.2026).

**B4. Медиа и большие файлы.** Telegram — до 2 ГБ (4 ГБ с Premium) на файл (FAQ, стр. 283). SimpleX — до 1 ГБ, больше с supporter badge (`send-messages.html`). Session — 10 МБ через Session File Server (FAQ, стр. 164). Messenger — до 100 МБ (Play). iMessage — payload через APNs ограничен 4/16 КБ, всё крупнее — вложение в iCloud с ключом в E2EE-сообщении (Apple, 2022): архитектурный компромисс «E2EE на ссылке, а не на байтах».

**B5. Группы и каналы.** Telegram — каналы и комьюнити как отдельные сущности (FAQ, стр. 771–777). SimpleX — каналы не E2EE (A3), группы E2EE. Session — группы до 100, communities с шифрованием только в транзите (FAQ, стр. 173–177). Briar — приватные группы с тредами; приглашать может только создатель, при его выходе группа распускается (Manual). Matrix — права и шифрование задаются состоянием комнаты (Spec v1.19).

**B6. Второе устройство.** Telegram — вход по номеру + passkey/код, все чаты сразу (облако). Signal — linked device по QR. SimpleX — только через мобильный в одной локальной сети; на iOS сессия рвётся при уходе приложения в фон. Jami — привязка устройства к аккаунту-Jami ID; пароль не синхронизируется между устройствами (FAQ, «Why don't I have to use a password?»). Wire — до 8 устройств через список устройств аккаунта.

## C. Плохая сеть и offline

- **Briar** — единственный проверенный продукт с транспортами без интернета: Bluetooth, Wi-Fi, карты памяти, Tor при наличии сети (`how-it-works`); Briar Mailbox (июнь 2023) — доставка для тех, кто онлайн в разное время. Профиль: соседние устройства.
- **Jami** — LAN без интернета подтверждена FAQ: включить «Local peer discovery», опционально указать bootstrap-узел вручную и отключить TURN (Jami FAQ, LAN-раздел). Это LAN, не mesh.
- **Meshtastic** — LoRa-меш без сотовой связи и интернета (v2.8). Заявленный рекорд дальности 354 км (1–2 ноября 2026, `range-tests`) — единичный эксперимент с тропосферным рассеянием при SNR −6,5 дБ, не типовой радиус. Цена: нет forward secrecy, AES-CTR без целостности по умолчанию, заголовок открыт.
- **Reticulum 1.6.2** — стек для mesh/DTN поверх LoRa, packet radio, TCP; заявляет E2EE и forward secrecy, адресация без координатора.
- **iMessage** — offline-очередь на серверах Apple до 30 дней, затем сообщение теряется (Apple, 2022).
- **Session** — сообщения хранятся в swarm из 5–7 нод с ограниченным TTL; при восстановлении доступны только 14 дней (FAQ, стр. 55, 166).
- **Delta Chat** — доставка через обычную почту: сообщение ждёт на сервере, пока получатель не заберёт; push через chatmail-релеи (help, стр. 406–420).
- **Telegram/WhatsApp/Signal/Discord** — offline-очередь на центральном сервере; публичных гарантий по сроку хранения в проверенных документах нет — `NOT_VERIFIED`.
- Измеренных метрик (recovery time, bytes per payload, p50/p95) нет ни у кого: `NO_MEASURED_DATA`.

## D. Барьеры перехода

1. **Сетевой эффект и приглашение.** У SimpleX и Briar контакт невозможен без внешнего канала передачи ссылки/QR — принципиальная плата за отсутствие идентификатора; у Briar добавляется 48-часовой таймаут и ручное пересоздание ссылки (Manual).
2. **E2EE как отдельное действие.** Telegram отделяет Secret Chats от облака: потеря устройства = потеря этих чатов (FAQ, стр. 1023, 1113). Скрытая цена «приватного» режима.
3. **Мультидевайс.** Модель SimpleX «desktop через телефон в одной LAN» ломает ожидание «поставил на ноутбук и работаешь»; Threema multi-device всё ещё beta с лимитом два компьютера; Briar desktop — beta 0.6.0.
4. **Восстановление.** Session: 14 дней истории и 30 дней контактов (FAQ, стр. 55). Delta Chat: «Delta Chat today doesn't support Perfect Forward Secrecy (PFS)», PQC — «Not yet» (help, стр. 781–789). Briar: переноса аккаунта нет. Прямые барьеры для сценария «потерял телефон».
5. **Доверие к разработчику.** Независимые аудиты: Signal (открытые спецификации X3DH/PQXDH/Double Ratchet), SimpleX (Trail of Bits 2022, 2024; публикация ноябрь 2026), Threema (Cure53 окт. 2020, янв. 2024; формальное доказательство Ibex, июль 2023), Delta Chat (Include Security 2019; Cure53 март и апрель 2023; Radically Open Security декабрь 2024), Session (Quarkslab), Wire (MLS + ISO 27001/27701), Discord DAVE (Trail of Bits — заявлено вендором). По Viber и WhatsApp независимый аудит в этом срезе подтвердить не удалось — `NOT_VERIFIED`.
6. **Привычные жесты.** Telegram задаёт ожидания (реакции, поиск, папки, 2 ГБ); их отсутствие читается как регресс, даже когда это цена E2EE.
7. **Цена.** Threema $7.49 против бесплатных альтернатив — барьер входа, компенсируемый доверием или требованиями бизнеса.
8. **Устойчивость проекта.** Briar в maintenance mode с июля 2026 — риск для сценария «запасной канал в кризисе».

## E. Пробелы (что осталось неподтверждённым)

- **WhatsApp:** официальные страницы E2EE, privacy policy и FAQ недоступны (HTTP 400/403) весь срез → охват E2EE, статус E2EE-бэкапов, «chat lock» — `NOT_VERIFIED`. Тезис Telegram о «decryptable backups» у WhatsApp и Viber (FAQ, стр. 1141) — `VENDOR_CLAIM` конкурента, не проверен.
- **Viber:** `/en/security/` отдаёт маркетинговый текст, детальные страницы 403/202; независимый аудит и охват E2EE в группах/звонках — `NOT_VERIFIED`.
- **Messenger:** `messenger.com` и `about.meta.com` отдают 400 и 175-байтный заглушечный ответ; известно только, что E2EE-чаты существуют как опция (Play упоминает «end-to-end encrypted chats» и исчезающие сообщения) — статус «по умолчанию» `NOT_VERIFIED`.
- **LINE/WeChat:** `line.me/en/security` вернул пустой ответ, WeChat — заглушку; в профиль A не включены — `NOT_VERIFIED`.
- **Element/Matrix:** клиентские страницы `element.io` отдавали 404/timeout; выводы по E2EE — только по спецификации v1.19, поведение клиента по умолчанию — `NOT_VERIFIED`.
- **Все пооперационные метрики:** число действий, время, ошибки, скрытые жесты — `NOT_VERIFIED` (нет устройства/эмулятора). 19 сценариев B1 (строка 122 родительского промпта) покрыты только документально.
- **Аудиты** Discord DAVE, Threema, Session, SimpleX подтверждены по вендорским страницам, PDF-отчёты не открывались → `VENDOR_CLAIM` о факте аудита; `AUDITED_OR_STANDARD` только при наличии публичного документа или стандарта (RFC 9420, RFC 9171, спецификации Signal).
- **Apple PQ3:** заявление Apple от 21.02.2024 (Level 3, пост-квантовый ratchet) — `VENDOR_CLAIM`; независимого аудита PQ3 в срезе не найдено.

## Источники

**Локальные (полный текст сохранён, локаторы — номера строк):**
- `/home/micodiy/.local/share/opencode/tool-output/tool_266aa5d00001GbIA9VsKOUXF2I` — Telegram FAQ: 259, 283, 528–532, 771–777, 1023, 1071, 1103–1115, 1141, 1261.
- `/home/micodiy/.local/share/opencode/tool-output/tool_266ab7e72001IqnhSqQKJGcRQT` — Delta Chat help: 406–420, 687–692, 699, 779–789, 803–823.
- `/home/micodiy/.local/share/opencode/tool-output/tool_266b13f8e001lKZ6keJHbBHiXZ` — Jami FAQ: 685–687, 899–911, 1015–1030, 1405–1420.
- `/home/micodiy/.local/share/opencode/tool-output/tool_266bc49d60012PtVQMCzYoaCDa` — RFC 9171 (Bundle Protocol v7, January 2022).
- `/home/micodiy/Downloads/SecureMesh_Autonomous_Completion_Market_UX.md` — родительский промпт, B1/B2 (строки 112–183).

**Внешние (проверено 12.12.2026):**
- `support.apple.com/guide/security/imessage-security-overview-secd9764312f/1/web/1` (Published December 19, 2024)
- `support.apple.com/guide/security/how-imessage-sends-and-receives-messages-sec70e68c949/1/web/1` (Published May 13, 2022)
- `security.apple.com/blog/imessage-pq3/` (21.02.2024)
- `discord.com/blog/every-voice-and-video-call-on-discord-is-now-end-to-end-encrypted` (18.05.2026)
- `simplex.chat/docs/guide/privacy-security.html`, `simplex.chat/docs/guide/linked-devices.html`, `simplex.chat/docs/guide/send-messages.html`, `simplex.chat/security/`
- `getsession.org/faq`, `getsession.org/download`
- `briarproject.org/how-it-works/`, `briarproject.org/manual/`, `briarproject.org/news/`
- `threema.ch/en/security`, `threema.ch/en/faq`
- `wire.com/en/security`, `viber.com/en/security/`
- `meshtastic.org/docs/overview/`, `meshtastic.org/docs/overview/encryption/`, `meshtastic.org/docs/overview/range-tests/` (v2.8)
- `reticulum.network/manual/whatis.html` (v1.6.2)
- `spec.matrix.org/v1.19/client-server-api/`, `spec.matrix.org/v1.19/rooms/v12/`, `spec.matrix.org/v1.19/olm-megolm/`
- `signal.org/docs/`, `signal.org/blog/phone-number-privacy-usernames/` (20.02.2024)
- `eff.org/deeplinks/2016/10/where-whatsapp-went-wrong-effs-four-biggest-security-concerns`
- `rfc-editor.org/rfc/rfc9420.html` (MLS, July 2023), `rfc-editor.org/rfc/rfc9171.html`
- `play.google.com/store/apps/details?id=…` — 17 приложений (бакеты, цена Threema $7.49)
- `api.github.com/repos/…` — версии и признак `archived` (вывод ниже)

**Воспроизводимый вывод команд** — в разделе «Проверки» в конце файла.

## Проверки (воспроизводимый вывод)

Скрипт `/tmp/opencode/smb1/checks.py` (только чтение публичных страниц), прогон 12.12.2026:

```
run_date: 2026-12-12
adb: NOT INSTALLED (FileNotFoundError) -> live UI observation NOT_VERIFIED

-- Google Play install buckets (условие: 'N+ Downloads' на странице) --
Telegram    | 200 |    1B+ | upd: n/a           | price: free/n/a
WhatsApp    | 200 |   10B+ | upd: n/a           | price: free/n/a
Signal      | 200 |  100M+ | upd: n/a           | price: free/n/a
Messenger   | 200 |    5B+ | upd: n/a           | price: free/n/a
Viber       | 200 |    1B+ | upd: n/a           | price: free/n/a
Discord     | 200 |  500M+ | upd: n/a           | price: free/n/a
LINE        | 200 |    1B+ | upd: n/a           | price: free/n/a
WeChat      | 200 |  100M+ | upd: n/a           | price: free/n/a
Threema     | 200 |    5M+ | upd: n/a           | price: $7.49
SimpleX     | 200 |    1M+ | upd: n/a           | price: free/n/a
Session     | 200 |    5M+ | upd: n/a           | price: free/n/a
Element     | 200 |    1M+ | upd: n/a           | price: free/n/a
Wire        | 200 |    5M+ | upd: n/a           | price: free/n/a
Delta Chat  | 200 |    1M+ | upd: n/a           | price: free/n/a
Briar       | 200 |    1M+ | upd: n/a           | price: free/n/a
Jami        | 200 |  500K+ | upd: n/a           | price: free/n/a
Meshtastic  | 200 |  500K+ | upd: n/a           | price: free/n/a
pages parsed: 17/17

-- GitHub latest release / archived --
signalapp/Signal-Android               |                v8.38.4 | 2026-12-10 | archived=False
signalapp/Signal-Desktop               |                v8.38.0 | 2026-12-10 | archived=False
telegramdesktop/tdesktop               |                 v7.5.3 | 2026-12-11 | archived=False
simplex-chat/simplex-chat              |                 v7.1.7 | 2026-12-07 | archived=False
deltachat/deltachat-android            |                 v2.69.0 | 2026-11-10 | archived=False
deltachat/deltachat-desktop            |                 v2.69.1 | 2026-11-19 | archived=False
element-hq/element-web                 |               v1.12.36 | 2026-11-24 | archived=False
briar/briar                            | ERR | HTTP Error 404: Not Found
session-foundation/session-android     |                1.33.10 | 2026-12-11 | archived=False
meshtastic/firmware                    |        v2.7.26.54e0d8d | 2026-06-24 | archived=False
markqvist/Reticulum                    |                  1.6.2 | 2026-12-02 | archived=False
```

Вывод вскрыл два расхождения: (1) документация Meshtastic помечена «Version: 2.8», а последний релиз прошивки — `v2.7.26` (24.06.2026), значит 2.8 — версия документации, не подтверждённый релиз (`NOT_VERIFIED` для прошивки); (2) `briar/briar` на GitHub отдаёт 404 — версия 1.5.24 подтверждена только сайтом проекта.

Метки в разделах A–E (разделы с фактами; строка определений и этот блок исключены):

```
python3 - <<'PY'
import re, pathlib
lines = pathlib.Path('MARKET_RESEARCH.md').read_text().splitlines()
body = "\n".join(lines[9:88])          # разделы A–E
for lvl in ('AUDITED_OR_STANDARD','DOCUMENTED','VENDOR_CLAIM','NOT_VERIFIED','NO_MEASURED_DATA'):
    print(lvl, len(re.findall(r'`'+lvl+r'`', body)))
PY
AUDITED_OR_STANDARD 2
DOCUMENTED 7
VENDOR_CLAIM 8
NOT_VERIFIED 11
NO_MEASURED_DATA 2
```

Всего помеченных утверждений — 30. Более ранний подсчёт по всему файлу давал
4/9/10/15/4: он захватывал строку определений, сам этот блок и упоминания меток
в разделах «Пробелы» и «Проверки», то есть считал и себя тоже. Числа выше
воспроизводятся приведённой командой.
