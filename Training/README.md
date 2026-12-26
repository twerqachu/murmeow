# Модель имён

Открытая модель [rubert-tiny2](https://huggingface.co/cointegrated/rubert-tiny2) (MIT), дообученная находить людей, организации, места, продукты, события и даты в разговорной речи.

```bash
/usr/bin/python3 train.py 6    # около 5 минут на M2 Pro, пишет tagger.pt
/usr/bin/python3 export.py     # Murmur/Resources/entities.bin
/usr/bin/python3 errors.py     # ошибки на dev-половине eval/voice.txt
```

- `data.py`: примеры для обучения, NEREL (новости) и сгенерированные голосовые заметки.
- `eval/voice.txt`: 60 заметок, написанных и размеченных вручную. В обучении не участвуют.
- **Лицензия NEREL не указана.** Перед публикацией приложения её надо выяснить или обучить модель без этих текстов.
- На устройстве дообучается только последний слой: `Sources/Murmur/LLM/EntityTrainer.swift`.

## Проверка распознавания речи

```bash
python3 speech.py make                       # озвучить заметки: нужны macOS и ffmpeg, около минуты
Murmur -MurmurBench eval/speech/audio -MurmurBenchModels <папка whisperkit или gigaam> -MurmurBenchModel whisper-small -MurmurBenchOut out.json
python3 speech.py score out.json             # ошибки по словам, именам, темам и условиям
```

- `eval/speech/notes.txt`: 22 заметки с размеченными именами, местами, названиями и датами. Каждая звучит в пяти условиях: чисто, быстро, улица, плохая связь, голоса рядом. Ещё две записи без речи.
- `eval/speech/same.txt`: разные написания одного и того же («15» и «пятнадцатого», Telegram и «телеграм»), чтобы не считать их ошибкой.
- Прогон идёт через тот же код, что и обычная запись (`Sources/Murmur/App/SpeechBench.swift`, только в отладочной сборке).
- **Голос синтетический, один (Milena).** Живая речь с оговорками и акцентами распознаётся хуже.

Результат 22 декабря 2026 (Mac M2 Pro, синтетический голос), слова с ошибкой и верно расслышанные имена из 79:

| Условие | Whisper Small | Large v3 Turbo |
|---|---|---|
| Чисто | 7,6 % · 62 | 3,1 % · 74 |
| Быстрая речь | 9,8 % · 56 | 3,3 % · 73 |
| Плохая связь | 10,6 % · 53 | 4,1 % · 71 |
| Голоса рядом | 13,7 % · 55 | 4,9 % · 71 |
| Шумная улица | 39,8 % · 30 | 15,9 % · 56 |

GigaAM v4 в приложении, 24 декабря 2026, те же записи и тот же счёт:

| Условие | GigaAM v4 |
|---|---|
| Чисто | 2,4 % · 75 |
| Быстрая речь | 3,3 % · 72 |
| Плохая связь | 3,1 % · 72 |
| Голоса рядом | 2,9 % · 74 |
| Шумная улица | 5,1 % · 70 |

## Проверка сущностей, которые достаёт языковая модель

```bash
Murmur -MurmurNamesBench eval/entities.txt -MurmurBenchModel <файл .gguf> -MurmurBenchWay all -MurmurBenchOut out.json
python3 names.py out.json -v                 # найдено, верный тип, верная форма, лишнее
```

- `-MurmurBenchWay all`: весь анализ, как в приложении; `ask`: только вопрос об именах и его проверка, в несколько раз быстрее.
- `eval/entities.txt`: 30 заметок с правильными ответами. `eval/entities_fresh.txt` (`names.py --fresh`): ещё 12, написаны после основных правок.
- По `entities.txt` правили обе половины, поэтому честная оценка только на новых заметках.
- Код: `Sources/Murmur/LLM/NameReader.swift` (вопрос модели и проверка ответа), `App/EntityBench.swift` (прогон, только отладочная сборка).

Результат 22 декабря 2026, Qwen 3.5 2B: имена 63 → 70 из 72, верный тип 56 → 67, верная форма 57 → 69, лишних 11 → 0; даты 2 → 16 из 16. «Было» снято на полном анализе, «стало» на `ask`. На новых заметках (полный анализ): имена 29 из 29, форма 28, лишнее 1, даты 5 из 5.

## Проверка английского разбора

```bash
Murmur -MurmurEnglishBench eval/english.txt -MurmurBenchModel <файл .gguf> -MurmurBenchOut out.json
python3 english.py out.json -v               # обещания, задачи, имена, даты
```

- `eval/english.txt`: 46 заметок с ответами. `d*` и `t*` написаны до правил, `f*` после. Ошибки смотрели во всех трёх группах, так что честная оценка только первый прогон `f*`.
- Без `-MurmurBenchModel` работают одни правила (секунды). `-MurmurBenchFull d1,t8` печатает полный анализ. Дни, часы и напоминания проверяются при каждом запуске (`ok` / `FAIL`).
- `-MurmurRulesDump <файл>` пишет, что правила находят в каждой строке: так сверяют русский разбор до и после правок.

Результат 24 декабря 2026, Qwen 3.5 2B, первый прогон `f*` (14 заметок): обещания 5 из 6 и 3 лишних, задачи 9 из 12 и 2 лишних, имена 14 из 17, даты 12 из 13. После правок по этим же заметкам: 6 из 6 и 1 лишнее, 10 из 12 и 1 лишняя, 14 из 17, 13 из 13.

### То же с голоса

```bash
python3 english.py make /tmp/voice           # озвучить заметки: семь голосов say, три условия (`w` вторым словом: только w*)
Murmur -MurmurBench /tmp/voice -MurmurBenchModels <папка whisperkit> -MurmurBenchModel whisper-small -MurmurBenchLanguage auto -MurmurBenchOut speech.json -MurmurBenchTranscripts heard.json
Murmur -MurmurEnglishBench eval/english.txt -MurmurBenchModel <файл .gguf> -MurmurBenchHeard heard.json -MurmurBenchVoice clean -MurmurBenchOut out.json
python3 english.py out.json --heard heard.json --voice clean --all
```

- Whisper часто ставит запятую или ничего там, где кончилась фраза («about the lease he agreed to lower the rent»), поэтому строки делит `English.turns`.
- `v*` (12 заметок) написаны до правок под речь, `w*` (12) после. Честная оценка: первый прогон `w*`.
- Large v3 Turbo проверен только на `w*` (чисто и улица) и на GPU: сборка под Neural Engine из новой папки не закончилась за 40 минут.

Первый прогон `w*` 24 декабря 2026, Qwen 3.5 2B, голос синтетический:

| | Слов с ошибкой | Обещания из 13 | Задачи из 13 (лишних) | Имена из 20 | Даты из 20 |
|---|---|---|---|---|---|
| Текст | | 13 | 11 (4) | 20 | 20 |
| Small, чисто | 2,4 % | 13 | 10 (4) | 19 | 20 |
| Small, плохая связь | 3,6 % | 13 | 8 (4) | 18 | 20 |
| Small, улица | 6,0 % | 10 | 8 (4) | 15 | 20 |
| Turbo, чисто | 1,6 % | 13 | 11 (3) | 19 | 20 |
| Turbo, улица | 2,0 % | 13 | 9 (4) | 20 | 20 |
