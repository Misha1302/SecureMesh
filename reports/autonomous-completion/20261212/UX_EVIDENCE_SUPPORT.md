# SecureMesh: доказательная база UX-трения и вероятных обращений в поддержку

Срез: ветка `mass-launch/integration-20261211`, дерево `/home/micodiy/SecureMesh/.local/mass-launch`.
Дата сбора: 2026-12-12. Всё ниже — только чтение файлов; ничего не менялось, не коммитилось, не устанавливалось.
Формат ссылок: `путь:строка` относительно корня дерева. Числа посчитаны скриптом, вывод — в разделе «Источники».

Обозначения: **ФАКТ** — проверено в коде/файле; **ГИПОТЕЗА** — ожидание, не измерено.

---

## A. Жёсткие лимиты и правила, о которые пользователь физически ударяется

- 4 МиБ на вложение — `apps/client_flutter/lib/attachment_transport.dart:12` — подпись кнопки «Прикрепить файл (до 4 МиБ)» `lib/conversation_composer.dart:37`; при превышении пользователь видит «Выберите файл размером от 1 байта до 4 МиБ.» `lib/native.dart:3192`.
- 4 МиБ + 16 байт — потолок сервера на шифртекст блоба — `src/SecureMesh.Api/PrivateBlobs.cs:32`, отказ `413 BLOB_SIZE` `src/SecureMesh.Api/PrivateBlobs.cs:66`. Границы с клиентом совпадают: клиент проверяет `size > attachmentLimit + _tagLength` (`apps/client_flutter/lib/attachment_transport.dart:141`), то есть максимум шифртекста ровно `4194320`. Значит 413 достижим только при рассинхроне версий, и тогда пользователь получит не «размер», а общий «Операция с файлом не удалась. Повторите попытку.» `lib/native.dart:3195-3197`, потому что код `BLOB_UPLOAD_FAILED` (`lib/attachment_transport.dart:160`, `:175`) не равен `FormatException('SIZE')`, а статус выбирается по нему (`lib/attachment_transfer.dart:111-115`).
- 12 с и 4 МиБ на видеосообщение — `apps/client_flutter/lib/video_message.dart:13` — «До 12 секунд · 4 МиБ. Отправляется весь кадр.» `lib/video_message.dart:653`.
- 30 с на голосовое — `apps/client_flutter/lib/voice_wave.dart:7` (автостоп `lib/voice_note.dart:573-580`) — «До 30 секунд. Перед отправкой запись можно прослушать.» `lib/voice_note.dart:687`.
- 8 МиБ / 16 МП на аватар — `apps/client_flutter/lib/profile_photo.dart:14` — «Выберите JPEG или PNG до 8 МиБ и 16 мегапикселей.» `lib/profile_photo.dart:334`.
- 512 МиБ на файл .db профиля/архива — `apps/client_flutter/lib/profile_archive.dart:68` — «…Выберите автономный файл .db размером до 512 МиБ.» `lib/profile_archive.dart:213`.
- 192 КиБ (196608 байт) на пакет переноса истории — `apps/client_flutter/lib/history_transfer.dart:116`; ядро ограничивает 128 КиБ — `src/crypto_core/src/history_transfer.rs:8` — пользователю лимит не объясняется, только «Не удалось завершить действие. Проверьте соединение и файл…» `lib/history_transfer.dart:94`.
- До 4 МиБ и только синхронизированный текст на резервную копию чата — `apps/client_flutter/lib/history_transfer.dart:89-91`; что именно попадает в копию, сказано в `lib/history_transfer.dart:271`.
- Подпись к вложению: поле `maxLength: 256` знаков при байтовом валидаторе 2048 UTF-8 — `apps/client_flutter/lib/attachment_selection.dart:75` и `:79` — «Сократите подпись» `:80`. Посчитано (блок 9): 256 знаков дают максимум 1024 байта даже на 4-байтных эмодзи, то есть байтовая проверка недостижима. При этом сама ветка отказа немая: `submit()` `lib/attachment_selection.dart:27-31` просто не закрывает диалог, текста ошибки нет — только подсветка `errorText` `:79-80`. Фактический предел подписи — 256 знаков, это 0.064 от лимита сообщения (4000), и в UI нигде не сказано, что подпись короче сообщения в 15 раз.
- 1-8 файлов при drag-and-drop — `apps/client_flutter/lib/desktop_file_drop.dart:8` — «Перетащите от одного до восьми локальных файлов.» `lib/native.dart:2961`.
- 4000 символов на сообщение — поле `apps/client_flutter/lib/message_markup.dart:284`, ядро `src/crypto_core/src/lib.rs:1039`; текст «Сообщение превышает 4000 символов.» есть только в диалоге вставки ссылки `lib/message_markup.dart:176` — в основном поле ввода его нет, только счётчик `maxLength`.
- 128 символов на поисковый запрос — `apps/client_flutter/lib/history_search.dart:107`, ядро `src/crypto_core/src/history_search.rs:46`; результат обрезан 50 совпадениями — `src/crypto_core/src/history_search.rs:7`, текст «Показаны 50 совпадений. Уточните запрос.» `lib/history_search.dart:149`.
- 64 сообщения на страницу таймлайна — `apps/client_flutter/lib/native.dart:1089` (`crypto('timeline', …, 'limit': 64)`) — пользователь видит кнопку «Более ранние сообщения» `lib/conversation_timeline.dart:1224-1235`, которая открывает отдельный экран `EarlierHistory` `lib/native.dart:3576-3600`; глубина и число страниц нигде не названы.
- Имя профиля 1-64 символа — `apps/client_flutter/lib/onboarding.dart:639` — «Введите имя длиной от 1 до 64 символов в одну строку.»; био 280 и статус 80 — `lib/profile_text.dart:64-65` (обрезка `safeProfileText`) и жёсткий `maxLength` `:158`, `:164` — ввод просто не принимает лишние символы, виден стандартный счётчик, текста-объяснения нет.
- Пароль аккаунта 16-256 символов, для legacy-профилей 12 — `apps/client_flutter/lib/onboarding.dart:865` и `min: legacy ? 12 : 16` `:873` — «Придумайте уникальный пароль из 16–256 символов и сохраните в менеджере паролей…»; пароль хранилища 16-256 и обязан отличаться от пароля аккаунта — `lib/onboarding.dart:945`, `:668` — «Выберите отдельный пароль хранилища.».
- Имя аккаунта для приглашения: 3-32 символа, только латиница/цифры/`_` — `apps/client_flutter/lib/account_hub.dart:604` — «Имя: 3–32 латинские буквы, цифры или _.»
- Имя папки чата — 40 символов — `apps/client_flutter/lib/chat_folders.dart:74` — поле «Новая папка» в диалоге «Папки чата» (`lib/chat_folders.dart:54`); переопределения `counterText` там нет, значит счётчик `40` стандартный, текста ошибки нет.
- Envelope сообщения 1-32768 байт — `src/SecureMesh.Api/Delivery.cs:44`; кадр транспорта 131072 — `apps/client_flutter/lib/transport.dart:102` — пользователь видит только «Сервер отклонил запрос. Очередь сохранена; повторите соединение.» `lib/native.dart:1710`: размер и код `INVALID_ENVELOPE` до него не доходят.
- 5 запросов на чат одному контакту в сутки и 100 «висящих» запросов — `src/SecureMesh.Api/MlsDirectory.cs:91`, `:93`; пользователю показан только первый лимит: «Достигнут суточный лимит запросов этому пользователю.» `lib/account_hub.dart:515`; `CHAT_REQUEST_LIMIT` не обрабатывается вовсе (см. D).
- Запрос на чат живёт 7 дней — `src/SecureMesh.Api/DirectoryMigration.cs:13`; keypackage — 1 час `src/SecureMesh.Api/DirectoryMigration.cs:19`; lease — 10 минут `src/SecureMesh.Api/MlsDirectory.cs:334`. Ни один из этих сроков не назван в UI; единственный текст про срок — «Время подключения истекло. Попросите собеседника отправить новый запрос.» `lib/account_hub.dart:504` (это lease, не 7 дней).
- Enrollment (подключение устройства) живёт 300 с — `src/SecureMesh.Api/DeviceTrust.cs:39`; квота 32 выдачи в сутки — `src/SecureMesh.Api/DeviceTrust.cs:36` (код `ENROLLMENT_LIMIT` клиентом не обрабатывается). Срок заявки в UI не назван: `grep -rn "5 минут" lib/` даёт ровно 2 строки, и обе — про автоблокировку хранилища (`lib/native.dart:4356-4357`).
- 64 устройства в roster — `src/key_directory/src/roster.rs:13`; но в личном чате разрешено **только одно** дополнительное устройство — `apps/client_flutter/lib/account_hub.dart:1002-1003` (`ONLY_ONE_EXTRA_DEVICE_SUPPORTED`) — пользователь видит «В этом чате уже есть дополнительное устройство.» `lib/linked_roster.dart:22`.
- Автоблокировка профиля: 5 минут простоя / 30 секунд в фоне — `apps/client_flutter/lib/vault_lifecycle.dart:15`; текст «Блокировка через 5 минут без действий или через 30 секунд в фоне…» `lib/native.dart:4356`.
- Список чатов опрашивается каждые 8 с — `apps/client_flutter/lib/account_hub.dart:282`; таймаут HTTP — 20 с `lib/http_api.dart:56` — пользователь видит новое сообщение в списке с задержкой до 8 с и не видит никакого индикатора ожидания: поллинг молчаливый.
- Звонок: 55 с на установку — `apps/client_flutter/lib/private_call.dart:54`; 8 с разрыва RTC до провала — `lib/call_media.dart:118`; сессия «до 30 минут» — `lib/private_call.dart:365`; ретранслятор обязателен (`iceTransportPolicy: 'relay'`) — `lib/call_relay.dart:76`.

