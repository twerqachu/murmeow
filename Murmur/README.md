# Murmeow — голосовые заметки с локальным ИИ

iOS 26 / iPadOS 26 / macOS 26, SwiftUI + Liquid Glass. Запись, расшифровка и анализ выполняются на устройстве.

Пользователь видит имя **Murmeow**; проект, схема, папка данных и идентификаторы остались `Murmur`, чтобы не потерять записи. Тема пиксельно-кошачья: рисунки и кот в `Sources/Shared/Pixel.swift` и `UI/Theme/PixelCat.swift`, логотипы в `Branding/Murmeow/`.

## Запуск

```bash
brew install xcodegen      # если ещё нет
xcodegen generate
open Murmur.xcodeproj
```

- **Mac**: схема `Murmur` → My Mac → Run. Работает без аккаунта разработчика.
- **iPhone / iPad**: в Xcode → Settings → Components установите платформу iOS 26. Затем в `project.yml` пропишите `DEVELOPMENT_TEAM` и уберите строку `CODE_SIGN_ENTITLEMENTS[sdk=macosx*]`, выполните `xcodegen generate` и в Signing выберите свою команду.
- **Симулятор**: llama.cpp (GGUF) там недоступен — у официального XCFramework нет слайса для симулятора. Работают Apple Speech, WhisperKit и Apple Intelligence.

## Что внутри

