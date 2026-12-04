# Диагностика доставки и защита журналов

На `90e073b` нативный контроллер сохранял одиночную ошибку для повторной передачи в UI, `receiptError` и агрегаты транспорта. По ним нельзя восстановить предыдущие операции после потери связи. API включает JSON Console, для ошибок Npgsql явно журналирует только тип, SQLSTATE и признак временной ошибки. Шаблон nginx пишет статус и длительность, отключает обычные error-сообщения ниже crit. Эти настройки относятся к шаблону и коду приложения. [Program.cs](../../src/SecureMesh.Api/Program.cs) · [конфигурация ingress](../../deploy/reverse-proxy.conf.template)

В этой ветке `NativeDelivery` хранит до 64 событий в памяти активного профиля. При ошибке отправки, sync, receipt или чтения очереди сохраняет ограниченный снимок, включая сбой. Предыдущий снимок заменяет следующий сбой. Время указывается в целых секундах от открытия контроллера. Поля ограничены перечислениями операции и результата. Пользователь открывает последний снимок в **Настройки → Дополнительно → Последняя ошибка доставки**. Закрытие контроллера, в том числе при блокировке профиля, стирает журнал и запрещает поздним callback повторно его наполнить. Передача, запись на диск и сквозной идентификатор пользователя отсутствуют. При аварийном завершении процесса снимок также исчезает. [Реализация](../../apps/client_flutter/lib/delivery_diagnostics.dart) · [вызовы из реальной доставки](../../apps/client_flutter/lib/delivery_client.dart)

| Объект | Проверенное свойство | Граница результата |
|---|---|---|
| Нативная доставка | `flutter test --no-pub test/delivery_diagnostics_test.dart test/list_delivery_test.dart` — 3/3 PASS. Проверены вытеснение, снимок до сбоя, закрытие, общий цикл доставки и отказ sync с синтетическим маркером в имени чата, курсоре и коде ответа. В снимке оказывается только `syncFailed service`, ошибка остаётся доступной вызывающему коду | Relay и crypto подменены, проверяется именно контракт диагностики. Операционная система, процесс API, дампы и PWA этим тестом не охватываются |
| Нативный код и настройки | `flutter analyze --no-pub lib/delivery_diagnostics.dart lib/delivery_client.dart lib/native.dart test/delivery_diagnostics_test.dart` — PASS (4 файла) | Расширенный прогон с прежними тестами компоновки и настроек (добавлены `test/layout_test.dart test/settings_hierarchy_test.dart`) — 11/11 PASS. Физический экран с этим диагностическим снимком не квалифицирован |
| Reverse proxy и API | `tests/integration/nginx_private_blobs.py::check_request_logs` проверяет канареечный путь/query, отказы 404/413, stdout/stderr прокси и лог приложения. Старый результат зафиксирован в `reports/PRODUCT_HANDOFF_RU.md` | Текущий полный развёрнутый ingress, системный журнал и внешние коллекторы — INSUFFICIENT_EVIDENCE. Проверять итоговый конфиг, включая наследуемый error_log |
| Исходники / репозиторий | Локальный `python3 scripts/scan_secrets.py` — PASS, 947 текстовых файлов на момент проверки, 0 совпадений трёх шаблонов | Шаблоны ловят лишь отдельные формы PEM/AWS/GitHub. Это не проверка crash dumps, произвольных токенов и истории Git |
| Chromium PWA и API | Итоговый прогон `tests/pwa/live_browser.py --browser chromium` завершился с 0. Проверены маркеры синтетических паролей, access/refresh токенов, сообщения и черновика в Kestrel stdout/stderr, console и weberror двух основных контекстов. Положительный контроль подтвердил работу захвата console | ОС, дампы, архивная вкладка и внешние коллекторы остаются отдельными источниками. [Сравнение](BEFORE_AFTER_COMPARISON.md) |
| Android UIAutomator / ADB оснастка | В реальном прогоне снимок accessibility-дерева завершился `TimeoutExpired`, который выбрасывал исключение с аргументами команды и прерывал ожидание. Три новых регрессии ловят попадание синтетического ввода/искомого текста в traceback и обрыв повторного чтения UI. На исходной оснастке 3 теста не прошли, после правки `python3 tests/android/test_android_ui.py` — 3/3 PASS | Повторять можно только чтение снимка в пределах срока; ввод и нажатия выполняются один раз. Фактический сбой был при чтении дерева, факт раскрытия реального пароля не установлен |
| GUI harness, трассы, crash reporting | `tests/redact_ui_log.py` скрывает строки VM service/DevTools; `ulimit -c 0` в части тестовых оболочек | Сквозные тесты полей пароль/токен/личный текст по всем включённым каналам на каждой ОС — NOT_RUN. Переходы браузера, серверные метрики/трейсы и нативные медиа не входят в текущий ring |

**Критерий для RC.** Выделить отдельный синтетический маркер на каждую категорию данных, выполнить один штатный и один ошибочный сценарий и осмотреть только временные данные собственного стенда. Проверить поля JSON и значения, browser console, кеш аварийных отчётов, собственный лог ОС, трассы прокси и CI-артефакты. Положительный контроль положить в отдельную тестовую копию артефакта, удостовериться, что сканер его видит, удалить копию. Публиковать только перечень источников, счётчики и итог. Нужны агрегированные ошибки транспорта и насыщение очередей без username, URL, ID участников и других высококардинальных меток. Производственный сбор клиентских данных требует отдельно принятого срока хранения и пользовательского контроля.

## AT-021. Регистрация и отказ PostgreSQL

