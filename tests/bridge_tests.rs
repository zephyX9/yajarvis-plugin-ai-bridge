//! Сквозные тесты AI API Bridge на настоящем ядре YaJarvis и локальных серверах-имитаторах.
use super::*;
use axum::{Router, body::Bytes, extract::State, http::{HeaderMap, Method, StatusCode, Uri}, response::IntoResponse};
use serde_json::{Value, json};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

const KEY: &str = "sk-sv-TESTSECRET-0123456789abcdef";

struct Capture(Mutex<Vec<String>>);
impl log::Log for Capture {
    fn enabled(&self, _: &log::Metadata) -> bool { true }
    fn log(&self, r: &log::Record) { self.0.lock().unwrap().push(r.args().to_string()); }
    fn flush(&self) {}
}
fn logs() -> &'static Capture {
    static LOGS: OnceLock<&'static Capture> = OnceLock::new();
    LOGS.get_or_init(|| {
        let c: &'static Capture = Box::leak(Box::new(Capture(Mutex::new(vec![]))));
        if log::set_logger(c).is_ok() { log::set_max_level(log::LevelFilter::Trace); }
        c
    })
}

#[derive(Clone)]
struct Seen { method: String, uri: String, headers: HeaderMap, body: Value }
type Log = Arc<Mutex<Vec<Seen>>>;

fn reply(status: u16, body: impl Into<String>) -> axum::response::Response {
    (StatusCode::from_u16(status).unwrap(), body.into()).into_response()
}
fn ok(v: Value) -> axum::response::Response { reply(200, v.to_string()) }
fn has(v: &Value, needle: &str) -> bool { v.to_string().contains(needle) }