| Область | Файлы |
|---|---|
| Запись, плеер, импорт (в т.ч. Ogg/Opus из Telegram) | `Audio/`, `Storage/AudioImporter.swift` |
| Распознавание: Apple Speech (EN и др. — SpeechTranscriber, RU — DictationTranscriber), WhisperKit, GigaAM v4 (русский, CoreML) | `Transcription/` |
| Модели: каталог, загрузка с Hugging Face / по URL / из Файлов, параллельными частями с докачкой после обрыва | `ModelStore/` |
| LLM: Apple Intelligence (guided generation), llama.cpp (любой GGUF + грамматика JSON) | `LLM/` |
| Анализ: заголовок, TL;DR, тональность, важность, люди, моменты, задачи, взгляды психолога / доктора / собеседника → Markdown | `LLM/AnalysisService.swift`, `LLM/MarkdownExporter.swift` |
| Чей голос: отпечаток голоса (pyannote v3 из [speakerkit-coreml](https://huggingface.co/argmaxinc/speakerkit-coreml), 11 МБ внутри приложения, CC BY 4.0) сравнивается с записями, где говорящий известен; вопрос только о новом голосе | `Voice/`, `App/AppModel+Voices.swift`, `Resources/Voice/` |
| Обещания (правила русской грамматики, без LLM) | `LLM/PromiseFinder.swift`, `LLM/PromiseRules.swift` |
| Английский разбор: обещания, сроки, часы и отбор задач по правилам, имена через системный разметчик и список имён; русские функции сами передают сюда английские строки | `LLM/English.swift`, `LLM/EnglishNames.swift` |
| Напоминания: после расшифровки Murmur спрашивает, верно ли понял, о чём и когда напомнить; уведомление ставится только после «Да», с фрагментом голоса | `Models/Reminder.swift`, `Storage/ReminderStore.swift`, `App/Reminders.swift`, `UI/Components/ReminderSheet.swift` |
| Блокноты поверх записей и подсказка, куда положить запись: после анализа модель по содержанию называет тему и блокнот (или имя нового), дважды с разным порядком списка; прежние записи просматриваются понемногу. Проверка: `-MurmurPlaces YES` | `Models/Notebook.swift`, `Storage/NotebookStore.swift`, `LLM/NotebookAdvisor.swift`, `UI/Notebooks/` |
| Обложки блокнотов: языковая модель называет предмет, модель картинок рисует его, рисунок раскладывается на квадратики; можно описать свою, нарисовать или взять фото | `LLM/CoverWriter.swift`, `Models/NotebookCover.swift`, `Processing/ProcessingCenter.swift`, `UI/Notebooks/PixelCover.swift`, `UI/Notebooks/NotebookSettings.swift` |
| Заметки (на iPhone и iPad вместо вкладки настроек, те открываются кнопкой профиля вверху; на Mac отдельной вкладкой): Markdown по образцу Pumice — папки, теги, `[[ссылки]]` и обратные ссылки, заметка дня, меню «/», выноски, таблицы, задачи, поиск, импорт `.md`, картинки (уменьшаются, место съёмки стирается). Идут через ту же синхронизацию: если текст изменили на двух устройствах, вторая версия остаётся отдельной заметкой, а та, что сейчас правится, ждёт | `Models/Note.swift`, `Models/NoteEditing.swift`, `Models/NoteImage.swift`, `Storage/NotesStore.swift`, `UI/Notes/` |
| Закрытые заметки: карты, пароли, документы. Каждая зашифрована AES-256-GCM вместе с названием; ключ на iPhone в Keychain, на Mac под Secure Enclave, открывается по Face ID, Touch ID или паролю. Второй путь к ключу — код восстановления, его видно один раз; им же заметки открываются на другом устройстве. В папку, на сервер и в Google Диск уходит только шифр: снаружи видны даты, закрепление и число картинок. У каждой картинки свой ключ внутри заметки. Два хранилища, созданные до встречи устройств, сливаются в более раннее | `Storage/NoteVault.swift`, `UI/Notes/NoteVaultViews.swift` |
| Открыть заметку по ссылке: копия шифруется на устройстве (HKDF-SHA256, AES-256-GCM), ключ только в адресе после `#`. Срок, число открытий, пароль, связанные заметки по желанию (закрытые никогда). Нужен свой сервер | `Sync/NoteShare.swift`, `UI/Notes/ShareViews.swift`, `../Server/public/share.js` |
| Книга о жизни: воспоминание становится главой, вопросы помогают вспомнить детали и чувства, ответы дополняют главу | `LLM/ChapterWriter.swift`, `App/AppModel+Notebooks.swift`, `UI/Notebooks/ChapterView.swift` |
| Граф людей и упоминаний, вопросы «Всё ли так?», датасет JSONL | `Models/PeopleGraph.swift`, `Models/GraphQuestion.swift`, `Storage/GraphStore.swift`, `UI/Library/GraphSection.swift` |
| Модель имён (rubert-tiny2, обучение в `../Training`), дообучение на устройстве, опрос на 10/20/30 вопросов | `LLM/EntityModel.swift`, `LLM/EntityTrainer.swift`, `Storage/EntityLearner.swift`, `UI/Library/QuizView.swift` |
| Имена, места, названия и даты в тексте: подчёркнуты и открываются по нажатию | `LLM/EntityLinks.swift`, `LLM/KnownNames.swift`, `UI/Components/LinkedText.swift`, `UI/Library/EntityPage.swift` |
| Знакомство «О вас»: пять вопросов, ответы учитываются при анализе | `Models/UserProfile.swift`, `Storage/ProfileStore.swift`, `UI/Library/ProfileView.swift` |
| Полоска из квадратиков: тихое звёздное небо, образы в ответ на действия, ход работы | `UI/Library/PixelField.swift`, `PixelScene.swift`, `PixelImage.swift`, `PixelWork.swift` |
| Вибрация (iPhone): у каждой стадии обработки свой ритм, у свайпов по строкам лёгкий щелчок каждые 5 точек и сильный, когда кнопка показалась целиком, у оценок и удаления свои толчки («да» вверх, «нет» вниз, удаление тяжёлое). Фоновая работа молчит, во время записи тоже. Выключается в настройках | `UI/Components/Feel.swift` |
| Обновление потягиванием: квадратики вытягиваются, загораются и расходятся кругами | `UI/Library/PixelPull.swift` |
| Картинка к записи: LLM придумывает сцену, DreamShaper (CoreML, 8 шагов) рисует; стили «Квадратики» (как обложки, сетка 96×48), «Цветные пиксели», «Шарж», «Тушь»; пока рисуется, видно, как картинка проступает из шума | `LLM/SceneWriter.swift`, `Imaging/`, `UI/Library/PixelBoard.swift`, `UI/Detail/PictureSection.swift` |
| Вопросы о прошлых записях: на странице записи, веткой как в git, вместе со всеми дополнениями; в поиске — сколько их и все ответы, в ленте их нет. Ответ голосом, текстом или пропуск. Ответ дополняет запись и попадает в поиск, потом модель решает, спросить ещё или успокоиться (не больше трёх ответов и двух пропусков на запись) | `Models/FollowUp.swift`, `LLM/FollowUpWriter.swift`, `Storage/FollowUpStore.swift`, `App/AppModel+FollowUps.swift`, `Models/Branch.swift`, `UI/Detail/BranchSection.swift`, `UI/Library/FollowUpSheet.swift` |
| Вкус: что предлагать и о чём спрашивать, считается по оценкам и пропущенным вопросам. Задачи, которых человек не называл, уходят с главного экрана после пяти отказов; после трёх пропусков подряд вопросы замолкают на день, два, четыре (не больше двух недель); блокнот, о записях которого трижды не ответили, больше не спрашивают. Выводы видны в «О вас», там же «Начать заново». Проверка: `-MurmurTasteBench YES` | `Models/Taste.swift`, `Storage/TasteStore.swift`, `App/TasteBench.swift` |
| Лента записей: в строке только когда, сколько длится и название, за ними бледная картинка записи (пока её нет — узор, свой у каждой). Свайп вправо — «Избранное» и «Слушать», влево — «Удалить» и «Поделиться»; длинный свайп сразу выполняет крайнее действие, удаление переспрашивает | `UI/Library/LibraryView.swift`, `UI/Library/RecordingCard.swift`, `UI/Library/RecordingBackdrop.swift`, `UI/Components/SwipeActions.swift` |
| Звук квадратиками: живая волна при записи и волна в плеере | `UI/Components/PixelWave.swift` |
| Очередь обработки (одна тяжёлая модель в памяти) | `Processing/ProcessingCenter.swift` |
| Сохранность: запись пишется в `Unfinished/` и собирается после сбоя, очередь обработки переживает перезапуск (`queue.json`), копии библиотеки раз в день (`Backups/`, последние пять), повреждённые файлы откладываются, а не перезаписываются; если библиотека не открылась — экран спасения | `Audio/Draft.swift`, `Storage/JSONFile.swift`, `Storage/Backups.swift`, `UI/Welcome/RescueView.swift` |
| Синхронизация через общую папку (iCloud Drive или любая другая): звук, текст, анализ и Markdown по папке на запись. При споре побеждает более новая правка, вторая лежит рядом в `conflict ….json`; больше пяти удалений сразу переспрашивает. Блокноты и напоминания идут туда же и сливаются по частям: добавленное на обоих устройствах остаётся. «О вас» — только если включить отдельно. После восстановления библиотеки договорённости с папкой забываются, чтобы старая копия не легла поверх новой | `Sync/`, `UI/Settings/StorageView.swift` |
| Свой сервер: то же самое через Postgres пользователя, плюс веб-интерфейс. Папка и сервер — два места (`SyncPlace`) с одними правилами. Каждая запись на сервер называет версию, с которой сделана; если другое устройство успело раньше, сервер откажет, и обе версии сравниваются заново. Файлы идут частями с докачкой. Ключ сервера нужен один раз: устройство получает свой токен, его можно отозвать отдельно | `Sync/ServerPlace.swift`, `../Server/` ([как запустить](../Server/README.md)) |
| Google Диск: ещё одно место с теми же правилами. Диск не умеет отказывать в записи поверх чужой, поэтому каждая версия — новый файл, который называет заменённый; две одновременные версии видны обе, и ни одна не пропадает. Вход через системное окно, доступ только к своим файлам (`drive.file`) | `Sync/GoogleAccount.swift`, `Sync/DrivePlace.swift` |
| Вопрос ко всем записям: сначала поиск без модели, затем ответ только по найденным отрывкам; номера источников проверяются по словам | `LLM/LibraryAsker.swift`, `UI/Library/AskView.swift` |
| Кто говорит: голоса по всей записи, фраза делится там, где меняется голос; имя можно поправить нажатием | `Voice/VoiceTurns.swift`, `Voice/VoiceReader.swift` |
| Первый запуск: согласие на загрузку моделей, загрузка только по Wi‑Fi | `UI/Welcome/WelcomeView.swift` |
| Live Activity во время записи, фразы для Siri | `App/LiveRecording.swift`, `Sources/MurmurWidgets/RecordingLive.swift`, `Resources/AppShortcuts.xcstrings` |
| Share Extension («Поделиться → Murmur») | `Sources/MurmurShare/` |
| Вкладки записи листаются свайпом (на iPhone / iPad); строки с собственным свайпом — задачи и обещания — оставляют его себе | `UI/Components/TabSwipe.swift` |
| Кнопки, переключатели, вкладки и значки — системные; из квадратиков только картинки: кот, звук, обложки, полоска | `UI/Theme/Theme.swift`, `UI/Components/IconTabs.swift`, `PageBar.swift` |
| Фоновое воспроизведение: звук не прерывается при выходе из записи и из приложения, управление на экране блокировки и в мини-плеере | `Audio/AudioPlayer.swift`, `UI/Components/MiniPlayer.swift` |
| Виджеты iPhone / iPad: «Записать», «Плеер», «Последние записи», «Не забыть», кнопка в Пункте управления. Приложение пишет для них `widgets.json` в App Group | `Sources/MurmurWidgets/`, `Sources/Shared/`, `App/AppModel+Widgets.swift` |

## Google Диск

OAuth-клиент задан в `GOOGLE_CLIENT_ID` в `project.yml`; без него раздела «Google Диск» в «Хранении» нет. Как завести свой:

1. На [console.cloud.google.com](https://console.cloud.google.com) создайте проект и включите **Google Drive API**.
2. В **Google Auth Platform** заполните название, почту и аудиторию External. Добавьте одно разрешение: `https://www.googleapis.com/auth/drive.file`.
3. **Clients → Create client → iOS**, Bundle ID `app.murmeow.voice`. Секрета у такого клиента нет, сам идентификатор не тайна. Он же используется и на Mac.
4. Впишите идентификатор вида `123-abc.apps.googleusercontent.com` в `GOOGLE_CLIENT_ID` в `project.yml` и выполните `xcodegen generate`.

В режиме Testing входить могут только добавленные тестовые пользователи (до 100), и вход слетает через 7 дней. Перед выпуском переведите проект в Production; понадобятся сайт и политика конфиденциальности.

## Язык интерфейса

- Русский и английский, выбирается по системе; для любого другого языка — английский. Отдельно для Murmur язык меняется в настройках системы.
- Ключи — русские строки, переводы лежат в `Resources/Localizable.xcstrings` (тексты разрешений — в `Resources/InfoPlist.xcstrings`). Новую строку надо добавить туда с английским текстом, сама она не появится.
- `Text("…")`, `Button("…")` и подобные переводятся сами. Там, где нужна `String`, пишите `loc("…")` (`Shared/Loc.swift`). Числа со словами («5 записей») — только через каталог: формы для обоих языков там.
- Язык речи и сводок по умолчанию запоминается при первом запуске (`Prefs.startLanguage`): у тех, кто уже пользовался Murmur, остаётся русский, у новых берётся из системы.
- Разбор записей (обещания, задачи, имена, сроки) работает на русском и английском. Язык определяется по самой записи, а не по интерфейсу. Для остальных языков остаётся общий ответ модели.

## Важно про языки

- SpeechTranscriber **не поддерживает русский**. Для RU/UK и других языков Apple Speech использует системную модель диктовки (тоже на устройстве). Для лучшего качества русского скачайте **GigaAM v4** (483 МБ): на наших тестовых записях с синтетическим голосом она ошибается почти вдвое реже Whisper Large v3 Turbo.
- GigaAM в приложении работает только с русским. Запись на другом языке распознаёт самый большой из скачанных Whisper; при «Автоопределении» он же определяет язык. Если Whisper нет, скачается Small.
- GigaAM считает на процессоре: на Neural Engine она теряет куски фраз (6,8 % слов с ошибкой вместо 2,7 %), а видеокарта недоступна в фоне. Модель: [CoreML-версия](https://huggingface.co/smkrv/gigaam-v4-e2e-rnnt-coreml) [GigaAM v4](https://huggingface.co/ai-sage/GigaAM-v4) Сбера, лицензия MIT.
- Apple Intelligence пока **не поддерживает русский**. Для сводок на русском скачайте **Qwen 3.5** (0.8B или 2B) в «Настройках» → «Модели».

## Модель рисования

[DreamShaper 8 LCM, 6 бит](https://huggingface.co/LocalMuseAI/coreml-dreamshaper-8-lcm-6bit-v2) (автор модели — Lykon), 1 ГБ, скачивается при первом нажатии «Нарисовать». После этого картинки появляются сами, без вопросов: у новых записей после анализа, у прежних — по одной, когда больше нечего делать (`ProcessingCenter.drawMissingPictures`). Удалённая картинка сама не возвращается. Лицензия CreativeML OpenRAIL-M: коммерческое использование разрешено, но ограничения на содержание из лицензии нужно передать пользователям. Модель рисует квадрат, поэтому сверху и снизу ей на каждом шаге подставляются чёрные полосы: сцена целиком помещается в кадр 2:1. Для обложек блокнотов она рисует тушью один предмет на белом листе, и из рисунков (до четырёх) остаётся самый разборчивый в сетке 32×32. Стиль «Квадратики» — тоже тушь на белом листе, через `SquareArt`: 96×48, четыре яркости; клетки хранятся в записи и рисуются живыми. Стиль «Цветные пиксели» потом проходит через `PixelArt`: сетка 160×80, 28 цветов.

## Тесты

```bash
xcodebuild test -project Murmur.xcodeproj -scheme Murmur -destination 'platform=macOS'
```

Идут внутри приложения для Mac, но со своей временной папкой: настоящую библиотеку они не видят (`FileStore.isTesting`). Для проверки в самом приложении есть `-MurmurScript` (`ViewBench.step`): только в копии с другим bundle id и своим `CFFIXED_USER_HOME`.

## TODO

- Виджеты на Mac (нужна подпись с App Group).
