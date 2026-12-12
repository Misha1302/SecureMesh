# Обновление зависимостей каталога ключей

Исходный коммит 8b404d0 использовал curve25519-dalek 4.1.3 в AKD и Ed25519. На одном снимке RustSec de4a3c7e9234de943aab02d2def9a317873c6dc4 аудит исходного lockfile нашёл RUSTSEC-2026-0620 и завершился с кодом 1. После обновления во всех трёх Cargo.lock — каталога, основного клиента и браузера — сканер нашёл 0 уязвимостей, exit 0. Для каталога осталось предупреждение о сопровождении proc-macro-error2 2.0.1 (RUSTSEC-2026-0173). Исключения для сканера не добавлены. [RustSec](https://rustsec.org/advisories/RUSTSEC-2026-0620.html) · [Снимок базы](https://github.com/RustSec/advisory-db/tree/de4a3c7e9234de943aab02d2def9a317873c6dc4)

## Выбор и сопровождение

Официальный AKD 0.13.0 и его upstream-ревизия 43a60cc требуют curve25519-dalek 4.x. Каталог использует локальную копию akd_core из опубликованного пакета 0.13.0 с собственным обозначением 0.13.0+securemesh.1. Все исходники, определения protobuf и тестовые векторы совпадают с опубликованными побайтно. Изменены зависимости в манифесте. Обе прямые зависимости Ed25519 используют 3.0.0, во всём графе одна копия curve25519-dalek 5.1.0. Для VRF upstream использует конструктор Scalar::from_bits. Соответствующая возможность включена только у curve25519-dalek. Проверка графа Cargo также отвергает включение legacy_compatibility у ed25519-dalek, поскольку это меняет правила проверки подписей. [Upstream](https://github.com/meta/akd/tree/43a60ccf7dfdd8f4b628186410e871192adaf65b/akd_core)

CI сверяет SHA-256 исходного архива ce56523cc567545912841354a5efe22db939f87eb4e817372466491c7845053f, точный набор из 30 файлов, две лицензии и допустимые поля TOML. Для x86_64-unknown-linux-gnu CI читает cargo metadata --locked, проверяет фактический путь манифеста akd_core, источники и версии зависимостей, их связи и включённые возможности Dalek. Регрессия через временную конфигурацию Cargo выбирает вторую копию тех же исходников и проверяет отказ проверки происхождения. При выходе совместимого официального AKD следует вернуть registry-зависимость и повторить тесты ниже. До этого нужно отдельно просматривать новые сообщения о безопасности upstream AKD и Dalek, включая изменения в проверке доказательств.

## Совместимость и границы результата

Испытания прошли на Linux x86_64 с Rust 1.94.1. Исходная и обновлённая сборки прошли все 30 тестов каталога. Отдельно прошли 68 upstream-тестов, включая известные ECVRF-векторы для ключей, nonce, доказательств и результатов. Постоянная регрессия в src/key_directory/tests/witness_cli.rs сравнивает байты публичной конфигурации, обоих корней и трёх голосов и применяет прежнее доказательство к настоящему клиентскому хранилищу. Два release-бинарника дополнительно открывали копию прежнего журнала SQLite, принимали её сохранённый голос и попеременно выполняли provision/vote и повтор. Во всех сочетаниях результат совпал с прежним голосом. Схема БД, формат голосов и порог 3 из 4 сохранены.

| SHA-256 | До | После |
|---|---|---|
| Cargo.lock каталога | 1b4d1cc91056ef7f77ddb496fd4dcf58855e2c3ef70593ca6b24ffb26edbd34b | 6415bc17aff13e997ad43b5e646f403f52d5eb0ceab9384286fa3a425149b44d |
| Лабораторный kt-witness | 0c962c2b1ef57f26e40f0252acea7db4c6d333a36c52f3068879a63baa01d06c | 973e080cad0716ad789dc62107ae1772b286bee9b3ea2e37c80127212a467cbe |

Для повтора из корня проекта:

```bash
cargo +1.94.1 test --locked --manifest-path src/key_directory/Cargo.toml
cargo +1.94.1 build --release --locked --manifest-path src/key_directory/Cargo.toml --bin kt-witness
cargo audit --file src/key_directory/Cargo.lock
tmp=$(mktemp -d)
curl -fsSL https://static.crates.io/crates/akd_core/akd_core-0.13.0.crate -o "$tmp/akd.crate"
python3 tests/quality/akd_vendor.py "$tmp/akd.crate"
python3 tests/quality/akd_vendor_regression.py "$tmp/akd.crate"
cp -R src/key_directory/vendor/akd_core "$tmp/akd_core"
cargo +1.94.1 test --manifest-path "$tmp/akd_core/Cargo.toml" --lib --features public_tests,whatsapp_v1,serde_serialization,protobuf
```

Данные относятся к неподписанной лабораторной сборке. Перед выпуском нужны SBOM поставляемых пакетов, их происхождение и независимая оценка. Откат исходников возвращает отмеченную RustSec версию, поэтому следует остановить выпуск при несовместимости.

## Состав Linux-бинарника

Отдельная сборка kt-witness с cargo-auditable 0.7.8 прошла проверку прежнего журнала и вернула прежний голос. Её SHA-256 — 239660696992ddd7a7f0eff8ff002860855b6dd3bd8225217e45319bd9243ca4. Из байтов ELF утилита auditable2cdx 0.1.2 извлекла CycloneDX 1.3 с 273 зависимостями и основным компонентом. cargo-audit 0.23.0 проверил эти 274 пакета на снимке de4a3c7 и вернул 0 уязвимостей. Для прежнего бинарника без встроенного графа извлечение CycloneDX завершилось с кодом 101. Проверка охватывает Rust-компоненты этого Linux witness; системные библиотеки, лицензии и клиентские пакеты требуют собственных свидетельств.

В GitHub Actions workflow «Key directory witness candidate» повторяет upstream-тесты и сохраняет неподписанный бинарник, SBOM, результат сканера, Cargo.lock, SHA исходной сборки, ревизию базы RustSec и контрольные суммы. [Формат встроенных метаданных](https://github.com/rust-secure-code/cargo-auditable)
