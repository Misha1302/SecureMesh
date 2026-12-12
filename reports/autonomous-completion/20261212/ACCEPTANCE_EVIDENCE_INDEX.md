# Acceptance / evidence index — кандидат `284416a`

Индекс собран из фактических матриц в дереве на 12 декабря 2026 и из прогона `make verify`, чьи квитанции лежат в `reports/evidence/`. Он не заменяет матрицы: каноническим остаётся статус AT/V2/V3, здесь — сводка и ссылки на реальные команды.

## Кандидат

| Поле | Значение |
|---|---|
| Worktree | `/home/micodiy/SecureMesh/.local/mass-launch` |
| Ветка | `mass-launch/integration-20261211` |
| HEAD до программы | `07477a24048f2c663702e895bfe02fb93641c588` |
| Гейт прогнан на | `284416a89b86d5c4dc030e1b1eb1735f67e7b42a` (отчёты закоммичены поверх; docs-only коммиты продуктовый код не меняют) |
| Baseline | `d5f89787b63055036c0d47c3ddf757e8188b5f89` |
| Коммитов от baseline | по `git log --oneline d5f8978..HEAD` (счётчик растёт с каждым коммитом, поэтому не выписан литералом) |
| Опубликовано на remote | нет |

## Состояние приёмки (канонические матрицы, не процент готовности)

| Реестр | Всего | PASS | NOT_RUN | Прочее |
|---|---:|---:|---:|---|
| AT (V1) | 40 | 26 | 12 | 2 `INSUFFICIENT_EVIDENCE` |
| V2 | 20 | 2 | 17 | 1 `BLOCKED` |
| V3 full | 81 | 8 | 71 | 2 `BLOCKED` |

Это состояния приёмки, а не доля реализованных функций. Отдельно: базовая спецификация содержит 44 V3 + 37 addenda + 22 SEC; строка «V3 full: 71 open» из `reports/evidence/v3-acceptance-gate.txt` включает PQ и NET-T.

## `make verify` на этом кандидате

```
87 групп; 84 exit 0; 3 отказа
```

Замер — полный прогон на `284416a`, вывод `/tmp/opencode/verify10.log`, квитанции
в `reports/evidence/` (UTC-штампы 06:26:53). Трёхотказный результат совпал с
предыдущим прогоном `verify9` на `6fff234` — оба 87/84/3, — но цитируются
квитанции того прогона, который закоммичен. Три отказа — все
содержательные гейты приёмки; ни одного отказа оснастки.

| Группа | Квитанция | Причина | Закрывается локально? |
|---|---|---|---|
| `acceptance-gate` | `reports/evidence/acceptance-gate.txt` | 14 AT P0/P1 не PASS (`AT-018:NOT_RUN`, `AT-021:INSUFFICIENT_EVIDENCE`, …) | нет — нужны физические устройства, аудит, admin-поверхности |
| `v2-acceptance-gate` | `reports/evidence/v2-acceptance-gate.txt` | независимый аудит / owner public launch `BLOCKED`, `PRODUCTION_APPROVED=false` | нет — внешняя сторона |
| `v3-acceptance-gate` | `reports/evidence/v3-acceptance-gate.txt` | 71 открытая строка V3 full | нет — iOS/Windows/аудит |

Отдельно: `native-network-report` — **6/6 observed trials pass** на этом же
кандидате (`reports/NATIVE_2G_REPORT.md`).

Сравнение с прогоном до программы (`/tmp/opencode/verify_run.log`): прогон не дошёл
до конца — 37 групп и **20 отказов**, включая падение API на закрытом порту БД
(`smoke`, `delivery`, `linked_device`, `migrations`, `account_removal` и др.),
`p0_inventory` и форматирование Rust. Числа «80/86» из более ранней редакции этого
документа не подтверждены сохранившимся логом и здесь не используются.

## Дефекты квитанций, исправленные в этой программе

Отдельно от продуктовых дефектов, потому что именно они делают свидетельства
недостоверными даже при зелёном прогоне.