async fn mock(State(log): State<Log>, method: Method, uri: Uri, headers: HeaderMap, raw: Bytes) -> axum::response::Response {
    let body: Value = serde_json::from_slice(&raw).unwrap_or(Value::Null);
    log.lock().unwrap().push(Seen { method: method.to_string(), uri: uri.to_string(), headers: headers.clone(), body: body.clone() });
    let p = uri.path().to_string();
    let wants_tool = body["tools"].as_array().is_some_and(|a| !a.is_empty());
    if p.ends_with("/models") { return ok(json!({"data":[{"id":"real-a"},{"id":"real-b"}]})); }
    if let Some(code) = p.strip_prefix("/err/").and_then(|r| r.split('/').next()).and_then(|c| c.parse::<u16>().ok()) {
        let text = json!({"type":"error","error":{"type":"x","message":format!("deny {KEY} detail")}}).to_string();
        let mut r = reply(code, text);
        if code == 429 { r.headers_mut().insert("retry-after", "7".parse().unwrap()); }
        return r;
    }
    if p.starts_with("/html") { return reply(200, "<html>portal</html>"); }
    if p.starts_with("/garbage") { return reply(200, "{not json"); }
    if p.starts_with("/shape") { return ok(json!({"unexpected":true})); }
    if p.starts_with("/nulls") { return ok(json!({"error":null,"choices":[{"message":{"content":"нули ок","tool_calls":null}}]})); }
    if p.starts_with("/empty") { return ok(json!({"choices":[{"message":{"content":""},"finish_reason":"length"}]})); }
    if p.starts_with("/soft") { return ok(json!({"error":{"message":"quota over"}})); }
    if p.starts_with("/binary") { return reply(200, "").into_response_bytes(vec![0xff, 0xfe, 0x00]); }
    if p.starts_with("/huge") { return reply(200, "x".repeat(1_200_000)); }
    if p.starts_with("/redirect") { return (StatusCode::TEMPORARY_REDIRECT, [("location", "http://8.8.8.8/")]).into_response(); }
    if p.starts_with("/slow") { tokio::time::sleep(Duration::from_secs(8)).await; return ok(json!({"choices":[{"message":{"content":"поздно"}}]})); }
    if p.starts_with("/sse") {
        return reply(200, "data: {\"choices\":[{\"delta\":{\"content\":\"Пото\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"к\"}}]}\n\ndata: [DONE]\n\n");
    }
    if p.starts_with("/dupid") {
        let msgs = body["messages"].as_array().cloned().unwrap_or_default();
        if msgs.last().is_some_and(|m| m["role"] == "tool") {
            let ids = msgs.iter().filter(|m| m["role"] == "assistant").flat_map(|m| m["tool_calls"].as_array().cloned().unwrap_or_default()).all(|c| c["id"] == msgs.last().unwrap()["tool_call_id"]);
            return ok(json!({"choices":[{"message":{"content":format!("ids={ids}")}}]}));
        }
        return ok(json!({"choices":[{"message":{"content":"","tool_calls":[{"id":"","type":"function","function":{"name":"probe","arguments":"null"}}]}}]}));
    }
    if p.starts_with("/stream-tool") {
        return reply(200, "event: content_block_delta\ndata: {\"delta\":{\"text\":\"Включаю\"}}\n\ndata: {\"content_block\":{\"type\":\"tool_use\"}}\n\n");
    }
    if p.starts_with("/custom-text") { return reply(200, "просто текст"); }
    if p.starts_with("/custom") { return ok(json!({"data":{"items":[{"answer":"свой формат"}]}})); }
    if p.ends_with("/chat/completions") {
        let msgs = body["messages"].as_array().cloned().unwrap_or_default();
        if msgs.last().is_some_and(|m| m["role"] == "tool") {
            let kept = msgs.iter().any(|m| m["reasoning_content"] == "мысли");
            return ok(json!({"choices":[{"message":{"content":format!("openai:{} kept={kept}", msgs.last().unwrap()["content"].as_str().unwrap())}}]}));
        }
        if wants_tool { return ok(json!({"choices":[{"message":{"content":null,"reasoning_content":"мысли","tool_calls":[{"id":"c1","type":"function","function":{"name":"probe","arguments":"{\"text\":\"w\"}"}}]}}]})); }
        return ok(json!({"choices":[{"message":{"content":format!("openai {}", body["model"].as_str().unwrap_or(""))}}]}));
    }
    if p.ends_with("/responses") {
        let input = body["input"].as_array().cloned().unwrap_or_default();
        if let Some(out) = input.iter().find(|i| i["type"] == "function_call_output") {
            let kept = input.iter().any(|i| i["type"] == "reasoning");
            return ok(json!({"output":[{"type":"message","content":[{"type":"output_text","text":format!("responses:{} kept={kept}", out["output"].as_str().unwrap())}]}]}));
        }
        if wants_tool { return ok(json!({"output":[{"type":"reasoning","id":"r1","summary":[],"encrypted_content":"enc"},{"type":"function_call","call_id":"f1","name":"probe","arguments":"{\"text\":\"w\"}"}]})); }
        return ok(json!({"output":[{"type":"message","content":[{"type":"output_text","text":"responses ok"}]}]}));
    }
    if p.ends_with("/messages") {
        let msgs = body["messages"].as_array().cloned().unwrap_or_default();
        if msgs.last().is_some_and(|m| m["content"][0]["type"] == "tool_result") {
            let kept = has(&body["messages"], "\"signature\":\"sig\"");
            return ok(json!({"content":[{"type":"text","text":format!("anthropic:{} kept={kept}", msgs.last().unwrap()["content"][0]["content"].as_str().unwrap())}]}));
        }
        if wants_tool { return ok(json!({"content":[{"type":"thinking","thinking":"","signature":"sig"},{"type":"tool_use","id":"t1","name":"probe","input":{"text":"w"}}],"stop_reason":"tool_use"})); }
        return ok(json!({"content":[{"type":"thinking","thinking":"скрыто","signature":"s"},{"type":"text","text":"anthropic ok"}]}));
    }
    if p.ends_with(":generateContent") {
        if has(&body["contents"], "functionResponse") {
            let kept = has(&body["contents"], "thoughtSignature");
            return ok(json!({"candidates":[{"content":{"role":"model","parts":[{"text":format!("gemini:ok kept={kept}")}]}}]}));
        }
        if wants_tool { return ok(json!({"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"probe","args":{"text":"w"}},"thoughtSignature":"abc"}]}}]})); }
        return ok(json!({"candidates":[{"content":{"parts":[{"text":"мысль","thought":true},{"text":"gemini ok"}]}}]}));
    }
    if p.ends_with("/api/chat") {
        let msgs = body["messages"].as_array().cloned().unwrap_or_default();
        if msgs.last().is_some_and(|m| m["role"] == "tool") { return ok(json!({"message":{"content":format!("ollama:{}", msgs.last().unwrap()["content"].as_str().unwrap())}})); }
        if wants_tool { return ok(json!({"message":{"content":"","tool_calls":[{"function":{"name":"probe","arguments":{"text":"w"}}}]}})); }
        return ok(json!({"message":{"content":"<think>hm</think>ollama ok"}}));
    }
    reply(404, "no route")
}

trait RawBody { fn into_response_bytes(self, b: Vec<u8>) -> axum::response::Response; }
impl RawBody for axum::response::Response {
    fn into_response_bytes(self, b: Vec<u8>) -> axum::response::Response { (StatusCode::OK, b).into_response() }
}

struct Env { dir: std::path::PathBuf, host: Arc<Host>, base: String, log: Log }

impl Env {
    async fn new() -> Env {
        logs();
        let log: Log = Default::default();
        let app = Router::new().fallback(mock).with_state(log.clone());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        let dir = std::env::temp_dir().join(format!("bridge-{}", crate::settings::rand_hex(6)));
        std::fs::create_dir_all(&dir).unwrap();
        let host = Host::new(dir.clone(), Hooks::default());
        let raw = std::fs::read(std::env::var("BRIDGE_ZIP").expect("BRIDGE_ZIP")).unwrap();
        host.install(&raw, "file", false).await.unwrap();
        Env { dir, host, base, log }
    }
    fn save(&self, v: Value) {
        self.host.set_settings("ai-bridge", v.as_object().unwrap()).unwrap();
    }
    fn profile(&self, name: &str, preset: &str, path: &str) -> Value {
        json!({"name":name,"preset":preset,"url":format!("{}{path}", self.base),"model":"m-1","auth":"auto","tools":true,"timeout":18})
    }
    fn one(&self, p: Value) { let name = p["name"].clone(); self.save(json!({"profiles":[p],"active":name})); }
    async fn act(&self, action: &str, step: &str, value: &str) -> Value {
        let input = serde_json::from_value(json!({"step":step,"value":value})).unwrap();
        self.host.card_action("ai-bridge", action, input).await.unwrap()
    }
    async fn key(&self, name: &str, key: &str) {
        let mut r = self.act("set-key", "", "").await;
        if r["prompt"]["step"] == "pick" { r = self.act("set-key", "pick", name).await; }
        assert_eq!(r["prompt"]["type"], "password", "{r}");
        let r = self.act("set-key", "secret", key).await;
        assert!(r["message"].as_str().unwrap().contains("сохранён"), "{r}");
        assert!(!r.to_string().contains(key));
    }
    async fn chat_as(&self, model: &str) -> Result<String, String> {
        let mut req = json!({"messages":[{"role":"system","content":"sys"},{"role":"user","content":"раньше"},
            {"role":"assistant","content":"ответ"},{"role":"user","content":"привет"}],"tools":[]});
        if !model.is_empty() { req["model"] = json!(model); }
        self.host.plugin_chat("ai-bridge", req).await.map(|v| v.as_str().unwrap_or_default().to_string())
    }
    async fn chat(&self) -> Result<String, String> { self.chat_as("").await }
    fn last(&self) -> Seen { self.log.lock().unwrap().last().unwrap().clone() }
    fn files(&self) -> String {
        fn walk(p: &std::path::Path, out: &mut String) {
            for e in std::fs::read_dir(p).unwrap().flatten() {
                if e.path().is_dir() { walk(&e.path(), out) } else { out.push_str(&String::from_utf8_lossy(&std::fs::read(e.path()).unwrap())) }
            }
        }
        let mut s = String::new(); walk(&self.dir, &mut s); s
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn install_and_consent() {
    logs();
    let dir = std::env::temp_dir().join(format!("bridge-c-{}", crate::settings::rand_hex(6)));
    std::fs::create_dir_all(&dir).unwrap();
    let host = Host::new(dir, Hooks::default());
    let raw = std::fs::read(std::env::var("BRIDGE_ZIP").unwrap()).unwrap();
    let first = host.upload(&raw, "").await.unwrap();
    let shown = serde_json::to_string(first.consent.as_ref().expect("окно согласия")).unwrap();
    println!("CONSENT {shown}");
    let manifest: Manifest = serde_json::from_slice(&crate::plugins::install::unpack(&raw).unwrap().0["plugin.json"]).unwrap();
    manifest.validate().unwrap();
    for url in ["https://api.mistral.ai", "https://api.openai.com", "https://api.anthropic.com", "https://openrouter.ai",
                "https://generativelanguage.googleapis.com", "https://api.deepseek.com", "http://192.168.1.5:11434", "https://xn--80aaa.xn--p1ai"] {
        let u = reqwest::Url::parse(url).unwrap();
        assert!(permitted_host(u.host_str().unwrap(), &u.origin().ascii_serialization(), &manifest.network_allow), "{url}");
    }
    assert!(!permitted_host("8.8.8.8", "http://8.8.8.8", &manifest.network_allow));
}

#[tokio::test(flavor = "multi_thread")]
async fn profiles_create_edit_delete_switch_and_persist() {
    let e = Env::new().await;
    assert_eq!(e.host.text_plugins()[0]["id"], "ai-bridge");
    assert!(e.chat().await.unwrap_err().contains("Нет ни одного подключения"));
    let a = e.profile("A", "openai", "/v1");
    let b = e.profile("B", "anthropic", "/claude");
    e.save(json!({"profiles":[a.clone()]}));
    e.key("A", KEY).await;
    assert_eq!(e.chat().await.unwrap(), "openai m-1");
    assert_eq!(e.last().uri, "/v1/chat/completions");
    assert_eq!(e.last().headers["authorization"], format!("Bearer {KEY}"));
    assert_eq!(e.last().body["messages"].as_array().unwrap().len(), 4, "история и системные инструкции");
    assert!(e.last().body.get("tools").is_none());
    e.save(json!({"profiles":[a.clone(), b.clone()], "active":"B"}));
    e.key("B", "key-b-second-000").await;
    assert_eq!(e.chat().await.unwrap(), "anthropic ok");
    assert_eq!(e.last().uri, "/claude/v1/messages");
    assert_eq!(e.last().headers["x-api-key"], "key-b-second-000");
    assert_eq!(e.last().headers["anthropic-version"], "2023-06-01");
    assert_eq!(e.last().body["system"], "sys");
    assert_eq!(e.last().body["max_tokens"], 2048);
    // выбор из профиля ассистента: имя, имя/модель, модель
    assert_eq!(e.chat_as("A").await.unwrap(), "openai m-1");
    assert_eq!(e.chat_as("A/other").await.unwrap(), "openai other");
    e.save(json!({"active":"A"}));
    assert_eq!(e.chat_as("vendor/model").await.unwrap(), "openai vendor/model");
    // редактирование
    let mut edited = a.clone(); edited["model"] = json!("m-2"); edited["params"] = json!(r#"{"temperature":0.2,"stream":null}"#);
    e.save(json!({"profiles":[edited, b.clone()]}));
    assert_eq!(e.chat().await.unwrap(), "openai m-2");
    assert_eq!(e.last().body["temperature"], 0.2);
    assert!(e.last().body.get("stream").is_none());
    // живая страница
    let request = serde_json::from_value(json!({"values":{"profiles":[a.clone(), b.clone()]}})).unwrap();
    let page = e.host.plugin_page("ai-bridge", request).await.unwrap();
    assert_eq!(page["fields"]["active"]["options"].as_array().unwrap().len(), 2, "{page}");
    // перезапуск ядра
    let again = Host::new(e.dir.clone(), Hooks::default());
    e.host.set_enabled("ai-bridge", false).await.unwrap();
    again.load().await;
    again.set_enabled("ai-bridge", true).await.unwrap();
    let r = again.plugin_chat("ai-bridge", json!({"messages":[{"role":"user","content":"x"}]})).await.unwrap();
    assert_eq!(r, "openai m-2", "ключ и профиль пережили перезапуск");
    again.set_enabled("ai-bridge", false).await.unwrap();
    e.host.set_enabled("ai-bridge", true).await.unwrap();
    // удаление: ключ удалённого профиля не остаётся, активное сообщает понятно
    e.save(json!({"profiles":[b.clone()]}));
    assert!(e.chat().await.unwrap_err().contains("«A» не найдено"));
    e.save(json!({"active":""}));
    assert_eq!(e.chat().await.unwrap(), "anthropic ok");
    // ключ удалённого профиля не вернулся вместе с тем же именем
    let mut strict = a.clone(); strict["auth"] = json!("bearer");
    e.save(json!({"profiles":[strict, b]}));
    assert!(e.chat_as("A").await.unwrap_err().contains("Не задан API-ключ"));
    e.host.uninstall("ai-bridge").await.unwrap();
    assert!(!e.files().contains(KEY));
}

#[tokio::test(flavor = "multi_thread")]
async fn keys_are_encrypted_masked_and_bound_to_address() {
    let e = Env::new().await;
    let p = e.profile("P", "openai", "/v1");
    e.one(p.clone());
    e.key("P", KEY).await;
    e.chat().await.unwrap();
    assert!(!e.files().contains(KEY), "ключ на диске в открытом виде");
    assert!(e.files().contains("enc:v1:"));
    assert!(!serde_json::to_string(&e.host.list()).unwrap().contains(KEY));
    // другой адрес — ключ не уходит
    let before = e.log.lock().unwrap().len();
    let mut moved = p.clone(); moved["url"] = json!(e.base.replace("127.0.0.1", "localhost"));
    e.one(moved);
    assert!(e.chat().await.unwrap_err().contains("задайте API-ключ заново"));
    assert_eq!(e.log.lock().unwrap().len(), before);
    let mut p = p; p["auth"] = json!("bearer");
    e.one(p);
    let r = e.act("del-key", "", "").await;
    assert!(r["message"].as_str().unwrap().contains("удалён"), "{r}");
    assert!(e.chat().await.unwrap_err().contains("Не задан API-ключ"));
}

#[tokio::test(flavor = "multi_thread")]
async fn every_format_and_auth() {
    let e = Env::new().await;
    for (preset, path, want, uri) in [
        ("openai", "/claude/v1", "openai m-1", "/claude/v1/chat/completions"),
        ("openai", "", "openai m-1", "/v1/chat/completions"),
        ("openai", "/v1/chat/completions?api-version=1", "openai m-1", "/v1/chat/completions?api-version=1"),
        ("responses", "/v1", "responses ok", "/v1/responses"),
        ("anthropic", "", "anthropic ok", "/v1/messages"),
        ("gemini", "", "gemini ok", "/v1beta/models/m-1:generateContent"),
        ("ollama", "", "ollama ok", "/api/chat"),
    ] {
        e.one(e.profile("F", preset, path));
        e.key("F", KEY).await;
        assert_eq!(e.chat().await.as_deref(), Ok(want), "{preset} {path}");
        assert_eq!(e.last().uri, uri);
        if preset == "gemini" { assert_eq!(e.last().headers["x-goog-api-key"], KEY); }
    }
    // без ключа в локальной сети
    e.one(e.profile("Local", "ollama", ""));
    assert_eq!(e.chat().await.unwrap(), "ollama ok");
    assert!(e.last().headers.get("authorization").is_none());
    let mut p = e.profile("H", "openai", "/v1");
    p["auth"] = json!("header"); p["auth_name"] = json!("X-Token");
    p["headers"] = json!("X-Extra: one\nX-Both: Key {{key}}\n\ncontent-type: application/json; charset=utf-8");
    e.one(p); e.key("H", KEY).await; e.chat().await.unwrap();
    let h = e.last().headers;
    assert_eq!(h["x-token"], KEY); assert_eq!(h["x-extra"], "one"); assert_eq!(h["x-both"], format!("Key {KEY}"));
    assert_eq!(h.get_all("content-type").iter().count(), 1);
    let mut p = e.profile("Q", "openai", "/v1");
    p["auth"] = json!("query"); p["auth_name"] = json!("api_token");
    e.one(p); e.key("Q", "a b&c=d").await; e.chat().await.unwrap();
    assert_eq!(e.last().uri, "/v1/chat/completions?api_token=a%20b%26c%3Dd");
    // свой формат
    let mut p = e.profile("C", "custom", "/custom/run");
    p["template"] = json!(r#"{"q":"{{prompt}}","sys":"S: {{system}}","msgs":"{{messages}}","n":"{{max_tokens}}","e":[],"o":{},"z":null}"#);
    p["response_path"] = json!("data.items[0].answer");
    e.one(p.clone()); e.key("C", KEY).await;
    assert_eq!(e.chat().await.unwrap(), "свой формат");
    let body = e.last().body;
    assert_eq!(body, json!({"q":"привет","sys":"S: sys","msgs":[{"role":"system","content":"sys"},{"role":"user","content":"раньше"},{"role":"assistant","content":"ответ"},{"role":"user","content":"привет"}],"n":2048,"e":[],"o":{},"z":null}));
    p["response_path"] = json!("data.nothing");
    e.one(p.clone());
    assert!(e.chat().await.unwrap_err().contains("Неправильный формат ответа"));
    p["url"] = json!(format!("{}/custom-text", e.base)); p["response_path"] = json!(""); p["method"] = json!("GET");
    e.one(p); e.key("C", KEY).await;
    assert_eq!(e.chat().await.unwrap(), "просто текст");
    assert_eq!(e.last().method, "GET");
    e.one(e.profile("S", "openai", "/sse")); e.key("S", KEY).await;
    assert_eq!(e.chat().await.unwrap(), "Поток");
    e.one(e.profile("N", "openai", "/nulls")); e.key("N", KEY).await;
    assert_eq!(e.chat().await.unwrap(), "нули ок");
}

#[tokio::test(flavor = "multi_thread")]
async fn tools_round_trip_through_core_for_every_format() {
    let e = Env::new().await;
    let probe = e.dir.join("plugins/probe");
    std::fs::create_dir_all(&probe).unwrap();
    std::fs::write(probe.join("plugin.json"), json!({"id":"probe","name":"Probe","version":"1","kind":"lua","category":"assistant","main":"main.lua","permissions":["tools"]}).to_string()).unwrap();
    std::fs::write(probe.join("main.lua"), r#"return {tools={{name='probe',description='Test',parameters={type='object',properties={text={type='string'}},required={},additionalProperties=false},handler=function(a) return 'tool-'..a.text end}}}"#).unwrap();
    e.host.set_enabled("ai-bridge", false).await.unwrap();
    let host = Host::new(e.dir.clone(), Hooks::default());
    host.load().await;
    host.set_enabled("ai-bridge", true).await.unwrap();
    let e = Env { host: host.clone(), ..e };
    let store = crate::settings::Store::open(e.dir.join("settings.json")).unwrap();
    let tools = crate::tools::Tools::new(host.clone(), store);
    let profile = crate::settings::Profile { llm_plugin: "ai-bridge".into(), ..Default::default() };
    for (preset, want) in [("openai", "openai:tool-w kept=true"), ("responses", "responses:tool-w kept=true"),
        ("anthropic", "anthropic:tool-w kept=true"), ("gemini", "gemini:ok kept=true"), ("ollama", "ollama:tool-w")] {
        e.one(e.profile("T", preset, "")); e.key("T", KEY).await;
        let start = e.log.lock().unwrap().len();
        let answer = crate::llm::ask(&host, &crate::settings::Settings::default(), &profile, "system text", "сделай", &tools, host.tools()).await;
        assert_eq!(answer.as_deref(), Ok(want), "{preset}");
        let seen = e.log.lock().unwrap()[start..].to_vec();
        assert_eq!(seen.len(), 2, "{preset}");
        if preset == "openai" { assert!(seen[0].body["tools"][0]["function"]["parameters"].get("required").is_none_or(Value::is_array)); }
        if preset == "gemini" { assert!(!has(&seen[0].body, "additionalProperties")); }
    }
    let mut off = e.profile("T", "openai", ""); off["tools"] = json!(false);
    e.one(off); e.key("T", KEY).await;
    let answer = crate::llm::ask(&host, &crate::settings::Settings::default(), &profile, "s", "q", &tools, host.tools()).await;
    assert_eq!(answer.as_deref(), Ok("openai m-1"));
}

#[tokio::test(flavor = "multi_thread")]
async fn errors_are_clear_and_never_leak_the_key() {
    let e = Env::new().await;
    let cases = [
        ("/err/400", "Ошибка формата запроса"), ("/err/401", "Ошибка авторизации"), ("/err/402", "деньги"),
        ("/err/403", "Доступ запрещён"), ("/err/404", "Не найдено"), ("/err/429", "повторите через 7 с"),
        ("/err/500", "перегружена"), ("/err/529", "перегружена"), ("/html", "HTML"), ("/garbage", "Неправильный формат ответа"),
        ("/shape", "Неправильный формат ответа"), ("/empty", "лимит токенов"), ("/soft", "quota over"),
        ("/binary", "UTF-8"), ("/huge", "слишком большой"), ("/redirect", "перенаправляет"),
    ];
    for (path, want) in cases {
        e.one(e.profile("E", "openai", path)); e.key("E", KEY).await;
        let error = e.chat().await.unwrap_err();
        println!("{path}: {error}");
        assert!(error.contains(want), "{path}: {error}");
        assert!(!error.contains(KEY) && !error.contains("main.lua") && !error.contains("traceback"), "{error}");
        let r = e.act("check", "", "").await;
        let message = r["message"].as_str().unwrap();
        assert!(message.starts_with('❌') && !message.contains(KEY), "{message}");
        if path == "/err/404" { assert!(message.contains("real-a"), "{message}"); }
    }
    for (url, want) in [("http://127.0.0.1:1", "недоступен"), ("ftp://x.ru", "Неверный URL"), ("просто", "Неверный URL"),
        ("https://user:pass@api.ru", "Неверный URL"), ("http://example.com/v1", "открытым текстом"), ("https://8.8.8.8/v1", "не разрешён")] {
        let mut p = e.profile("U", "openai", ""); p["url"] = json!(url);
        e.one(p);
        let _ = e.act("set-key", "", "").await;
        let _ = e.act("set-key", "secret", KEY).await;
        let error = e.chat().await.unwrap_err();
        println!("{url}: {error}");
        assert!(error.contains(want), "{url}: {error}");
    }
    let mut p = e.profile("J", "openai", "/v1"); p["params"] = json!("{oops");
    e.one(p); e.key("J", KEY).await;
    assert!(e.chat().await.unwrap_err().contains("корректный JSON"));
    let r = e.act("check", "", "").await;
    assert!(r["message"].as_str().unwrap().contains("корректный JSON"));
    let mut p = e.profile("OK", "openai", "/v1"); p["timeout"] = Value::Null; p["max_tokens"] = Value::Null;
    e.one(p); e.key("OK", KEY).await;
    let r = e.act("check", "", "").await;
    assert!(r["message"].as_str().unwrap().starts_with('✅'), "{r}");
    assert!(e.chat().await.is_ok(), "после всех ошибок плагин жив");
    let all = logs().0.lock().unwrap().join("\n");
    assert!(!all.contains(KEY) && !all.contains("TESTSECRET"), "ключ в журнале");
}

#[tokio::test(flavor = "multi_thread")]
async fn timeout_cancel_and_disable() {
    let e = Env::new().await;
    let mut p = e.profile("Slow", "openai", "/slow"); p["timeout"] = json!(3);
    e.one(p.clone()); e.key("Slow", KEY).await;
    let at = Instant::now();
    let error = e.chat().await.unwrap_err();
    assert!(error.contains("Таймаут"), "{error}");
    assert!(at.elapsed() < Duration::from_secs(6));
    // отмена: ядро бросает ожидание, следующий запрос проходит
    assert!(tokio::time::timeout(Duration::from_millis(300), e.chat()).await.is_err());
    let cancelled = Instant::now();
    let fast = e.profile("Fast", "openai", "/v1");
    e.save(json!({"profiles":[p.clone(), fast],"active":"Fast"}));
    e.key("Fast", KEY).await;
    let at = cancelled;
    assert_eq!(e.chat().await.unwrap(), "openai m-1");
    let _ = at;
    println!("after cancel: {:?}", cancelled.elapsed());
    assert!(cancelled.elapsed() < Duration::from_secs(6));
    // выключение плагина во время запроса
    e.save(json!({"active":"Slow","profiles":[{"name":"Slow","preset":"openai","url":p["url"],"model":"m","timeout":18}]}));
    let host = e.host.clone();
    let running = tokio::spawn(async move { host.plugin_chat("ai-bridge", json!({"messages":[{"role":"user","content":"x"}]})).await });
    tokio::time::sleep(Duration::from_millis(500)).await;
    let at = Instant::now();
    e.host.set_enabled("ai-bridge", false).await.unwrap();
    assert!(running.await.unwrap().is_err());
    assert!(at.elapsed() < Duration::from_secs(3));
}

#[tokio::test(flavor = "multi_thread")]
async fn review_regressions() {
    let e = Env::new().await;
    // обход проверки https и частной сети
    for url in ["http://evil.com\\x.lan", "http://evil.com\\.lan", "http://010.1.2.3", "http://evil%2ecom.lan", "http://evil.com\t.lan"] {
        let mut p = e.profile("B", "openai", ""); p["url"] = json!(url);
        e.one(p);
        let error = e.chat().await.unwrap_err();
        assert!(error.contains("Неверный URL"), "{url}: {error}");
    }
    // подменённые id и аргументы null
    e.one(e.profile("D", "openai", "/dupid")); e.key("D", KEY).await;
    let r = e.host.plugin_chat("ai-bridge", json!({"messages":[{"role":"user","content":"x"}],"tools":[{"type":"function","function":{"name":"probe","parameters":{"type":"object"}}}]})).await.unwrap();
    let call = r["tool_calls"][0].clone();
    assert_eq!(call["arguments"], "{}");
    let id = call["id"].as_str().unwrap().to_string();
    let r = e.host.plugin_chat("ai-bridge", json!({"messages":[{"role":"user","content":"x"},
        {"role":"assistant","content":"","tool_calls":[{"id":id,"type":"function","function":{"name":"probe","arguments":"{}"}}]},
        {"role":"tool","tool_call_id":id,"content":"done"}],"tools":[{"type":"function","function":{"name":"probe","parameters":{"type":"object"}}}]})).await.unwrap();
    assert_eq!(r, "ids=true");
    // вызов инструмента в потоке не теряется молча
    e.one(e.profile("St", "anthropic", "/stream-tool")); e.key("St", KEY).await;
    assert!(e.chat().await.unwrap_err().contains("только потоком"));
    // GET с подстановкой в URL
    let mut p = e.profile("G", "custom", "/custom-text?q={{prompt}}"); p["method"] = json!("GET");
    e.one(p); e.key("G", KEY).await;
    e.chat().await.unwrap();
    assert_eq!(e.last().uri, "/custom-text?q=%D0%BF%D1%80%D0%B8%D0%B2%D0%B5%D1%82");
    // безымянному подключению ключ не сохраняется
    let mut p = e.profile("", "openai", "/v1"); p["name"] = json!("");
    e.save(json!({"profiles":[p],"active":""}));
    let r = e.act("set-key", "", "").await;
    assert!(r["message"].as_str().unwrap().contains("название"), "{r}");
}

#[tokio::test(flavor = "multi_thread")]
async fn shipped_examples_import_and_run() {
    let e = Env::new().await;
    let rows: Vec<Value> = serde_json::from_slice(&std::fs::read(std::env::var("BRIDGE_EXAMPLES").unwrap()).unwrap()).unwrap();
    for mut p in rows {
        let real = reqwest::Url::parse(p["url"].as_str().unwrap()).unwrap();
        let path = if p["preset"] == "custom" { "/custom/run" } else { real.path() };
        p["url"] = json!(format!("{}{}", e.base, path.trim_end_matches('/')));
        let name = p["name"].as_str().unwrap().to_string();
        e.one(p); e.key(&name, KEY).await;
        let answer = e.chat().await;
        assert!(answer.is_ok(), "{name}: {answer:?}");
    }
}
