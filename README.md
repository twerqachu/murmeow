# Murmeow

Колодец памяти: в него говорят, пишут и потом из него достают. Память одна, входов в неё несколько: голос на iPhone и Mac, текст в приложениях и в браузере. Место Pumice в браузере занимает `Web/`, база у них общая.

Снаружи проект называется **Murmeow**, внутри (цели Xcode, папка данных) осталось `Murmur`: переименование потеряло бы записи.

## Где что лежит

| Папка | Что в ней |
|---|---|
| `Common/App` | Общее для iPhone и Mac: модели, хранение, синхронизация, расшифровка, анализ и почти весь интерфейс |
| `Common/Shared` | Общее для приложения и его расширений |
| `Common/Resources`, `Common/Branding`, `Common/Tests` | Переводы, картинки, логотипы, тесты |
| `Common/Docs` | [Функции](Common/Docs/FEATURES.md), [протокол](Common/Docs/PROTOCOL.md), [база](Common/Docs/DATABASE.md) |
| `iOS` | Только iPhone и iPad: корневой экран, жесты, виджеты, «Поделиться» |
| `Mac` | Только Mac: окно, меню, горячие клавиши, редактор, замеры |
| `Web` | Веб-версия поверх общей базы: [README](Web/README.md) |
| `Server` | Свой сервер, хранит и записи: [README](Server/README.md) |
| `Training` | Обучение маленьких моделей: [README](Training/README.md) |

Код, нужный обеим платформам, идёт в `Common`. Одинаковое имя файла в `iOS` и `Mac` (например, `RootView.swift`) значит, что это две версии одного и того же.

## Запуск

```bash
brew install xcodegen
./Common/tinyasr.sh     # один раз, нужен Rust
xcodegen generate       # после каждого нового или удалённого файла
open Murmur.xcodeproj   # схемы «Murmur iOS» и «Murmur Mac»
```

Веб: `cd Web && npm install && npm start`, перед этим `.env` по образцу `.env.example`.

## Тесты

```bash
xcodebuild test -project Murmur.xcodeproj -scheme 'Murmur Mac' -destination 'platform=macOS'
cd Web && TEST_DATABASE_URL=postgres://localhost:5599/test npm test
cd Server && TEST_DATABASE_URL=postgres://localhost:5599/test npm test
```

Тесты `Web` и `Server` стирают базу, на которой идут: только отдельная база на своём компьютере.