| Квитанция | Что было не так | Исправление |
|---|---|---|
| `reports/evidence/diagnostic-secrecy.txt` | `marker_matches` и `raw_console_scopes` печатались **литералами** `0`, а не измерением; квитанция не могла показать иное значение даже при сломанном сканере | оба счётчика вычисляются (`marker_matches_by_source` по 4 источникам, счётчик событий со `Scopes`); негативный контроль «подсаженная канарейка → найдена» выполнен |

## Что закрыто этой программой

| Дефект | Было | Стало | Доказательство |
|---|---|---|---|
| `verify.sh` не читал `.env` | все API-тесты бились в закрытый `127.0.0.1:55438`, API падал с `-6` | порты берутся из `.env` (`55611`/`51611`/`58611`) | `reports/evidence/smoke.txt`, `health-approval.txt`, `device-enrollment.txt` — exit 0 |
| Форматирование `crypto_core` | `cargo fmt --check` exit 1, 2 файла | exit 0 | `reports/evidence/rust-format.txt` |
| Анализатор Flutter | 4 замечания | `No issues found!` | `reports/evidence/flutter-check.txt` |
| Устаревший P0-индекс | проверялся после `--write` в том же прогоне, то есть не мог упасть | коммитнутый индекс проверяется **в начале** прогона, `--write` — в конце; подмена индекса ловится (контроль 1 в `NEGATIVE_CONTROLS.md`) | `p0-inventory.txt`, `p0-inventory-tests.txt` — exit 0 |
| DM Dart handoff | `dart: command not found`, затем `Fixture did not open` | полный PASS: WSS/HTTPS записи, потеря ACK, отказ при блокировке; в CI нет `.local/flutter` и `.env` — оба теперь необязательны | `reports/evidence/directory-handoff.txt` |
| `linked_device` рвал прогон после PASS | `dropdb` без `--force` падал на ещё закрывавшемся backend | `dropdb --force` для собственной одноразовой БД | `reports/evidence/native-*.txt` |
| `relay_custody` падал только в полном прогоне | `try_lock` на процессно-глобальном реестре отдавался как «профиль занят» | реестр берётся `lock()`; проверка профиля по-прежнему `try_lock` | `NEGATIVE_CONTROLS.md`, п. 5 |
| Сборка API недетерминирована | git-SHA в `AssemblyInformationalVersion` **и** SourceLink в PDB; каждый коммит менял хеш DLL, гейт провенанса был невыполним | обе причины отключены и измерены; 4 сборки через 3 коммита — один хеш | `NEGATIVE_CONTROLS.md`, п. 6 |

## Где смотреть доказательства

| Вопрос | Файл |
|---|---|
| Новые квитанции | `reports/evidence/<label>.txt` на каждый `check` в `scripts/verify.sh`; скрипт содержит 89 проверок, из них 87 выполняются на этой машине, а 2 (`rustsec-tool`, `flutter-sdk`) — это fallback-ветки «toolchain отсутствует», которые как раз и не должны срабатывать. Каждая квитанция несёт UTC, команду и exit code |
| Сырые сетевые записи | `reports/evidence/native-netem-<profile>-<seed>-200.json` |
| Индекс P0 с хешами | `reports/P0_INVENTORY.json` |
| Матрицы | `reports/ACCEPTANCE_MATRIX.csv`, `reports/V2_ACCEPTANCE_MATRIX.csv`, `reports/V3_ACCEPTANCE_MATRIX.csv` |
| Противоречие по `PRODUCTION_APPROVED` | `OWNER_REQUIREMENT_CONFLICT.md` |
| Открытая очередь | `../PLAN.md`, `NEXT_ACTION.md` |

## Чего в индексе нет

- Независимого аудита безопасности: в этой среде его нет, локальное ревью аудитом не считается.
- Физических Android/iOS устройств и подписанных магазинных сборок.
- Внешней платформенной квалификации Windows/iOS.
- Планового блэкаута 60 с, SIGKILL, отказа БД и конкурирующего медиа в одном комбинированном профиле.

Эти пункты остаются `BLOCKED_EXTERNAL` или `NOT_RUN` в соответствующих матрицах и не переклассифицируются здесь.