---

## B. Тупики: сценарии, где пользователь не может продолжить сам

- **Ручная сверка личности требует второго канала.** «Попросите собеседника показать код своего устройства лично или прислать его через другой доверенный канал.» `lib/identity_comparison.dart:43`. Кнопка «Подтвердить» заблокирована, пока `matches == false` — `lib/identity_comparison.dart:122`. Камера не работает -> «Камера недоступна. Введите код вручную.» `lib/identity_qr.dart:330`. Единственный путь подтверждения — вручную переписать 64-символьный код (16 групп по 4 hex, `lib/identity_comparison.dart:15`).
- **До подтверждения личности переписка в режиме «только чтение», и это не спрятано.** Всего 9 проверок `profile['trustConfirmed'] != true` в `lib/native.dart` (`:1776`, `:1818`, `:1874`, `:2905`, `:3008`, `:3030`, `:3475`, `:3530`, `:3743`) и 23 проверки `== true`, которые отключают контролы. Разбор по эффекту: 6 ранних `return` (`send()` `:1766-1777`, `react()` `:1818`, `forwardMessage()` `:1874`, вложение `:2905`, голос `:3008`, видео `:3030`); `:3475` — это не гейт, а `MaterialBanner`; `:3530` обнуляет `onCopyToDraft`; `:3743` бросает `CryptoFailure()` для переноса истории. В композере то же условие передаётся как `null` в `onSend` `lib/native.dart:3719-3724`, `onFile` `:3700-3703`, `onPastePhoto` `:3704-3709`, `onVoice`/`onVoiceHold` `:3712-3718`, `onVideo` через `videoComposerAction()` `:3268-3273` — то есть кнопки просто отключены. Объяснение видно всегда: баннер «Перед отправкой сравните ключи собеседника.» с кнопкой «Сравнить ключи» стоит в фиксированной части колонки над таймлайном — `lib/native.dart:3475-3489` (структура `chatBody` — `Column`: заголовок `:3282`, баннер `:3475`, таймлайн в `Expanded` `:3511`, композер `:3684`). Ребро трения: пользователь упирается в неактивные кнопки и должен сам связать их с баннером — у самих кнопок подпись говорит только о действии (`tooltip: send` / `video` — `lib/conversation_composer.dart:171`, `:184`), причины отключения ни один контрол не объясняет.
- **Подключение нового устройства.** «Устройство ожидает подтверждения» `lib/account_hub.dart:1234` и «Пароль открыл только аккаунт. Подтвердите устройство с уже доверенного устройства…» `:1240`. Дальше — сгенерировать заявку, `enrollmentId` нужно показать/скопировать вручную (`SelectableText` `lib/account_hub.dart:1253`, кнопка копирования `:1264-1266`), передать на старое устройство и там сравнить ключи: «На старом устройстве откройте раздел «Чат». Вернитесь к списку чатов, откройте «Подключение устройств» и сравните ключи.» `lib/account_hub.dart:1286`. Заявка живёт 5 минут (`src/SecureMesh.Api/DeviceTrust.cs:39`), и об этом в тексте не сказано — только кнопка «Создать новую заявку, если срок истёк» `lib/account_hub.dart:1259`. На стороне старого устройства номер заявки вводится вручную (`TextField` «Номер заявки с нового устройства» `lib/account_hub.dart:1674-1685`, кнопка «Проверить устройство» `:1689-1692`, `approveDevice()` `:910-947`), и при несовпадении ключей функция делает молчаливый `return` (`:918-921`) — ни ошибки, ни смены состояния.
- **Восстановление по почте не возвращает чаты.** «Пароль аккаунта изменён.» `lib/account_recovery.dart:254` + «Чтобы открыть сохранённые чаты, разблокируйте прежний профиль его паролем хранилища. Затем выполните повторный вход с новым паролем аккаунта.» `:261`. Если профиля нет: «Если все ключи потеряны, сервер не сможет восстановить переписку.» `lib/native.dart:2719`.
- **Переезд на новое устройство не переносит историю.** «Старая история при подключении не переносится.» `lib/native.dart:2719`; перенос — вручную файлом через запрос и «лично» переданный пакет: «Запрос действует сутки. Новый запрос заменяет предыдущий.» `lib/history_transfer.dart:245`.
- **Резервная копия требует вручную сохранить ключ, и промпт отзывается при уходе в фон.** `lib/history_transfer.dart:173-198` (диалог ключа), отзыв: `lib/history_transfer.dart:46-56` (`hidden`/`paused`/`detached` -> `cancelBackup()`), причина в комментарии `:49-51`.
- **Нет push -> «пропущенные» сообщения.** Уведомления только при `lifecycleState` в `inactive/hidden/paused` и разблокированном профиле — `lib/native.dart:99-108`; текст настройки: «Пока окно в фоне и профиль открыт. Имя и текст скрыты.» `lib/native.dart:4304`. После 5 минут простоя / 30 с в фоне профиль блокируется (`lib/vault_lifecycle.dart:15`), и уведомлений не будет вовсе.
- **Приглашение в чат только по username/QR.** `lib/account_hub.dart:599-609` (валидация имени), резолв `:629-632`, отправка `:642-647`. Телефон/ID не поддержан — `reports/autonomous-completion/20261212/COMPETITOR_FEATURE_MAP.md:35` (раздел 3 «Отвергнуто осознанно»).
- **Один дополнительный девайс на чат.** `lib/account_hub.dart:1002-1003` бросает `StateError`, пользователь видит «В этом чате уже есть дополнительное устройство.» `lib/linked_roster.dart:22`. При этом roster аккаунта держит до 64 устройств (`src/key_directory/src/roster.rs:13`) — противоречие между обещанием и фактом.
- **Пустые состояния без объяснения, как начать.** «Пока нет чатов» `lib/account_hub.dart:1609` / «В этой папке пока нет чатов» `:1606`, «Чатов не найдено» `:1596`, «Архив пуст» `:1598`, «Все сообщения прочитаны» `:1601`, «Нажмите на карандаш, чтобы написать собеседнику.» `:1620`; «Здесь появятся собеседники ваших чатов.» `:2372`; «Сохранённых профилей пока нет. Создайте аккаунт или войдите.» `lib/native.dart:1002`.

