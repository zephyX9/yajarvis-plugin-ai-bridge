# AI API Bridge для YaJarvis 1.1.0

[![Последний релиз](https://img.shields.io/github/v/release/fixar1/yajarvis-plugin-ai-bridge)](https://github.com/fixar1/yajarvis-plugin-ai-bridge/releases/latest)
[![Лицензия: MIT](https://img.shields.io/badge/%D0%BB%D0%B8%D1%86%D0%B5%D0%BD%D0%B7%D0%B8%D1%8F-MIT-blue.svg)](LICENSE)

Lua-плагин для [YaJarvis](https://github.com/newfpv/YaJarvis): свои подключения к AI API для текстовой модели (LLM) и распознавания речи (STT). Ядро YaJarvis не меняется.
Проверено на исходниках ветки `main`, ядро 0.11.9. Требуется 0.11.9 или новее.

Плагин входит в каталог сообщества YaJarvis: репозиторий помечен темой `yajarvis-plugin`, а архив для установки и `SHA256SUMS` публикуются в [GitHub Releases](https://github.com/fixar1/yajarvis-plugin-ai-bridge/releases/latest).

**Для установки вручную:** скачайте [jarvis-plugin.zip](https://github.com/fixar1/yajarvis-plugin-ai-bridge/releases/latest/download/jarvis-plugin.zip) — внутри в корне лежат `plugin.json` и `main.lua`. Не путайте с «Source code (zip)»: это исходники репозитория, `plugin.json` там лежит внутри папки `plugin/`, и установщик плагинов такой архив не примет.

## Установка

### Из каталога (рекомендуется)

1. В панели колонки откройте «Настройки → Каталог», найдите в разделе сообщества карточку **AI API Bridge** и нажмите «Установить».
   Если карточки ещё нет, нажмите «Обновить» в каталоге. Вручную архив можно поставить через «Плагин из файла → Выбрать .zip», скачав `jarvis-plugin.zip` из последнего релиза (ссылка выше).
2. Подтвердите запрошенный доступ: сеть и хранилище плагина. В окне доступа будет длинный список доменных зон (`*.com`, `*.ru`, …): так плагин может обращаться к любому посреднику. Как сузить список, описано ниже.
3. Откройте плагин → «Добавить подключение» → заполните название, формат, URL и модель → «Применить» → **«Сохранить»**.
4. «Задать API-ключ» → вставьте ключ.
5. «Проверить подключение».
6. Профиль ассистента: режим **«Свой пайплайн (STT → LLM → TTS)»** → «Текстовая модель (LLM)» → **AI API Bridge**.
   Распознавание речи (STT) и озвучка (TTS) настраиваются там же отдельно: для STT можно выбрать AI API Bridge после добавления подключения Audio Transcriptions.

Ключи не входят в экспорт JSON. После переименования подключения или смены домена ключ нужно ввести заново.
Это сделано специально, чтобы ключ не ушёл на другой адрес.

## Переключение подключений

- «Активное подключение» в настройках плагина.
- Поле «Модель» в профиле ассистента: `Название` (другое подключение), `Название/модель` или просто `модель`.
  Так у разных ассистентов могут быть разные подключения.

## Форматы API

| Формат | Что добавляется к URL | Ключ в режиме «Автоматически» |
|---|---|---|
| OpenAI Chat Completions | `/chat/completions` (`/v1/…`, если в URL нет пути) | `Authorization: Bearer` |
| OpenAI Audio Transcriptions | `/audio/transcriptions` (`/v1/…`, если в URL нет пути) | `Authorization: Bearer` |
| OpenAI Responses | `/responses` | `Authorization: Bearer` |
| Anthropic Messages | `/v1/messages` | `x-api-key` |
| Google Gemini | `/v1beta/models/МОДЕЛЬ:generateContent` | `x-goog-api-key` |
| Ollama | `/api/chat` | Bearer, если ключ задан |
| Свой формат | ничего | Bearer, если ключ задан |

Другие способы авторизации: `api-key`, свой заголовок, параметр в URL, без ключа.
Ключ можно подставить в дополнительный заголовок через `{{key}}`. Не вписывайте сам ключ в заголовки или URL: эти поля хранятся открыто.

## Распознавание речи

1. Добавьте отдельное подключение с форматом **OpenAI Audio Transcriptions**.
2. Укажите базовый URL сервиса, модель (например, `gpt-4o-transcribe`) и сохраните настройки.
3. Задайте API-ключ кнопкой «Задать API-ключ». Для EasyCodeAPI базовый URL — `https://easycodeapi.ru/v1`.
4. В профиле ассистента выберите «Свой пайплайн (STT → LLM → TTS)» и укажите AI API Bridge в поле распознавания речи. Для LLM оставьте текстовое подключение.

Плагин отправляет WAV как `file` в multipart-запросе и читает поле `text` из JSON-ответа. Если подключений STT несколько, используйте имя подключения или `Имя/модель` в поле модели. Проверка подключения отправляет короткий WAV с тишиной.

## Примеры

Готовые записи лежат в `examples/profiles.json`. «Импорт JSON» **заменяет** весь список подключений.
После импорта нажмите «Сохранить» и задайте ключи.

### Anthropic Claude, OpenAI и Google Gemini

Популярные сервисы можно подключить напрямую, без посредников. Ключи берутся в личных кабинетах этих сервисов.

| Сервис | Формат | URL | Модель | Параметры |
|---|---|---|---|---|
| Anthropic Claude | Anthropic Messages | `https://api.anthropic.com` | `claude-haiku-5-5` | «Макс. токенов» 2048; `{"output_config":{"effort":"low"}}` |
| OpenAI | OpenAI Chat Completions | `https://api.openai.com/v1` | `gpt-6-luna` | `{"reasoning_effort":"none"}` |
| Google Gemini | Google Gemini | `https://generativelanguage.googleapis.com` | `gemini-helium` | — |

- **Claude Haiku 5.5** — быстрая и недорогая модель Anthropic для голосовых ответов. Ставьте «Макс. токенов» не меньше 1024; `effort: low` уменьшает задержку.
- **GPT-6 Luna** — быстрая модель OpenAI для повседневных задач и больших объёмов. В Chat Completions вызов инструментов работает при `reasoning_effort: none`. Для сложных задач можно взять `gpt-6.2-sol` и формат OpenAI Responses.
- **Gemini Helium** — рекомендуемая стартовая модель Google для повседневных задач; для более сложных рассуждений есть `gemini-4-carbon` и `gemini-4-neon`.

Для голоса берите быстрые модели и низкий уровень размышлений, иначе можно не уложиться в 18 секунд.

### OpenRouter

[OpenRouter](https://openrouter.ai) — агрегатор: один ключ и один OpenAI-совместимый API для моделей разных провайдеров.

| | |
|---|---|
| Формат | OpenAI Chat Completions |
| URL | `https://openrouter.ai/api/v1` |
| Модель | `deepseek/deepseek-v4.1-flash` (или любая из каталога OpenRouter, например `anthropic/claude-haiku-5.5`, `openai/gpt-6-luna`) |
| Заголовки | `X-Title: YaJarvis` |

Идентификатор модели на OpenRouter состоит из провайдера и названия через `/`; копируйте его из каталога OpenRouter.

### Нестандартный API

Пусть сервис ждёт `{"input": "…"}` с заголовком `X-Token`, а отвечает `{"data":{"items":[{"answer":"…"}]}}`:

- Формат: «Свой формат», URL полный.
- Авторизация: «Свой заголовок», имя `X-Token`.
- Шаблон: `{"input":"{{prompt}}","instructions":"{{system}}","history":"{{dialog}}"}`
- Путь к тексту: `data.items.0.answer`

| Подстановка | Значение |
|---|---|
| `{{prompt}}` | последняя фраза пользователя |
| `{{system}}` | инструкции ассистента |
| `{{history}}` | диалог одним текстом |
| `{{messages}}` | список `{role, content}` с инструкциями |
| `{{dialog}}` | то же без инструкций |
| `{{model}}`, `{{max_tokens}}` | из настроек |

Списки подставляются, только когда строка состоит из одной подстановки. Пустой путь к тексту означает, что весь ответ и есть текст.
Если выбран метод GET, подстановки пишутся прямо в URL.

## Разрешённые адреса

YaJarvis пускает Lua-плагин только по списку из `plugin.json`. Универсальная сборка разрешает распространённые доменные зоны и домашнюю сеть
(`localhost`, `*.lan`, `*.local`, частные IPv4, `::1`). Не разрешены публичные IP-адреса и редкие зоны.

Сузить список до своих сервисов (нужен только Python 3.10+), затем установить новый архив:

    python build.py --hosts api.anthropic.com api.openai.com generativelanguage.googleapis.com openrouter.ai

или на Linux/macOS/Git Bash:

    ./build.sh --hosts api.anthropic.com api.openai.com generativelanguage.googleapis.com openrouter.ai

HTTP без шифрования разрешён только в домашней сети, если не включить это для подключения вручную.

## Безопасность

- Ключи лежат в хранилище плагина, ядро шифрует их на диске, в панель они не возвращаются.
- Ключ привязан к схеме, домену и порту, для которых его ввели.
- Плагин не пишет в журнал и вырезает ключ из сообщений об ошибках.
- Выбранный посредник получает ваши фразы, историю и инструкции ассистента, а также может вызывать доступные ассистенту инструменты (умный дом и т. п.).
  Подключайте только тех, кому доверяете, или выключите «Инструменты» у подключения.

## Ограничения

- **Ответ должен прийти за 18 секунд.** Ядро ждёт Lua-плагин не дольше 20–21 с. Увеличить это можно только правкой ядра (`plugins/lua.rs`); она не делалась.
- **Отмена:** ассистент перестаёт ждать сразу, но HTTP-запрос доживает до ответа или таймаута. Следующий запрос встаёт за ним в очередь, а посредник может списать оплату.
- **Нет потоковой озвучки:** сначала приходит весь ответ. Если сервер всё же присылает SSE, собирается только текст.
- «Свой формат»: только текст, без инструментов.
- Только текст: изображения и файлы не передаются.
- Не поддерживаются подпись запросов (HMAC, AWS), обновление OAuth-токенов, клиентские сертификаты, WebSocket, асинхронные API с опросом результата.
- Ключ вводится кнопкой (не длиннее 1024 байт). До 30 подключений. Ответ обрезается примерно на 30 000 байт.
- Служебные данные размышлений между вызовами инструментов живут в памяти и пропадают при перезапуске.
- **Не проверено на реальной колонке и с настоящими сервисами** (Anthropic, OpenAI, Google Gemini, OpenRouter и др.): тесты идут на локальных имитаторах их форматов.

## Сборка и тесты

Структура репозитория:

- `plugin/main.lua` — код плагина, `plugin/plugin.json` — манифест (генерируется из `gen_manifest.py`);
- `gen_manifest.py` — версия, автор, список разрешённых адресов и поля настроек;
- `build.py`, `build.sh`, `build.ps1` — сборка архива и контрольной суммы в `dist/`;
- `examples/profiles.json` — примеры подключений;
- `tests/bridge_tests.rs` — сквозные тесты на ядре YaJarvis;
- `.github/workflows/release.yml` — проверка Lua 5.4 и манифеста, публикация релиза по тегу `v*`.

Нужен Python 3.10 или новее.

    python build.py                                  # универсальная сборка
    python build.py --hosts api.anthropic.com api.openai.com generativelanguage.googleapis.com openrouter.ai
    ./build.sh --hosts api.anthropic.com api.openai.com generativelanguage.googleapis.com openrouter.ai  # Linux/macOS/Git Bash
    .\build.ps1                                      # Windows PowerShell

`build.py` пересобирает `plugin/plugin.json` из `gen_manifest.py` и кладёт в `dist/` архив `jarvis-plugin.zip` (`plugin.json` и `main.lua` в корне) и файл `SHA256SUMS` для проверки целостности при установке и автообновлении.

### Выпуск новой версии

1. Поднимите `VERSION` в `gen_manifest.py` (например, `1.0.1`), при необходимости измените `plugin/main.lua` и манифест.
2. Выполните `python build.py` и проверьте тесты (ниже).
3. Закоммитьте изменения и поставьте тег с тем же номером версии: `git tag v1.0.1 && git push origin main --tags`.
4. GitHub Actions проверит синтаксис Lua (`luac5.4 -p`), совпадение тега с версией в манифесте, соберёт архив и опубликует обычный релиз с `jarvis-plugin.zip` и `SHA256SUMS`.

`tests/bridge_tests.rs` — сквозные тесты: скопируйте файл в `jarvis/core/src/plugins/` отдельной копии репозитория,
добавьте в конец `mod.rs` строки `#[cfg(test)] mod bridge_tests;`, соберите панель (`npm ci && npm run build:panel`) и запустите:

    cd jarvis
    BRIDGE_ZIP=/путь/jarvis-plugin.zip BRIDGE_EXAMPLES=/путь/examples/profiles.json cargo test -p jarvis --bins bridge_tests

Результаты — в `TESTS.md`.

## О YaJarvis

[YaJarvis](https://github.com/newfpv/YaJarvis) — открытый голосовой ассистент для умного дома от [newfpv](https://github.com/newfpv). Плагин использует его Lua-API и не требует изменений ядра. Документация для разработчиков плагинов: [docs.neewfpv.com/yajarvis](https://docs.neewfpv.com/yajarvis/dev/contributing/).

AI API Bridge — неофициальный плагин сообщества, не входящий в поставку ядра.

## Лицензия

[MIT](LICENSE).