На `dd24cebe6a281274079e6c4171c1cb9989e804b3` проверен путь от регистрации через Kestrel до PostgreSQL и журналов обоих процессов. Использованы Linux x86_64, .NET SDK 10.0.115, Python 3.14.10 и одноразовый PostgreSQL из образа с digest `sha256:665dc7b37ac52a17e298511414c21d23ffa4e6a6ef6225b3e5d59c7afb35e994`. SHA-256 тестового `SecureMesh.Api.dll` — `fb4709f986be53ee8ad41a29d112b70953b7c23eb480ac3d563da570db7be666`.

Регистрация вернула 202. После остановки выделенного контейнера запрос вернул 503 и код `STORAGE_UNAVAILABLE`. В 14 JSON-событиях API найдено одно структурированное предупреждение об отказе хранилища с типом, SQLSTATE и признаком временной ошибки. Запись об остановке PostgreSQL подтвердила захват второго источника. Проверены stdout/stderr API (3921/0 байт) и PostgreSQL (2348/2088 байт). Совпадений 0 по семи категориям — имя, почта, пароль регистрации, синтетические значения bearer и query, пароль тестовой БД, фактическое значение сгенерированного тестового ключа Data Protection. Все семь положительных контролей сканера сработали. Сырые журналы и ключ находились в одноразовом контуре.

Воспроизведение из корня проекта:

```sh
docker pull postgres:17-bookworm@sha256:665dc7b37ac52a17e298511414c21d23ffa4e6a6ef6225b3e5d59c7afb35e994
dotnet build src/SecureMesh.Api -p:RestoreLockedMode=true
python3 -B tests/integration/diagnostic_secrecy.py
```

Команда завершилась с 0. Для полной AT-021 остаётся проверить каналы аварийной диагностики клиентов, дампы ОС и фактически подключённые внешние коллекторы на подписанном кандидате. Положительные и отрицательные исходы клиентской доставки с личным текстом и токенами покрываются отдельными сценариями в таблице выше.

### Проверка границы JSON console на интеграционном кандидате от 4 декабря

На ревизии `dd3f60e4e53785500897a792bb9e2db34f8052ea` штатный `python3 -B tests/integration/diagnostic_secrecy.py` завершился с кодом 0. Повтор с включённым `Logging__Console__FormatterOptions__IncludeScopes=true` подтвердил три ASP.NET scope в предупреждении хранилища, включая полный путь тестового запроса регистрации. Для маршрутов с параметром username такое свойство раскрывает идентификатор через путь. В штатном тесте регистрации ни один из семи маркеров в журнале не обнаружен при обеих настройках. В отчёт сохранены только агрегаты.

| API и конфигурация | Событий JSON | Байт stdout/stderr API | Байт stdout/stderr PostgreSQL | HTTP | Совпадений |
|---|---:|---|---|---|---:|
| dd3f60e, штатный formatter | 13 | 3702 / 0 | 2348 / 2088 | 202, 503 | 0 |
| dd3f60e, IncludeScopes=true | 14 | 4512 / 0 | 2348 / 2088 | 202, 503 | 0 |
| 65f88ab, IncludeScopes=true | 11 | 3268 / 0 | 2348 / 2088 | 202, 503 | 0 |

Регрессия требует отсутствия сырых scopes во всех JSON-событиях и одного структурированного предупреждения с типом, SQLSTATE и признаком временной ошибки. На предыдущей DLL проверка завершилась с кодом 1 по условию сырых scopes. На `65f88ab42f6bc1d2290a6304fbe12e65cba77936` закреплена политика JSON formatter. После сборки на самом коммите повтор завершился с кодом 0, все семь положительных контролей сканера прошли, сырых scopes было 0. SHA-256 Debug DLL на исходной ревизии — `3f9f94997afe59fdf3fb1d61957f8d64c967466884c65d1ab521e0b0315d612c`, на исправленной — `f360ec66b3529bf87a04285fc7ef45c9a01355192e1632ce005962957f9d721a`.

Окружение: .NET SDK 10.0.115, Docker 29.10.1, закреплённый образ PostgreSQL 17 из `tests/integration/readiness_recovery.py`. Обе сборки `dotnet build src/SecureMesh.Api -p:RestoreLockedMode=true` дали 0 ошибок и предупреждений. Для каждого запуска использовались собственный контейнер PostgreSQL и публикация только на loopback. У Docker с internal bridge хостовый probe не получил соединение. Итоговые измерения сделаны на отдельно именованном bridge с привязкой порта 127.0.0.1. После проверок контейнеры, тома теста и сети удалены. API слушал loopback, SMTP-порт был зарезервирован без слушателя. Аварийные дампы ОС, клиентские crash-сборщики и внешние коллекторы остаются за пределами этой проверки AT-021.

### Linux release process, 4 December 2026

The GTK release launcher sets the kernel dumpable flag to zero before creating the application. This covers the full process when SQLCipher is unlocked. Linux may pass a process image to a pipe collector even with a zero core size limit. [Linux prctl](https://man7.org/linux/man-pages/man2/PR_SET_DUMPABLE.2const.html) · [core(5)](https://man7.org/linux/man-pages/man5/core.5.html)

The control and candidate ran as UID 1000 in the same offline Ubuntu container with an isolated D-Bus service and Xvfb. Both opened a disposable profile, reacted to system lock, and reopened the same profile. The previous runner failed the new procfs-ownership check before any crash was induced. Rebuilding the changed release launcher with the existing bundle and CMake flags produced SHA-256 `74b566a3d570d67e86e4676007be0fe146186d3de46d19cacf58520dfcb79d55`. The test observed root-owned process status and termination by SIGABRT with kernel status CLD_KILLED. The test read only procfs file metadata. Set `SECUREMESH_TEST_DUMP_POLICY=1` when running `tests/gui/linux_screen_lock.py` on a release bundle. The desktop CI performs the check on a fresh packaged build. External crash SDKs, privileged collection and other OSes still require evidence.