---

## C. Тексты ошибок: где пользователь остаётся без следующего шага

Формат: `файл:строка — текст (RU) — next step`.

1. `lib/native.dart:1689` — «Не удалось подтвердить устройства собеседника. Сообщение сохранено и будет отправлено после проверки.» — нет действия: не сказано, что сделать, чтобы «проверка» прошла (сверить ключи).
2. `lib/native.dart:1695` — «Ошибка ключей или хранилища. Событие не подтверждено; проверьте профиль.» — расплывчато: «проверьте профиль» не операция.
3. `lib/native.dart:1704` — «Доставка сообщений в этом чате приостановлена. Очередь сохранена.» — нет next step и нет причины (кто/что приостановил).
4. `lib/native.dart:1710` — «Сервер отклонил запрос. Очередь сохранена; повторите соединение.» — есть (повторить соединение), но не сказано почему отклонён.
5. `lib/native.dart:1716` — «Нет связи с сервером. Очередь сохранена.» — нет действия.
6. `lib/native.dart:1730` — «Локальное хранилище недоступно. Заблокируйте профиль и откройте его снова.» — есть.
7. `lib/account_hub.dart:520-521` — «Действие не завершено. Проверьте сеть и ключи, затем повторите.» — есть, но это fallback для всех немаркированных кодов.
8. `lib/account_hub.dart:571` — «Ключ или устройство собеседника изменились. Чат заблокирован. Свяжитесь с собеседником другим способом.» — есть (внешний канал), но не описано, как разблокировать чат.
9. `lib/account_hub.dart:760` — «Чат заблокирован. Не удалось подтвердить запрос на этом устройстве. Попросите собеседника прислать новый запрос.» — есть.
10. `lib/identity_comparison.dart:93` — «Не удалось прочитать QR-код SecureMesh» — нет действия (ввод вручную предлагается только когда камера недоступна, `lib/identity_qr.dart:330`).
11. `lib/history_search.dart:140` — «Поиск не выполнен. Повторите попытку.» — слабый next step, без причины.
12. `lib/conversation_media.dart:242` — «Не удалось загрузить. Повторить» — есть (кнопка), но нет причины и нет указания, почему именно этот файл.
13. `lib/private_call.dart:271` — «Звонок завершён. Проверьте разрешения, подключение и доступность ретранслятора.» — есть, но три причины в одной строке.
14. `lib/linked_roster.dart:26` — «Состав чата обновляется. После синхронизации выберите устройство ещё раз.» — есть.
15. `lib/history_transfer.dart:94` — «Не удалось завершить действие. Проверьте соединение и файл. Оба устройства должны оставаться доверенными.» — есть, но лимит 192 КиБ не назван, и пользователь не знает, что файл слишком большой, а не битый.

