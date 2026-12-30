<p align="center"><img src="Common/Docs/Images/hero.jpg" alt="Murmeow на Mac, iPhone и в браузере"></p>

<h1 align="center">Murmeow</h1>
<p align="center"><b>Колодец памяти.</b> Скажите или запишите, а потом достаньте, когда понадобится.<br>
Расшифровка, итоги и картинки делаются прямо на устройстве.</p>
<p align="center"><a href="README.md">In English</a> · <a href="#запуск">Запуск</a> · <a href="#где-что-лежит">Где что лежит</a> · <a href="Common/Docs/RELEASE.md">Релизы</a></p>

## Говорите, остальное сделается само

| | | |
|:---:|:---:|:---:|
| <img src="Common/Docs/Images/iphone-feed.jpg" width="250" alt="Лента"> | <img src="Common/Docs/Images/iphone-recording.jpg" width="250" alt="Запись"> | <img src="Common/Docs/Images/iphone-notebooks.jpg" width="250" alt="Блокноты"> |
| **Одна лента**<br>записи и заметки по дате | **Запись уже прочитана**<br>главное, задачи, обещания | **Блокноты**<br>обложки рисует приложение |

- **Расшифровка** на русском, английском и других языках, голоса различаются.
- **Главное из сказанного**: итоги, задачи, кто что кому обещал, напоминания после вашего «Да».
- **Вопросы ко всем записям**: ответ только по сказанному и с источником рядом.
- **Картинка к каждой записи** из мелких квадратиков, её рисует модель на устройстве.
- **Заметки в Markdown** с задачами, таблицами, картинками и `[[ссылками]]`. Личные закрываются на Face ID или Touch ID.

## Где удобно

**Mac.** Та же библиотека в своём окне. Зажмите Control, и на кнопках появятся их клавиши.

<img src="Common/Docs/Images/mac-note.jpg" alt="Заметка на Mac">

**Браузер.** Заметки, блокноты и, если включить, тексты записей.

| | |
|:---:|:---:|
| <img src="Common/Docs/Images/web-notebooks.jpg" alt="Блокноты в браузере"> | <img src="Common/Docs/Images/web-note.jpg" alt="Заметка в браузере"> |

Что где есть, перечислено в [таблице функций](Common/Docs/FEATURES.md). Библиотека на картинках выдуманная: [`Common/Docs/Demo`](Common/Docs/Demo).

## Что уходит с устройства

Сначала ничего из сказанного и написанного: модели скачиваются один раз и дальше работают без интернета. Синхронизация включается по желанию, место выбираете вы: папка в любом облаке, Google Диск, база Neon или [свой сервер](Server/README.md).

> [!IMPORTANT]
> В базе Neon открытые заметки и тексты записей лежат **незашифрованными**. Тексты уходят, только если включить «Настройки → Хранение → База Neon → Тексты записей». Закрытые заметки шифруются до отправки.

## Запуск

Нужны Mac на Apple Silicon, Xcode 26, [Rust](https://rustup.rs) и [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
rustup target add aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim
./Common/llama.sh       # один раз: llama.cpp, скачивается с проверкой
./Common/tinyasr.sh     # один раз: TinyASR, собирается из исходников
xcodegen generate       # после каждого нового или удалённого файла
open Murmur.xcodeproj   # схемы «Murmur Mac» и «Murmur iOS»
```

Веб: `cd Web && npm install && npm start`, перед этим `.env` по образцу `.env.example`.

## Где что лежит

| Папка | Что в ней |
|---|---|
| `Common/App` | Общее для iPhone и Mac: модели, хранение, синхронизация, расшифровка, анализ и почти весь интерфейс |
| `Common/Shared` | Общее для приложения и его расширений |
| `Common/Resources`, `Common/Branding`, `Common/Tests` | Переводы, картинки, логотипы, тесты |
| `Common/Docs` | [Функции](Common/Docs/FEATURES.md), [протокол](Common/Docs/PROTOCOL.md), [база](Common/Docs/DATABASE.md), [релизы](Common/Docs/RELEASE.md) |
| `iOS` | Только iPhone и iPad: корневой экран, жесты, виджеты, «Поделиться» |
| `Mac` | Только Mac: окно, меню, горячие клавиши, редактор, замеры |
| `Web` | Веб-версия поверх общей базы: [README](Web/README.md) |
| `Server` | Свой сервер, хранит и записи: [README](Server/README.md) |
| `Training` | Обучение маленьких моделей: [README](Training/README.md) |

Код, нужный обеим платформам, идёт в `Common`. Одинаковое имя файла в `iOS` и `Mac` (например, `RootView.swift`) значит, что это две версии одного и того же.

Снаружи проект называется **Murmeow**, внутри (цели Xcode, папка данных) осталось `Murmur`: переименование потеряло бы записи.

## Тесты

```bash
xcodebuild test -project Murmur.xcodeproj -scheme 'Murmur Mac' -destination 'platform=macOS'
cd Web && TEST_DATABASE_URL=postgres://localhost:5599/test npm test
cd Server && TEST_DATABASE_URL=postgres://localhost:5599/test npm test
```

Тесты `Web` и `Server` стирают базу, на которой идут: только отдельная база на своём компьютере. На GitHub всё это запускает [`ci.yml`](.github/workflows/ci.yml).
