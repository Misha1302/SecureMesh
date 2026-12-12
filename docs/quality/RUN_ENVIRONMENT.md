# Воспроизведение и границы данных

GitHub default branch — main (59d5e752c980c612943c0863d3d47cb788cb9f87). Проверялся опубликованный продуктовый срез PR №5, 90e073bb5ceaa7f927df2900930737539c694023. Локальные копии владельца содержали дополнительные коммиты и незакоммиченные изменения. Все новые продуктовые изменения выполнены в отдельном клоне. Обозначение c22ef10 относится к коммиту реализации доставки и диагностики. Последующие коммиты дополняют испытания, CI и отчёты. Кандидат для публичного распространения не подписывался.

.NET SDK 10.0.115, locked NuGet, cargo +1.94.1 и Cargo.lock, Flutter SDK из scripts/install-flutter.sh с проектным pubspec.lock, Python venv с grpc_tools, docker-compose.yml и локальный Mailpit. Сначала приложение собиралось командой `dotnet build src/SecureMesh.Api -p:RestoreLockedMode=true`. Rust собирался из checkout с кэшем зависимостей и обязательной перекомпиляцией изменённых целей. База и кандидат использовали один и тот же backend/crypto binary для измерений netem, их хеши есть в evidence. Flutter tests — штатный каталог test, вход через flutter test --no-pub. [Версии проекта](../../global.json) · [Подготовка Flutter](../../scripts/install-flutter.sh)

На этом хосте стандартные порты уже использовались. В одноразовой копии тестового harness адрес PostgreSQL перенесён с 55438 на 56438, Mailpit HTTP с 58028 на 59028, SMTP с 51028 на 52028. Compose project quality1130, subnet 10.239.221.0/28, netem gateway 10.239.221.1. Настройки относятся только к контейнерам и адресам тестовых сценариев. Тестовые пароли и локальный TLS-сертификат создавались заново. PostgreSQL и почтовый ящик между некоторыми наборами переиспользовались, сценарии с database() создавали свои базы. Серии PWA дополнительно выполнялись на выделенных PostgreSQL и Mailpit. Тест остановки PostgreSQL всегда создаёт и очищает собственный контейнер. На выделенном runner следует использовать стандартные адреса из неизменённого checkout. Для Release Candidate нужны отдельные runner и свежие зависимости на серию.

```sh
cargo +1.94.1 test --locked --manifest-path src/crypto_core/Cargo.toml
cargo +1.94.1 test --locked --manifest-path src/key_directory/Cargo.toml
(cd apps/client_flutter && ../../.local/flutter/bin/flutter test --no-pub test)
node tests/pwa/messenger_transport.mjs
python3 tests/integration/readiness_recovery.py
```

Для последней команды сначала загрузите закреплённый в docker-compose.yml образ PostgreSQL. Испытание использует локальный образ. Подробные команды браузерного стенда содержатся в .github/workflows/pwa.yml. Raw stdout, профили, локальные TLS-ключи, содержимое БД, письма, clipboard и сведения тестовых устройств исключены из публикуемого набора. Сводки содержат exit code, безопасные агрегаты и ограничения. Тестовые отчёты с других SHA имеют историческое значение.

CI приватного репозитория методологии остановлена GitHub до выдачи runner из-за состояния billing/spending limit. Локальные примеры и тесты валидатора прошли. [Аннотация задания](https://github.com/Misha1302/Product-Engineering-Standards/actions/runs/46312545505/job/141502011002)

Попытка местной Linux release-сборки в прежнем образе GUI-builder остановилась в CMake из-за отсутствия Cargo внутри этого образа. В промежуточном desktop workflow сборка Linux прошла. Это разные среды. Полный Android ↔ Linux сценарий на подписанных клиентах остаётся без подтверждения.