Сводка по счётчику: из 83 строк-ошибок с ключевыми словами («Не удалось», «недоступн», «истёк»…) только у 33 есть явное указание действия, у 50 — нет (вывод скрипта в «Источниках», блок 4).

---

## D. Чего в продукте нет (подтверждено grep; иначе ABSENT)

| Возможность | Проверка | Результат |
|---|---|---|
| Исчезающие сообщения | `grep -rniE "disappearing\|исчезающ\|auto.?delete" lib/` -> 0; `grep -rniE "viewOnce\|disappearing\|ephemeral_message\|message_ttl\|self_destruct" src/crypto_core/src` -> 1, и это тест-строка `src/crypto_core/src/history_transfer.rs:574`, где `viewOnce`/`expiresAt` перечислены как **запрещённые** поля события | **ABSENT** |
| Просмотр один раз | `grep -rniE "viewOnce\|view_once\|selfDestruct\|secretTimer" lib/` -> 0 | **ABSENT** |
| Push-уведомления (FCM/APNs/UnifiedPush/ntfy/webpush) | `grep -rniE "firebase\|fcm\|apns\|unifiedpush\|webpush\|ntfy" lib/` -> 0; в `pubspec.yaml` нет firebase; в `android/app/src/main/AndroidManifest.xml` нет ни одного `<service>` (0 совпадений), есть только `<activity>` | **ABSENT**. Уведомления только локальные и только пока процесс жив: `lib/linux_notifications.dart:23` (`LinuxNotifications`), мост Android `lib/android_notifications.dart:5`, нативный канал `android/.../MessageNotifications.kt:58`. iOS и Windows канала уведомлений не имеют (`grep -rn message_notifications ios windows` -> 0; каталога `macos/` в проекте нет — платформы macOS в сборке не обнаружено). |
| Уведомление с именем/текстом | `android/.../MessageNotifications.kt:58` — заголовок «SecureMesh», текст «Новое сообщение»; в настройках прямо сказано «Имя и текст скрыты» `lib/native.dart:4304` | есть как дизайн-решение, не дефект |
| Глобальный поиск по всем чатам | `grep -rn "search_history" lib/` -> 1 вызов, `lib/native.dart:3320`, всегда с текущей `group`; поиск в инбоксе — только по имени/фамилии `lib/account_hub.dart:193-196` | **ABSENT** (глобального нет) |
| Экспорт переписки в текст/CSV | `grep -rniE "exportChat\|экспорт переписки\|\.csv" lib/` -> 0; бэкап только шифрованный .db `lib/history_transfer.dart:150-198` | **ABSENT** |
| Группы/сообщества: создание из клиента | `grep -rniE "создать групп\|new group\|createGroup\|group-found" lib/` -> 0; серверные `/v1/group-foundings*` существуют (`src/SecureMesh.Api/GroupFoundingPending.cs:16-20`), клиент их не вызывает | **ABSENT** в клиенте |
| Индикатор набора текста | `grep -rniE "typing\|печатает" lib/` -> 0 | **ABSENT** |
| Стикеры/GIF | `grep -rniE "sticker\|стикер\|gif\|карусел" lib/` -> 0 | **ABSENT** |
| Опросы / групповые звонки | `grep -rniE "опросы\|опросов\|создать опрос\|конференц\|group call\|групповой звонок" lib/` -> 0 | **ABSENT** |
| Биометрия на десктопе | Windows: `windows/runner/profile_credential_channel.cpp:18` — только keyring по 64-hex id профиля; Linux: `lib/linux_profile_keyring.dart:9-10` — «explicit desktop convenience, not biometric auth», вызовы `secret-tool`/`gdbus` — `:13-14`; Android `MainActivity.kt:70`, iOS `ios/Runner/ProfileBiometrics.swift` — есть | **ABSENT** на desktop |
| Удаление сообщения у всех как гарантия | `lib/native.dart:2046-2050` — «У них могут остаться сохранённые копии»; ядро применяет мутацию `src/crypto_core/src/message_mutations.rs:18-25` | есть, но не гарантия — текст честный |

Отдельно: серверные коды ошибок, которые клиент вообще не переводит в человеческий текст (0 совпадений в `lib/`): `CHAT_REQUEST_LIMIT` (`src/SecureMesh.Api/MlsDirectory.cs:93`), `ENROLLMENT_LIMIT` (`src/SecureMesh.Api/DeviceTrust.cs:36`), `BLOB_SIZE` (`src/SecureMesh.Api/PrivateBlobs.cs:66`), `INVALID_ENVELOPE` (`src/SecureMesh.Api/Delivery.cs:44`), `DEVICE_NOT_PENDING` (`src/SecureMesh.Api/DeviceTrust.cs:28`). `CHAT_REQUEST_LIMIT`, `ENROLLMENT_LIMIT`, `DEVICE_NOT_PENDING` уходят в общий fallback «Действие не завершено. Проверьте сеть и ключи, затем повторите.» `lib/account_hub.dart:520-521`, `INVALID_ENVELOPE` — в «Сервер отклонил запрос. Очередь сохранена; повторите соединение.» `lib/native.dart:1710`, `BLOB_SIZE` — в «Операция с файлом не удалась. Повторите попытку.» `lib/native.dart:3195-3197`.

