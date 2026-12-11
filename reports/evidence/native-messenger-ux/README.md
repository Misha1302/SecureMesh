# Интерфейс мессенджера

## Настольное окно

[![Открытая переписка, список чатов, строка поиска и папки](after/desktop-linux.png)](after/desktop-linux.png)

Снимки области приложения 1280 × 800 px и [760 × 800 px](after/desktop-linux-760.png) получены на Linux в виджетном стенде Flutter. Сценарий проверяет ширину 1280 и 760 dp для целевых платформ Linux и Windows. В каждом окне пользователь вводит имя в поиск, очищает строку, открывает папку «Работа» и переходит из главного меню в контакты и обратно к чатам. Проверки сверяют видимые контакты, границы панелей и последнее сообщение открытой переписки. Для Windows виджетный стенд подставляет Roboto в качестве системной гарнитуры. Системные шрифты и работу нативной сборки нужно проверить на самой Windows.

## Мобильный экран

[![Четыре вкладки новой версии](overview.png)](overview.png)

| Экран | До, 12c2ecf | После |
|---|---|---|
| Чаты | [![Прежний список чатов](before/inbox.png)](before/inbox.png) | [![Обновлённый список чатов](after/inbox.png)](after/inbox.png) |
| Переписка | [![Прежняя переписка](before/conversation.png)](before/conversation.png) | [![Обновлённая переписка](after/conversation.png)](after/conversation.png) |

Дополнительные экраны новой версии — [контакты](after/contacts.png), [настройки](after/settings.png) и [профиль](after/profile.png). Сценарий открывает их нажатием на нижнюю панель. Через список чатов он открывает [профиль собеседника](after/contact-profile.png) и [выбирает две переписки](after/inbox-selection.png). Долгое нажатие в переписке открывает [меню сообщения](after/message-menu.png); на сообщении, удержанном из-за смены состава чата, меню открывается вместе с баннером «Сохранено на устройстве. Состав чата изменился» — [кадр](after/held-message.png).

В переписке новой версии видны ответ с цитатой и закреплённое сообщение. Кнопка камеры открывает [круговую запись](after/video-recording.png), «Стоп» переводит в [предпросмотр с перемоткой](after/video-review.png). Для этих двух кадров FFmpeg генерирует четырёхсекундную таблицу `testsrc2`. Тестовые драйверы камеры и декодера показывают кадры из этого файла. Проверка физической камеры и микрофона требует запуска на устройстве.

Обе версии отрисованы через Flutter `ClientApp` со штатными шапками, навигацией, списком, лентой и полем ввода. В обеих десять вымышленных контактов и девять одинаковых сообщений. Тест подставляет ответы локального хранилища и API. Запуск происходил на Linux с целевой платформой виджетов Android, тёмной темой, русскими подписями и шрифтами Roboto/Material Icons из Flutter SDK. Размер рабочей области 390 × 844 dp, снимка 780 × 1688 px. Рабочая область заканчивается перед системными панелями Android.

## Повторить

Запускайте из `apps/client_flutter` с закреплённой версией Flutter SDK и FFmpeg с libx264.

```sh
export FLUTTER_ROOT="$(cd "$(dirname "$(command -v flutter)")/.." && pwd)"
flutter pub get --enforce-lockfile
export MESH_CAPTURE_EMOJI_FONT="$(fc-match -f '%{file}' 'Noto Color Emoji')"
export MESH_CAPTURE_MONO_FONT="$(fc-match -f '%{file}' monospace)"
MESH_CAPTURE_SECTIONS=1 MESH_CAPTURE_DIR="$PWD/../../reports/evidence/native-messenger-ux/after" \
  flutter test --no-pub --reporter expanded tool/messenger_capture_test.dart
```

Настольный сценарий выполняется в том же каталоге с установленной переменной `FLUTTER_ROOT`. Он сохраняет оба размера для Linux и повторяет проверки для Windows.

```sh
MESH_CAPTURE_DESKTOP=1 MESH_CAPTURE_DIR="$PWD/../../reports/evidence/native-messenger-ux/after" \
  flutter test --no-pub --reporter expanded tool/messenger_capture_test.dart
```

Снимки «до» воспроизводятся на `12c2ecf` сценарием из `473212e:apps/client_flutter/tool/messenger_capture_test.dart`. Скопируйте этот файл в отдельную рабочую копию, уберите `MESH_CAPTURE_SECTIONS=1` и укажите отдельный каталог результата. Календарная дата берётся со стенда, часы сообщений заданы в сценарии. Команды выбирают системные шрифты до запуска Flutter. На стенде это Noto Color Emoji (COLRv1) и Noto Sans Mono. На системах без `fc-match` укажите пути к файлам шрифтов в двух переменных вручную.
