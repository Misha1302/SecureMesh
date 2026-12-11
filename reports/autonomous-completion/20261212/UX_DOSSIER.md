# UX dossier — SecureMesh client, кандидат `3a8b453`

Досье фиксирует то, что реально отрисовано и проверено, и отдельно — то, что не проверено. Скриншоты в `reports/evidence/native-messenger-ux/` получены Flutter-тестом `tool/messenger_capture_test.dart`, а не макетом и не браузерной имитацией.

## Baseline и результат

| Срез | Что видно | Файлы |
|---|---|---|
| До (`12c2ecf`) | Список чатов и переписка без папок, без строки поиска, без выбора нескольких чатов | `before/inbox.png`, `before/conversation.png` |
| После (текущий кандидат) | Список чатов со строкой поиска и папками, переписка с цитатой ответа и закреплённым сообщением, нижняя панель на 4 вкладки, меню сообщения по долгому нажатию, круговая видеозапись с предпросмотром | `after/*.png` |

Мобильный срез: рабочая область 390 × 844 dp, снимок 780 × 1688 px, тёмная тема, русские подписи, шрифты Roboto/Material Icons из SDK, рабочая область заканчивается перед системными панелями Android.

Desktop: 1280 × 800 и 760 × 800 px, проверены обе ширины, поиск, очистка строки, папка «Работа», переход в контакты и обратно. Windows проверяется тем же виджетным стендом с подстановкой Roboto; **системные шрифты и нативную сборку на Windows надо проверять на Windows**.

## Сценарии, покрытые кадрами и тестом

| Экран | Кадр | Что проверяет тест |
|---|---|---|
| Список чатов | `after/inbox.png` | 10 вымышленных контактов, порядок, последнее сообщение |
| Переписка | `after/conversation.png` | цитата ответа, закреплённое сообщение, границы панелей |
| Контакты | `after/contacts.png` | переход по нижней панели |
| Настройки | `after/settings.png` | иерархия настроек |
| Профиль | `after/profile.png` | собственный профиль |
| Профиль собеседника | `after/contact-profile.png` | открытие из списка чатов |
| Выбор нескольких чатов | `after/inbox-selection.png` | режим выбора |
| Меню сообщения | `after/message-menu.png` | долгое нажатие, состав действий |
| Круговая запись | `after/video-recording.png` | кнопка камеры |
| Предпросмотр записи | `after/video-review.png` | «Стоп» → перемотка |
| Заблокированное сообщение | `after/held-message.png` | меню действий на удержанном сообщении + баннер «Сохранено на устройстве. Состав чата изменился» |

FFmpeg генерирует четырёхсекундную таблицу `testsrc2`; тестовые драйверы камеры и декодера показывают кадры из этого файла. **Физическая камера и микрофон требуют запуска на устройстве.**

## Воспроизводимость кадров (проверено в этой программе)

Документированная ниже команда **падала** на этом кандидате до коммита `3a8b453`:

```
Expected: exactly one matching candidate
  Actual: _TextWidgetFinder:<Found 0 widgets with text "Алина Соколова": []>
```

Причина не в вёрстке: коммит `17e607c` добавил в каждый refresh вызов
`crypto('observe_message_blocks')`, а `FixtureStore` в capture-тесте не знал этот
op и бросал `StateError` → `CryptoFailure` → баннер «Не удалось обновить аккаунт»
→ инбокс рисовал логины (`alina`, `misha`) вместо имён. Фикстура теперь отвечает
`{}`, как ядро при отсутствии trusted handoff owner (`src/crypto_core/src/nearby.rs:271`).

После починки оба варианта проходят, и **все перегенерированные кадры побайтово
совпали** с закоммиченными (`after/*.png`, `desktop-linux*.png`) — то есть снимки
актуальны, а не устарели. Единственное отличие: появился 11-й кадр
`held-message.png`, ранее не описанный в таблице; он добавлен.

| Проверка | Результат |
|---|---|
| `flutter test tool/messenger_capture_test.dart` (android) | PASS, 30 с |
| то же с `MESH_CAPTURE_DESKTOP=1` (linux + windows variants) | PASS, 32 с |
| `flutter analyze tool/messenger_capture_test.dart` | `No issues found!` |
| Байтовое сравнение с закоммиченными | 12/12 существующих кадров SAME; сгенерирован 1 новый (`held-message.png`) |

## Что реально есть в коде (проба по `lib/` и `test/`)

Наличие файла — не доказательство качества, но доказательство существования поверхности. Проверено `grep` по `apps/client_flutter/lib` и `test`.