---

## E. Доступность: измеряемое состояние

- **Семантика покрывает малую часть.** `Semantics(` — 47 вхождений на 77 файлов `lib/*.dart`; 55 файлов не содержат `Semantics(` вообще; файлов с `Semantics(` — 22, из них 12 в `lib/account_hub.dart`. `semanticLabel` — 8. `Tooltip(` — 13.
- **Иконочные кнопки подписаны.** 71 `IconButton` (все варианты) — у 0 нет ни `tooltip`, ни `semanticLabel` (скрипт, блок 3).
- **Тап-таргеты.** Кнопки 48x48 `lib/messenger_theme.dart:61`, `:67`; `materialTapTargetSize: padded` `:46`; таб-бар `minHeight: 50` `:133`; кнопка отправки — 40 dp нарисовано / 48 dp цель `lib/conversation_composer.dart:148`, `:160`.
- **Контраст (посчитано по WCAG 2.x).** Белая иконка на диске отправки в тёмной теме `#2188c6` — **3.89:1** (`lib/conversation_composer.dart:155`). Для иконки порог 3:1 формально пройден, но запас мал и это самая частая кнопка. Остальное проходит: светлый диск `#1579b5` 4.74:1 (`:156`), `onSurfaceVariant` 5.62:1 / 5.70:1 (`lib/messenger_theme.dart:29-30`), `primary` на `primaryContainer` 5.06:1 (`:18`, `:34-36`), основной текст 13.64:1 / 16.29:1 (`:27`). `outlineVariant` 1.47:1 (`:31-33`) — только разделители, не текст.
- **Масштаб текста проверен узко.** В тестах 5 файлов задают масштаб: 1.3 (`test/layout_test.dart:76,203`, `test/conversation_header_test.dart:114`), 1.5 (`test/settings_hierarchy_test.dart:144`), 1.7 (`test/messenger_tab_bar_test.dart:11`, `test/account_hub_inbox_test.dart:333`). Охвачены вход/инбокс/таб-бар, не переписка целиком. При масштабе >1.7 подписи таб-бара скрываются: `lib/messenger_theme.dart:94` (`largeText`) и `:168` (`if (!largeText || selected == index)`) — остаются только иконки с `Tooltip`, а тултип на мобильном тапом не вызывается.
- **Анимации и контраст учитываются.** `disableAnimations` — `lib/conversation_timeline.dart:342`, `:1622`; `highContrast` отключает декоративный фон — `lib/native.dart:2393`.
- **Скринридер не проверялся.** `reports/autonomous-completion/20261212/UX_DOSSIER.md:131` — строка таблицы `| Скринридер | **не проверялся** |`; `:133` — AT-031 `NOT_RUN`. Упоминаний TalkBack/VoiceOver вне vendored `material_ui` в репозитории нет.
- **Клавиатура — только точечные шорткаты.** `CallbackShortcuts` в трёх местах: `lib/attachment_selection.dart:36`, `lib/conversation_composer.dart:122`, `lib/message_markup.dart:259-272` (Ctrl/⌘+B/I/U/K/X); Escape очищает поиск `lib/account_hub.dart:223`; нет `FocusTraversalGroup`/`Shortcuts(` на уровне приложения (grep -> 0). Фокус в меню сообщения ставится вручную `lib/conversation_timeline.dart:424-428`.
- **Контраст не тестируется автоматически.** `grep -ci contrast` по `test/` -> 0 файлов. Досье фиксирует `| Контраст | не измерялся систематически |` — `UX_DOSSIER.md:143`.
- **Семантика сообщений есть, но минимальна.** `lib/conversation_timeline.dart:489-494` — «Ваше сообщение»/«Сообщение собеседника» + статус доставки; содержимое читается как обычный текст.

---

## Топ-10 вероятных обращений в поддержку

Ранжировано по ожидаемой частоте. Формат: вопрос пользователя — механизм с локаторами — `ФАКТ` (механизм подтверждён кодом) / `ГИПОТЕЗА` (частота не измерена, обоснование — одна строка).

