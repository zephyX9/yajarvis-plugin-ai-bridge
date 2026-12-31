#!/usr/bin/env python3
"""Пишет plugin.json. Без аргументов — универсальная сборка; --hosts a.com b.org — только эти адреса."""
import json, sys, pathlib

VERSION = "1.1.0"
AUTHOR = "fixar1"
HOMEPAGE = "https://github.com/fixar1/yajarvis-plugin-ai-bridge"

TLDS = """com net org ru su xn--p1ai ai io dev app pro top xyz online site store tech cloud shop space me co cc
in info biz one run art link icu fun live host website sbs cfd ink lol vip club by kz uz ua am ge
de fr nl uk eu us ca fi se pl cz ee lv lt ch at es it pt cn hk jp kr sg tr ae il br au nz to sh so is gg tv
ws la moe wtf monster digital agency codes team zone works world today life network systems solutions
services software tools chat bot""".split()
LOCAL = ["localhost", "*.lan", "*.local", "127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "::1/128"]

def f(key, label, kind="text", **extra):
    return {"key": key, "label": label, "type": kind, **extra}

def manifest(hosts=None):
    basic, extra, own = {"section": "Основное"}, {"section": "Дополнительно"}, {"section": "Свой формат"}
    fields = [
        f("name", "Название", hint="Обязательно и без повторов: к нему привязан ключ", **basic),
        f("preset", "Формат API", "select", default="openai",
          options=["openai", "responses", "anthropic", "gemini", "ollama", "transcription", "custom"],
          option_labels={"openai": "OpenAI Chat Completions", "responses": "OpenAI Responses",
                         "anthropic": "Anthropic Messages", "gemini": "Google Gemini",
                         "ollama": "Ollama", "transcription": "OpenAI Audio Transcriptions", "custom": "Свой формат"}, **basic),
        f("url", "API URL", hint="Базовый адрес из документации сервиса; для своего формата — полный", **basic),
        f("model", "Модель", **basic),
        f("auth", "Авторизация", "select", default="auto",
          options=["auto", "bearer", "x-api-key", "api-key", "x-goog-api-key", "header", "query", "none"],
          option_labels={"auto": "Автоматически", "bearer": "Authorization: Bearer", "x-api-key": "Заголовок x-api-key",
                         "api-key": "Заголовок api-key", "x-goog-api-key": "Заголовок x-goog-api-key",
                         "header": "Свой заголовок", "query": "Параметр в URL", "none": "Без ключа"}, **extra),
        f("auth_name", "Имя заголовка или параметра", hint="Только для «Свой заголовок» и «Параметр в URL»", **extra),
        f("headers", "Дополнительные заголовки", "textarea", hint="Имя: значение, по одному в строке. {{key}} — ваш ключ", **extra),
        f("params", "Параметры модели (JSON)", "textarea",
          hint="Добавляются в запрос, например {\"temperature\":0.5}. null убирает поле", **extra),
        f("max_tokens", "Макс. токенов", "number", hint="Пусто — по умолчанию (для Anthropic 2048)", **extra),
        f("timeout", "Таймаут, секунд", "number", default=18, hint="От 3 до 18: ядро ждёт плагин не дольше 20 с", **extra),
        f("tools", "Инструменты (умный дом, музыка)", "bool", default=True, **extra),
        f("allow_http", "Разрешить HTTP в интернете", "bool", default=False,
          hint="Опасно: ключ пойдёт без шифрования. Для домашней сети не нужно", **extra),
        f("template", "Шаблон запроса (JSON)", "textarea",
          hint="{{model}} {{prompt}} {{system}} {{history}} {{messages}} {{dialog}} {{max_tokens}}", **own),
        f("response_path", "Путь к тексту ответа", hint="Например data.answer или result.0.text. Пусто — весь ответ текстом", **own),
        f("error_path", "Путь к тексту ошибки", hint="Необязательно", **own),
        f("method", "Метод", "select", default="POST", options=["POST", "GET"],
          hint="GET: вставьте {{prompt}} прямо в URL, шаблон не нужен", **own),
    ]
    allow = (list(hosts) if hosts else ["*." + t for t in TLDS]) + LOCAL
    return {
        "id": "ai-bridge", "name": "AI API Bridge", "version": VERSION, "author": AUTHOR, "homepage": HOMEPAGE,
        "description": "Свои подключения к любым AI API: OpenAI, Anthropic, Gemini, Ollama и нестандартные посредники",
        "kind": "lua", "main": "main.lua", "api": 1, "min_core": "0.11.9", "category": "assistant",
        "types": ["llm", "stt"], "provides": ["llm", "stt"], "live_page": True, "icon": "link",
        "permissions": ["network", "storage"], "network_allow": allow,
        "actions": [{"id": "check", "label": "Проверить подключение"}, {"id": "set-key", "label": "Задать API-ключ"},
                    {"id": "del-key", "label": "Удалить ключ"}],
        "settings": [
            f("active", "Активное подключение", "select", hint="Сначала добавьте подключение ниже. Пусто — первое в списке"),
            f("profiles", "Подключения", "table", fields=fields, item_label="Подключение", add_label="Добавить подключение",
              max_items=30, columns=[{"key": "name", "label": "Название"}, {"key": "preset", "label": "Формат"},
                                     {"key": "model", "label": "Модель"}]),
        ],
    }

if __name__ == "__main__":
    hosts = sys.argv[sys.argv.index("--hosts") + 1:] if "--hosts" in sys.argv else None
    out = pathlib.Path(__file__).parent / "plugin" / "plugin.json"
    out.write_text(json.dumps(manifest(hosts), ensure_ascii=False, indent=1) + "\n", encoding="utf-8", newline="\n")