| Возможность | lib | test | Замечание |
|---|---:|---:|---|
| Ответ с цитатой | да | 5 файлов (`replyTo`) | — |
| Редактирование сообщения | да | 3 файла | `conversation_mutation_actions_test.dart`, `conversation_mutation_drafts_test.dart`, `conversation_android_menu_test.dart` |
| Удаление для участников | да | 1 | — |
| Реакции | да | 5 файлов | — |
| Закрепление на устройстве | да | 1 | локальное, не серверный pin |
| **Пересылка** | **нет** | **нет** | **функциональный пробел против всех конкурентов** |
| Папки чатов | да | 2 файла | `account_hub_inbox_test.dart`, `chat_organization_test.dart` |
| Поиск по истории | да | 4 | — |
| Голосовые | да | 1 | — |
| Круговое видео | да | 2 | — |
| Личный звонок | да | 3 | relay-поверхность |
| Вложения | да | 9 | — |
| Публичный канал | да | 1 | — |
| Комментарии | да | 1 | — |
| Блокировка | да | 1 | — |
| Жалобы | да | 4 | — |
| Транскрипция | да | 3 | — |
| Черновики | да | 7 | — |
| Обои чата | да | 1 | — |
| Passkeys | да | 1 | — |
| Сверка ключей | да | 2 | QR + сравнение |
| Мультидевайс | да | 1 | — |
| Отображаемое имя | да | 1 | — |
| Аватар | да | 2 | — |
| Nearby | да | 1 | — |
| **Защита от скриншотов** | Android: да | — | `MainActivity.kt:38` ставит `FLAG_SECURE`; Linux/Windows-эквивалента нет |

## Accessibility

| Что проверено | Как | Ограничение |
|---|---|---|
| Масштаб текста | `layout_test.dart` прогоняет регистрацию/вход на 320 dp при `textScaleFactor` 1.3 | только формы входа, не переписка |
| Семантика владения сообщением | `UI_REVIEW.md`: `Semantics` для своих/чужих сообщений | не покрывает все виджеты |
| Live region для очереди | добавлено в UI-ревью | не проверено с TalkBack/VoiceOver |
| EN/RU | кадры и тесты на обоих | нет проверки полноты перевода строк |
| Скринридер | **не проверялся** | нет TalkBack/VoiceOver в этой среде |

`AT-031` требует «login/chats/communities/profile/settings/admin, RU+EN, light/dark, automated UI checks». Фактически покрыты login/chats/profile/settings на Linux-виджет-стенде; **communities, admin и полноценные a11y-проверки отсутствуют** — поэтому статус `NOT_RUN` в матрице честен, и эта программа его не повышает.

## Метрики

| Метрика | Значение | Источник |
|---|---|---|
| Размеры, на которых проверен layout | 320, 390, 760, 1280 dp | `layout_test.dart`, capture-тест |
| Время редактирования кода/тестов | не измерялось | — |
| Число действий до отправки сообщения | **не измерялось** | нет устройства и UI-автоматизации |
| Ошибки пользователя | **не измерялось** | — |
| Контраст | не измерялся систематически | цвета заданы явно в `messenger_theme.dart` |

Прямо: пооперационные UX-метрики (`тапы`, `секунды`, `ошибки`) в этой программе **не получены**. Их отсутствие — не «0», а `NO_MEASURED_DATA`.

## Расхождение, найденное в этой программе

`.impeccable/design.json` (сгенерирован `2026-11-18T20:55:58Z`) утверждает: «the **green** seed supplies continuity across light and dark themes». Фактическая тема в `apps/client_flutter/lib/messenger_theme.dart:15` использует `seedColor: const Color(0xff3390ec)` — синий, и коммит `72858f4` перевёл интерфейс на Linux/Telegram-референс. Досье дизайн-системы устарело относительно кода. Это не UX-дефект продукта, но вводящий в заблуждение артефакт.

## Ограничения досье

- Все кадры — Flutter widget-стенд, не нативное окно на реальном Linux/Windows/Android.
- Нет физического устройства, `adb` отсутствует, эмулятор не запускался.
- Нет TalkBack/VoiceOver, нет проверки системных шрифтов вне Linux.
- Не проверялись группы/сообщества и admin-поверхности как единый сценарий.

## Как воспроизвести

```sh
cd apps/client_flutter
export FLUTTER_ROOT=/home/micodiy/SecureMesh/.local/mass-launch/.local/flutter
"$FLUTTER_ROOT/bin/flutter" pub get --enforce-lockfile
export MESH_CAPTURE_EMOJI_FONT="$(fc-match -f '%{file}' 'Noto Color Emoji')"
export MESH_CAPTURE_MONO_FONT="$(fc-match -f '%{file}' monospace)"
MESH_CAPTURE_SECTIONS=1 \
MESH_CAPTURE_DIR="$PWD/../../reports/evidence/native-messenger-ux/after" \
  "$FLUTTER_ROOT/bin/flutter" test --no-pub --reporter expanded tool/messenger_capture_test.dart

MESH_CAPTURE_DESKTOP=1 \
MESH_CAPTURE_DIR="$PWD/../../reports/evidence/native-messenger-ux/after" \
  "$FLUTTER_ROOT/bin/flutter" test --no-pub --reporter expanded tool/messenger_capture_test.dart
```