1. **Почему нельзя отправить сообщение / прикрепить файл** — до сверки ключей композер отключён: `onSend`/`onFile`/`onPastePhoto`/`onVoice`/`onVoiceHold`/`onVideo` приходят `null` из-за `trustConfirmed != true` (`lib/native.dart:3700-3724`, `:3268-3273`), плюс 6 ранних `return` внутри действий (`:1776`, `:1818`, `:1874`, `:2905`, `:3008`, `:3030`); объяснение — баннер `lib/native.dart:3479`. ФАКТ. ГИПОТЕЗА: самый частый класс — ограничение действует в каждом новом чате до ручной сверки, и первое, что делает новый пользователь, — пробует писать.
2. **Не могу подключить второй телефон / новый телефон пустой** — ручной обмен `enrollmentId` (`lib/account_hub.dart:1234-1286`), 300-секундная заявка (`src/SecureMesh.Api/DeviceTrust.cs:39`), «Старая история при подключении не переносится.» (`lib/native.dart:2719`). ФАКТ. ГИПОТЕЗА: второй по частоте — смена телефона типичный повод идти в поддержку, а перенос истории вообще не автоматизирован.
3. **Не приходят уведомления** — нет push (раздел D), уведомления только при живом процессе и разблокированном профиле (`lib/native.dart:99-108`, `:4304`), автоблокировка 5 мин простоя / 30 с в фоне (`lib/vault_lifecycle.dart:15`). ФАКТ. ГИПОТЕЗА: третий по частоте — пользователь видит «пропущенные» сообщения и считает, что приложение сломано.
4. **Файл не отправляется, ошибка 4 МиБ** — `lib/attachment_transport.dart:12`, текст `lib/native.dart:3192`; видео — `lib/video_message.dart:653`; разрыв с ожиданием «как в Telegram» зафиксирован в `reports/autonomous-completion/20261212/COMPETITOR_FEATURE_MAP.md:48` (2 ГБ против 4 МиБ). ФАКТ: лимит. ГИПОТЕЗА: частая — пользователи присылают видеофайлы, а не 12-секундные клипы.
5. **Как восстановить переписку после смены телефона / сброса пароля** — `lib/account_recovery.dart:254-261`, `lib/native.dart:2719`, перенос вручную через файл `lib/history_transfer.dart:245-247`, отдельный ключ копии `:173-198`. ФАКТ. ГИПОТЕЗА: частота близка к пункту 2, но требует предварительного «сброса пароля», поэтому реже.
6. **Не могу добавить второе устройство в чат** — `ONLY_ONE_EXTRA_DEVICE_SUPPORTED` `lib/account_hub.dart:1002-1003`, текст `lib/linked_roster.dart:22`, при лимите roster 64 устройства `src/key_directory/src/roster.rs:13`. ФАКТ. ГИПОТЕЗА: реже пункта 2 — сценарий возникает у тех, кто уже подключил второй телефон.
7. **Чат заблокирован / просит сравнить ключи** — `lib/account_hub.dart:571`, `:760`, `lib/identity_comparison.dart:43`, `:122`, `lib/identity_qr.dart:330`. ФАКТ. ГИПОТЕЗА: редкий, но жёсткий — срабатывает при смене устройства собеседника и не имеет самостоятельного выхода.
8. **Звонок не соединяется** — 55 с на установку `lib/private_call.dart:54`, 8 с разрыва RTC `lib/call_media.dart:118`, обязательный relay `lib/call_relay.dart:76`, текст `lib/private_call.dart:270-272`. ФАКТ. ГИПОТЕЗА: зависит от сети и доступности ретранслятора — частотность ниже текстовых обращений.
9. **Не находит сообщение в поиске / не ищет по всем чатам** — `search_history` вызывается только для текущей группы `lib/native.dart:3320`, результат обрезан 50 совпадениями `src/crypto_core/src/history_search.rs:7`, текст `lib/history_search.dart:149`. ФАКТ. ГИПОТЕЗА: накапливается с ростом переписки, на старте редка.
10. **Не могу создать группу / канал** — создания групп в клиенте нет (grep -> 0), серверные `group-foundings` не вызываются (`src/SecureMesh.Api/GroupFoundingPending.cs:16-20`); каналы доступны только пунктом меню `lib/account_hub.dart:1889`. ФАКТ. ГИПОТЕЗА: самая редкая из десяти — ожидание группы приходит от пользователей Telegram, но базовый сценарий «один на один» уже закрыт.

## Источники

### Воспроизводимый вывод (код и фактические числа)

Скрипт: `/tmp/opencode/ux_evidence_numbers.py` (только чтение), запускается из `apps/client_flutter/`:

```
cd apps/client_flutter && python3 /tmp/opencode/ux_evidence_numbers.py
```

Полный вывод — `/tmp/opencode/ux_numbers_out.txt` (140 строк, sha256 `c49e28328ccc2bb257d157d027eb12968f92067ffb5c58937aab04ec0d3c3c08`); сам скрипт — sha256 `777d0659b15ab165bd7b75ae4085945056c1673ed360b272de4cb9e4fd295bae`. В самом выводе пути к серверным файлам относительны `apps/client_flutter/` (например `../../src/SecureMesh.Api/Delivery.cs`); ниже они нормализованы к корню дерева. Ключевые фрагменты:

