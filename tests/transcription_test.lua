-- Run from the repository root with Lua 5.4.
local calls, response = {}, '{"text":"hello"}'
jarvis = {
  settings = { active = "chat", profiles = {
    { name = "chat", preset = "openai", url = "http://localhost/v1", model = "chat", auth = "none" },
    { name = "speech", preset = "transcription", url = "http://localhost/v1", model = "gpt-4o-transcribe", auth = "none" },
  } },
  store = { get = function() return {} end },
  json = {
    encode = function() return "{}" end,
    decode = function(s)
      if s == '{"text":"hello"}' then return { text = "hello" } end
      if s == '{"choices":[]}' then return { choices = {{ message = { content = "chat ok" } }} } end
      if s == '{"bad":true}' then return { bad = true } end
      error("invalid JSON")
    end,
  },
  fetch = function(url, options)
    calls[#calls + 1] = { url = url, options = options }
    return { ok = true, status = 200, body = response }
  end,
}
local plugin = dofile("plugin/main.lua")
local result = plugin.transcribe({ audio_b64 = "YWJj", language = "ru" })
assert(result.text == "hello")
local call = calls[#calls]
assert(call.url == "http://localhost/v1/audio/transcriptions")
assert(call.options.method == "POST" and call.options.body == nil)
assert(call.options.multipart[1].name == "model" and call.options.multipart[1].value == "gpt-4o-transcribe")
assert(call.options.multipart[2].name == "file" and call.options.multipart[2].data_base64 == "YWJj")
assert(call.options.multipart[3].name == "language" and call.options.multipart[3].value == "ru")
for name in pairs(call.options.headers) do assert(name:lower() ~= "content-type") end
response = '{"bad":true}'
assert(not pcall(plugin.transcribe, { audio_b64 = "YWJj" }))
response = '{"choices":[]}'
assert(plugin.chat({ messages = {{ role = "user", content = "hello" }} }) == "chat ok")
assert(calls[#calls].url == "http://localhost/v1/chat/completions")
print("Transcription and chat tests passed")
