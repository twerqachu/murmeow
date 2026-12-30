# База

Одна база Postgres (Neon) на Pumice, веб и приложения. Схему меняют только Pumice и приложения, каждый свою. `Web/` таблиц не создаёт и не меняет, это проверяет его тест.

[schema.sql](schema.sql) — часть, которой пользуется веб; на ней идут его тесты. На настоящей базе его не запускать.

## `public` — Pumice

| Таблица | Что в ней | Кто ещё пишет |
|---|---|---|
| `documents` | Тексты: `id` — путь и имя, `content`, `share_mode`, `embedding` | приложения, веб |
| `document_versions` | Прежние тексты, не чаще раза в три минуты | приложения, веб |
| `images` | Картинки из текстов | приложения, веб |
| `passkeys`, `auth_challenges`, `sessions` | Вход | веб |
| `agent_grants`, `agent_read_tokens` | Доступ агентов | |
| `project_questions`, `project_question_state` | Вопросы к проектам | |
| `topic_workers`, `worker_runs` | Сборщики | |
| `twitter_config`, `twitter_posts` | Копия Twitter | |
| `telegram_config`, `telegram_messages`, `telegram_media`, `telegram_agent_sessions` | Телеграм-бот. Он выключен, данные на месте; ключ модели из `telegram_config` нужен вопросам к проектам | |

`share_mode`: `private_plain` — открытый текст, `private` — зашифрован, `public` и `link` — доступны по ссылке. Меняя `content`, надо обнулить `embedding`: Pumice посчитает его заново.

## `murmeow` — приложения

| Таблица | Что в ней | Neon | Свой сервер |
|---|---|---|---|
| `library` | id библиотеки | да | да |
| `version` (последовательность) | Номер последней перемены | да | да |
| `papers` | Листы: заметки, блокноты, напоминания, по желанию тексты записей ([протокол](PROTOCOL.md)) | да | да |
| `note_pictures` | Картинки заметок; у закрытых зашифрованы | да | да |
| `documents` | Какая заметка — какой документ | да | |
| `images` | Какая картинка приложения — какая у Pumice | да | |
| `recordings`, `files`, `file_parts`, `deleted`, `conflicts` | Записи и звук | | да |
| `tokens`, `shares` | Доступ устройств, ссылки на заметки | | да |

Создают: `Common/App/Sync/NeonPlace.swift` и `Server/lib/db.js`; общие таблицы в них должны совпадать. Папки → блокноты новых таблиц и столбцов не потребовали.