```
1. ЛИМИТЫ
  attachmentLimit          =    4194304 (4.00 MiB)    lib/attachment_transport.dart:12
  blob max ciphertext      =    4194320 (4.00 MiB)    src/SecureMesh.Api/PrivateBlobs.cs:32
  envelope ciphertext      =      32768               src/SecureMesh.Api/Delivery.cs:44
  frame maxFrame           =     131072               lib/transport.dart:102
  history transfer pick    =     196608               lib/history_transfer.dart:116
  rust history LIMIT       =     131072               src/crypto_core/src/history_transfer.rs:8
  profile photo            =    8388608 (8.00 MiB)    lib/profile_photo.dart:14
  profile archive .db      =  536870912 (512.00 MiB)  lib/profile_archive.dart:68
  caption (utf8 bytes)     =       2048               lib/attachment_selection.dart:28
  timeline page            =         64               lib/native.dart:1089
  history search LIMIT     =         50               src/crypto_core/src/history_search.rs:7
  MAX_DEVICES (roster)     =         64               src/key_directory/src/roster.rs:13
  dropped files            =          8               lib/desktop_file_drop.dart:8
  video record, s          =         12               lib/video_message.dart:13
  voice record, s          =         30               lib/voice_wave.dart:7
  profile name chars       =         64               lib/onboarding.dart:639
  profile bio chars        =        280               lib/profile_text.dart:64
  profile status chars     =         80               lib/profile_text.dart:65
  message text chars       =       4000               lib/message_markup.dart:284
  folder name chars        =         40               lib/chat_folders.dart:74

2. ВРЕМЕНА (секунды)
  vault idle               =     300 s   lib/vault_lifecycle.dart:15
  vault background grace   =      30 s   lib/vault_lifecycle.dart:15
  call connect deadline    =      55 s   lib/private_call.dart:54
  rtc disconnected->fail   =       8 s   lib/call_media.dart:118
  enrollment TTL           =     300 s   src/SecureMesh.Api/DeviceTrust.cs:39
  chat-request TTL         =  604800 s   src/SecureMesh.Api/DirectoryMigration.cs:13
  history intent TTL       =   86400 s   src/crypto_core/src/history_transfer.rs:319
  chat list poll           =       8 s   lib/account_hub.dart:282

3. UI / A11Y (lib/*.dart)
  dart-файлов в lib/:            77
  пар tr('ru','en'):             900
  Semantics(:                    47
  файлов БЕЗ Semantics(:         55
  semanticLabel:                 8
  IconButton (все варианты):     71
  Tooltip(:                      13
  ExcludeSemantics(:             12
  IconButton без tooltip/label:  0 []

4. ТЕКСТЫ ОШИБОК
  всего строк-ошибок:  83
  с next-step:         33
  без next-step:       50

5. КОНТРАСТ (WCAG 2.x, sRGB)
  send disc light #1579b5 / #ffffff            =  4.74:1  need>=4.5  PASS
  send disc dark  #2188c6 / #ffffff            =  3.89:1  need>=4.5  FAIL
  onSurfaceVariant light #526575 / #f4f7fa     =  5.62:1  need>=4.5  PASS
  onSurfaceVariant dark  #a7b6c4 / #2a3948     =  5.70:1  need>=4.5  PASS
  primary #1265ab / primaryContainer #dbedff   =  5.06:1  need>=4.5  PASS
  onSurface dark #f1f5f9 / surface #1d2834     = 13.64:1  need>=4.5  PASS
  onSurface light #17212b / surface #ffffff    = 16.29:1  need>=4.5  PASS
  outlineVariant dark #354350 / surface #1d2834 =  1.47:1  need>=3.0  FAIL

6. ОТСУТСТВИЕ ФИЧ (grep)
  исчезающие сообщения    pat=disappearing|исчезающ|auto.?delete        matches=0
  просмотр один раз       pat=viewOnce|view_once|selfDestruct|secret...  matches=0
  push-канал              pat=firebase|fcm|apns|unifiedpush|webpush|... matches=0
  глобальный поиск        pat=searchAll|globalSearch|search_all         matches=0
  индикатор набора        pat=typing|печатает                           matches=0
  стикеры/GIF             pat=sticker|стикер|gif|карусел                matches=0
  группы/сообщества       pat=создать групп|new group|createGroup|...   matches=0
  опросы/групповые звонки pat=опросы|опросов|создать опрос|конференц... matches=0
  экспорт переписки       pat=exportChat|экспорт переписки|\.csv        matches=0
  ядро: исчезающие/один раз  matches=1 (только history_transfer.rs:574, поля отвергаются)

7. ТЕСТЫ
  тестовых файлов:                     63
  с textScaleFactor/textScaler:         5
    account_hub_inbox_test.dart: ['1.7']
    conversation_header_test.dart: ['1.3']
    layout_test.dart: ['1.3']
    messenger_tab_bar_test.dart: ['1.7']
    settings_hierarchy_test.dart: ['1.5']
  с 'contrast':                         0
  с 'Semantics':                        5

8. НЕМАППИРОВАННЫЕ КОДЫ СЕРВЕРА (grep по lib/)
  USER_NOT_FOUND          -> 1
  CONTACT_REQUEST_LIMIT   -> 1
  CHAT_REQUEST_LIMIT      -> 0
  ENROLLMENT_LIMIT        -> 0
  BLOB_SIZE               -> 0
  INVALID_ENVELOPE        -> 0
  DEVICE_NOT_PENDING      -> 0
  гейтов trustConfirmed != true в lib/: 9
  banner 'Перед отправкой сравните ключи': 1

9. ПОДПИСЬ К ВЛОЖЕНИЮ: достижим ли байтовый лимит 2048 при maxLength=256
  256 знаков x 1 байт (ASCII           ) =   256 байт  < 2048 ? True
  256 знаков x 2 байт (кириллица       ) =   512 байт  < 2048 ? True
  256 знаков x 4 байт (эмодзи/4-байтные) =  1024 байт  < 2048 ? True
  максимум байт при 256 знаках = 1024 < 2048 => байтовая проверка недостижима из поля ввода
  фактический предел подписи = 256 знаков (vs 4000 знаков у сообщения) = 0.064 от лимита сообщения
```

### Локальные файлы (локаторы уже приведены в тексте)

- `apps/client_flutter/lib/` — 77 файлов; ключевые: `native.dart`, `account_hub.dart`, `identity_comparison.dart`, `identity_qr.dart`, `history_transfer.dart`, `attachment_selection.dart`, `messenger_theme.dart`, `conversation_timeline.dart`, `linked_roster.dart`, `account_recovery.dart`, `vault_lifecycle.dart`, `private_call.dart`, `call_media.dart`, `linux_notifications.dart`, `android_notifications.dart`.
- `apps/client_flutter/android/app/src/main/kotlin/com/example/securemesh_client/MessageNotifications.kt:58`, `MainActivity.kt:70`.
- `apps/client_flutter/android/app/src/main/AndroidManifest.xml` — нет `<service>`, есть `<activity>`.
- `apps/client_flutter/windows/runner/profile_credential_channel.cpp:18`.
- `src/SecureMesh.Api/` — `PrivateBlobs.cs:32,66`, `Delivery.cs:44`, `MlsDirectory.cs:91,93,334`, `DeviceTrust.cs:36,39`, `DirectoryMigration.cs:13,19`, `GroupFoundingPending.cs:16-20`.
- `src/crypto_core/src/` — `history_transfer.rs:8,574`, `history_search.rs:7,46`, `lib.rs:947,1039`, `message_mutations.rs:18-25,52`.
- `src/key_directory/src/roster.rs:13`.
- `reports/autonomous-completion/20261212/UX_DOSSIER.md:131,133,143,192`, `COMPETITOR_FEATURE_MAP.md` (раздел 4).

---

## Не подтверждено / пробелы

- **Частота обращений не измерена.** Топ-10 — ранжирование по числу затронутых путей и жёсткости блокировки, а не по статистике поддержки. Метрик `тапы/секунды/ошибки` в проекте нет: `UX_DOSSIER.md:145` — «`NO_MEASURED_DATA`».
- **Интервью с пользователями не проводились**, тикетов поддержки в репозитории нет — топ-10 не подтверждён реальными обращениями.
- **`adb`/эмулятор/физические устройства отсутствуют** — `UX_DOSSIER.md:192`. Всё выше получено чтением кода и одним скриптом, не запуском приложения.
- **Скринридер не проверялся** — `UX_DOSSIER.md:131`. Утверждения о семантике ограничены статическим подсчётом `Semantics(`/`semanticLabel`.
- **Контраст посчитан по литералам** в `messenger_theme.dart` и `conversation_composer.dart`, а не снят с реальных пикселей. Полупрозрачности (`withValues(alpha:)`) в расчёт не входят; фактический контраст там может отличаться.
- **iOS/Windows-поведение уведомлений** установлено только отсутствием нативного канала (`grep -rn message_notifications ios windows` -> 0); как платформа ведёт себя при доставке без канала, кодом не проверено. macOS в сборке отсутствует (нет каталога `macos/`).
- **Не проверял end-to-end**: ответы сервера `CHAT_REQUEST_LIMIT`/`ENROLLMENT_LIMIT`/`BLOB_SIZE` (нужен запущенный стек), фактическое поведение `secret-tool`/`gdbus` на конкретном дистрибутиве.
- **Счётчики `Semantics(` и `IconButton` — статические**: 47 и 71 соответственно. Это не доказательство корректной озвучки: без `SemanticsTester` неизвестно ни дерево семантики, ни порядок фокуса.
- **`trustConfirmed != true` = 9 и `== true` = 23** — счётчик конкретного литерала, а не всех путей блокировки; например `drafts?.readyFor(...)`, `sending`, `attachments?.busy` в тех же условиях отключают кнопки независимо от доверия.
- **Файл результата не задан промптом** — имя выбрано по умолчанию `reports/autonomous-completion/20261212/UX_EVIDENCE_SUPPORT.md` (рядом с остальными отчётами программы). Это единственное допущение.

---

## Что бы проверить дальше

1. Запустить `flutter test` с `SemanticsTester`/`meetsGuideline(labeledTapTargetGuideline)` — сейчас таких проверок 0.
2. Прогнать контраст на реальных скриншотах тёмной темы: подозрение на `#2188c6`/белый (3.89:1) и на текст поверх `surfaceContainerHigh` в бабблах.
3. Поднять стек и воспроизвести `ENROLLMENT_LIMIT`, `CHAT_REQUEST_LIMIT`, `BLOB_SIZE`, `INVALID_ENVELOPE`: проверить, что именно видит пользователь (сейчас это общий fallback — `lib/account_hub.dart:520-521` и `lib/native.dart:1710`, `:3195-3197`).
4. Проверить `MessageEditDialog` на тексте >4000 символов: `maxLength` в диалоге нет, ядро режет по `src/crypto_core/src/lib.rs:1039`, и какой текст увидит пользователь при отказе — кодом не установлено.

---

## Поправки после независимой проверки оркестратора

Отчёт в остальном воспроизводим (хеш `53fc6b75…`, 277 строк, скрипт и его вывод
перезапущены, результат идентичен), но три числа при перепроверке не подтвердились.
Ниже — что именно и почему, чтобы этот файл не цитировался с неверными числами.

| Утверждение в отчёте | Проверка | Факт |
|---|---|---|
| «50 из 83 строк-ошибок без next-step» (`:76`, `:190`) | словарь глаголов не включал «Введите», «Повторить», «Заново», «Подождите», «Включите»; 6 из 83 — не ошибки, а заголовки и подписи (`account_hub.dart:1258` «Создать новую заявку, если срок истёк», `:1918` и `contact_blocks.dart:127` «Заблокированные аккаунты», `native.dart:3251` «Исходное сообщение недоступно», `video_message.dart:628` «Пауза недоступна», `voice_note.dart:345` «Смена скорости недоступна») | **41 из 77** |
| «IconButton без tooltip/label: 0» (`:184`) | подтверждено независимым пересчётом | **0** — верно; но сравнение «47 `Semantics(` против 67 `IconButton(`» в первой версии задачи было неверным: 47 включало `ExcludeSemantics(`, а всего `IconButton(` — 71 |
| «Подпись к вложению: maxLength 256 при байтовом валидаторе 2048 — отказ немой» (блок 9) | 256 знаков дают максимум 1024 байта (4 Б/символ), то есть байтовый порог 2048 недостижим, а `maxLength` показывает стандартный счётчик | порог не достигается; «немого отказа» нет |

Дополнительно проверено и подтверждено: пять серверных кодов
(`CHAT_REQUEST_LIMIT`, `ENROLLMENT_LIMIT`, `BLOB_SIZE`, `INVALID_ENVELOPE`,
`DEVICE_NOT_PENDING`) действительно отсутствуют в клиенте — 0 совпадений в `lib/`
против 1–2 в `src/SecureMesh.Api/`.

Опровергнуто: утверждение, что `approveDevice` молчит при несовпадении ключей.
`compare()` (`account_hub.dart:558-599`) ставит `actionError` при смене ключа, а
диалог `compareDeviceKey` (`identity_comparison.dart:21-131`) показывает «Код
принадлежит другому устройству» (`:82`) и блокирует «Подтвердить» (`:123`).
Немой путь остаётся только при повреждённом payload (`parts.length != 8`).

Что подтвердилось и стало задачами: #41 (коды без текста), #42 (срок заявки,
ручной GUID), #43 (ошибки без следующего шага), #44 (правка >4000 символов).
