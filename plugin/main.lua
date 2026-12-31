-- AI API Bridge для YaJarvis: свои подключения к любым AI API.
-- Ключи лежат в зашифрованном хранилище плагина и привязаны к адресу, для которого их ввели.
local json = jarvis.json
local SECRETS = "api_key"          -- слово key в имени: ядро шифрует всё внутри
local MAX_TIMEOUT, MIN_TIMEOUT = 18000, 3000
local MAX_ANSWER = 30000
local pending_key_profile          -- имя профиля между шагами «выбрать» и «ввести ключ»
local raw_turns, raw_order = {}, {} -- исходный ответ модели с вызовом инструмента (thinking, подписи)

local function str(v) if type(v) == "string" then return v end return "" end
local function trim(s) return (str(s):gsub("^%s+", ""):gsub("%s+$", "")) end
local function tbl(v) if type(v) == "table" then return v end return {} end
local function fail(text) error({ bridge = text }, 0) end

local function clip(s, max)
  s = str(s)
  if #s <= max then return s end
  local cut = max
  while cut > 0 do
    local b = s:byte(cut + 1)
    if not b or b < 128 or b >= 192 then break end
    cut = cut - 1
  end
  return s:sub(1, cut) .. "…"
end

local function scrub(text, key)
  text = str(text)
  if key and #key >= 4 then
    local pattern = key:gsub("%p", "%%%0")
    text = text:gsub(pattern, "•••")
  end
  return text
end

local function urlencode(s)
  return (s:gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end))
end

---------------------------------------------------------------- профили

local function profiles(settings)
  local list, seen = {}, {}
  for i, row in ipairs(tbl((settings or jarvis.settings).profiles)) do
    if type(row) == "table" then
      local p = {}
      for k, v in pairs(row) do p[k] = v end
      p.name = trim(p.name)
      if p.name == "" then p.name, p.unnamed = "Подключение " .. i, true end
      p.name = clip(p.name, 100)
      p.duplicate = seen[p.name] == true
      seen[p.name] = true
      list[#list + 1] = p
    end
  end
  return list
end

local function find_profile(name)
  for _, p in ipairs(profiles()) do
    if p.name == name then return p end
  end
end

local function active_profile()
  local all = profiles()
  if #all == 0 then fail("Нет ни одного подключения. Добавьте его в настройках плагина AI API Bridge") end
  local wanted = str(jarvis.settings.active)
  if wanted == "" then return all[1] end
  for _, p in ipairs(all) do
    if p.name == wanted then return p end
  end
  fail("Активное подключение «" .. clip(wanted, 60) .. "» не найдено. Выберите другое")
end

-- Поле «модель» в профиле ассистента: пусто, имя подключения, «подключение/модель» или модель.
local function select_profile(requested)
  requested = trim(requested)
  if requested ~= "" then
    for _, p in ipairs(profiles()) do
      if p.name == requested then return p end
      local prefix = p.name .. "/"
      if requested:sub(1, #prefix) == prefix then return p, requested:sub(#prefix + 1) end
    end
    return active_profile(), requested
  end
  return active_profile()
end

---------------------------------------------------------------- адреса

local function is_private(host)
  if host == "localhost" or host == "[::1]" then return true end
  local a, b, c, d = host:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return host:match("%.lan$") ~= nil or host:match("%.local$") ~= nil end
  a, b = tonumber(a), tonumber(b)
  return a == 127 or a == 10 or (a == 192 and b == 168) or (a == 172 and b >= 16 and b <= 31)
end

local function parse_url(url)
  url = trim(url):gsub("#.*$", "")
  -- HTTP-клиент читает \ как /, а управляющие символы выбрасывает: такой адрес вёл бы не туда, куда кажется.
  if url:find("\\", 1, true) or url:find("[%c]") then fail("Неверный URL: недопустимые символы") end
  local scheme, authority, rest = url:match("^([%a]+)://([^/%?]+)(.*)$")
  scheme = str(scheme):lower()
  if scheme ~= "http" and scheme ~= "https" then fail("Неверный URL: он должен начинаться с https:// или http://") end
  if authority:find("@", 1, true) then fail("Неверный URL: не вписывайте логин и пароль в адрес") end
  if not authority:match("^[%w%-%._:%[%]]+$") then
    fail("Неверный URL: в домене только латиница, цифры, точки и дефисы (для .рф используйте punycode)")
  end
  authority = authority:lower()
  local host = authority:match("^(%[[^%]]*%])") or authority:match("^[^:]+")
  if not host then fail("Неверный URL: не указан домен") end
  if scheme == "https" then authority = authority:gsub(":443$", "") else authority = authority:gsub(":80$", "") end
  for part in (host .. "."):gmatch("([^%.]*)%.") do
    if part:match("^0%d") then fail("Неверный URL: числа в IP-адресе пишутся без ведущих нулей") end
  end
  local path, query = rest:match("^([^%?]*)%??(.*)$")
  return { scheme = scheme, authority = authority, host = host, path = (path:gsub("/+$", "")), query = query,
           origin = scheme .. "://" .. authority }
end

local function ends_with(s, suffix) return s:sub(-#suffix) == suffix end

local function build_url(u, path, query_add)
  local query = u.query
  if query_add then query = (query ~= "" and query .. "&" or "") .. query_add end
  return u.origin .. path .. (query ~= "" and "?" .. query or "")
end

local function endpoint(u, preset, model)
  local path = u.path
  if preset == "custom" then return path ~= "" and path or "/" end
  if preset == "transcription" then
    if ends_with(path, "/audio/transcriptions") then return path end
    if path == "" then path = "/v1" end
    return path .. "/audio/transcriptions"
  end
  if preset == "openai" or preset == "responses" then
    local suffix = preset == "openai" and "/chat/completions" or "/responses"
    if ends_with(path, suffix) then return path end
    if path == "" then path = "/v1" end
    return path .. suffix
  end
  if preset == "anthropic" then
    if ends_with(path, "/messages") then return path end
    if ends_with(path, "/v1") then return path .. "/messages" end
    return path .. "/v1/messages"
  end
  if preset == "gemini" then
    if ends_with(path, ":generateContent") then return path end
    if not (ends_with(path, "/v1beta") or ends_with(path, "/v1")) then path = path .. "/v1beta" end
    return path .. "/models/" .. urlencode((model:gsub("^models/", ""))) .. ":generateContent"
  end
  if preset == "ollama" then
    if ends_with(path, "/api/chat") then return path end
    if ends_with(path, "/api") then return path .. "/chat" end
    return path .. "/api/chat"
  end
  fail("Неизвестный формат API: " .. preset)
end

local function models_url(u, preset)
  local base = u.path:gsub("/chat/completions$", ""):gsub("/responses$", ""):gsub("/messages$", "")
    :gsub("/api/chat$", ""):gsub("/models/[^/]+:generateContent$", "")
  if preset == "ollama" then return base:gsub("/api$", "") .. "/api/tags" end
  if preset == "gemini" then
    if not (ends_with(base, "/v1beta") or ends_with(base, "/v1")) then base = base .. "/v1beta" end
    return base .. "/models"
  end
  if preset == "anthropic" and not ends_with(base, "/v1") then base = base .. "/v1" end
  if base == "" then base = "/v1" end
  return base .. "/models"
end

---------------------------------------------------------------- ключи

local function secrets() return tbl(jarvis.store.get(SECRETS)) end

local function key_for(name, origin)
  local entry = secrets()[name]
  if type(entry) ~= "table" or str(entry.token) == "" then return "" end
  if entry.origin ~= origin then
    fail("Адрес подключения «" .. name .. "» изменился: задайте API-ключ заново (кнопка «Задать API-ключ»)")
  end
  return entry.token
end

---------------------------------------------------------------- подготовка запроса

local function json_object(text, what)
  text = trim(text)
  if text == "" then return nil end
  local ok, value = pcall(json.decode, text)
  if not ok or type(value) ~= "table" or text:sub(1, 1) ~= "{" then
    fail(what .. ": нужен корректный JSON-объект вида {…}")
  end
  return value
end

local function merge(dst, extra)
  for k, v in pairs(extra) do
    if type(v) == "userdata" then dst[k] = nil        -- null удаляет поле
    elseif type(v) == "table" and type(dst[k]) == "table" and #v == 0 and #dst[k] == 0 and next(v) then merge(dst[k], v)
    else dst[k] = v end
  end
end

local function context(p, model_override)
  if p.duplicate then fail("Два подключения называются «" .. p.name .. "»: переименуйте одно") end
  local preset = str(p.preset) ~= "" and p.preset or "openai"
  local u = parse_url(p.url)
  local private = is_private(u.host)
  if u.scheme == "http" and not private and p.allow_http ~= true then
    fail("Адрес http:// передаёт ключ открытым текстом. Используйте https:// или включите «Разрешить HTTP»")
  end
  local model = trim(model_override)
  if model == "" then model = trim(p.model) end
  if model == "" and preset ~= "custom" then fail("В подключении «" .. p.name .. "» не указана модель") end
  local key = p.unnamed and "" or key_for(p.name, u.origin)
  local auth = str(p.auth) ~= "" and p.auth or "auto"
  local auth_name = trim(p.auth_name)
  if auth == "auto" then
    if key == "" and (private or preset == "ollama" or preset == "custom") then auth = "none"
    elseif preset == "anthropic" then auth = "x-api-key"
    elseif preset == "gemini" then auth = "x-goog-api-key"
    else auth = "bearer" end
  end
  if auth ~= "none" and key == "" then
    fail("Не задан API-ключ для «" .. p.name .. "» (кнопка «Задать API-ключ»)")
  end

  local headers, names = {}, {}
  local function header(name, value)
    local low = name:lower()
    if names[low] then headers[names[low]] = nil end
    names[low], headers[name] = name, value
  end
  header("Content-Type", "application/json")
  header("Accept", "application/json")
  if preset == "anthropic" then header("anthropic-version", "2023-06-01") end
  local query
  if auth == "bearer" then header("Authorization", "Bearer " .. key)
  elseif auth == "x-api-key" or auth == "api-key" or auth == "x-goog-api-key" then header(auth, key)
  elseif auth == "header" then
    if not auth_name:match("^[%w%-_]+$") then fail("Укажите имя заголовка для ключа") end
    header(auth_name, key)
  elseif auth == "query" then
    query = urlencode(auth_name ~= "" and auth_name or "key") .. "=" .. urlencode(key)
  elseif auth ~= "none" then fail("Неизвестный способ авторизации") end
  for line in str(p.headers):gmatch("[^\r\n]+") do
    if trim(line) ~= "" then
      local name, value = line:match("^%s*([%w%-_]+)%s*:%s*(.-)%s*$")
      if not name then fail("Дополнительные заголовки: каждая строка должна быть вида Имя: значение") end
      if value:find("{{key}}", 1, true) then
        if key == "" then fail("Заголовок использует {{key}}, а ключ не задан") end
        value = value:gsub("{{key}}", function() return key end)
      end
      header(name, value)
    end
  end

  local timeout = tonumber(p.timeout) and math.floor(tonumber(p.timeout) * 1000) or MAX_TIMEOUT
  timeout = math.max(MIN_TIMEOUT, math.min(MAX_TIMEOUT, timeout))
  local max_tokens = tonumber(p.max_tokens)
  if max_tokens and max_tokens >= 1 then max_tokens = math.floor(max_tokens) else max_tokens = nil end
  return { p = p, preset = preset, u = u, model = model, key = key, headers = headers, query = query,
           timeout = timeout, max_tokens = max_tokens, params = json_object(p.params, "Параметры модели") }
end

---------------------------------------------------------------- адаптеры

local function arguments_string(v)
  if type(v) == "string" then
    local t = trim(v)
    if t == "" or t == "null" or t == "[]" then return "{}" end
    return v
  end
  if type(v) ~= "table" then return "{}" end
  local out = json.encode(v)
  if out == "[]" then return "{}" end
  return out
end

local function arguments_table(s)
  local ok, v = pcall(json.decode, s)
  if ok and type(v) == "table" and s ~= "{}" then return v end
  return {}
end

-- Многие посредники нумеруют вызовы одинаково (call_0), поэтому одного id для поиска мало.
local function turn_key(ctx, calls)
  local parts = { ctx.p.name, ctx.preset, ctx.model }
  for _, c in ipairs(calls) do
    local f = c["function"] or c
    local args = arguments_table(f.arguments)
    local keys = {}
    for k, v in pairs(args) do keys[#keys + 1] = tostring(k) .. "=" .. (type(v) == "table" and json.encode(v) or tostring(v)) end
    table.sort(keys)
    parts[#parts + 1] = c.id .. "\0" .. f.name .. "\0" .. table.concat(keys, "\1")
  end
  return table.concat(parts, "\2")
end

local function cached(ctx, calls) return raw_turns[turn_key(ctx, calls)] end

local function content_text(content)
  if type(content) == "string" then return content end
  local parts = {}
  for _, part in ipairs(tbl(content)) do
    if type(part) == "string" then parts[#parts + 1] = part
    elseif type(part) == "table" and type(part.text) == "string"
       and (part.type == nil or part.type == "text" or part.type == "output_text") then
      parts[#parts + 1] = part.text
    end
  end
  return table.concat(parts)
end

local function split_system(messages)
  local system, rest = {}, {}
  for _, m in ipairs(messages) do
    if m.role == "system" or m.role == "developer" then system[#system + 1] = str(m.content)
    else rest[#rest + 1] = m end
  end
  return table.concat(system, "\n\n"), rest
end


local adapters = {}
local custom_values

adapters.openai = {
  build = function(ctx, messages, tools)
    local out = {}
    for _, m in ipairs(messages) do
      local raw = m.tool_calls and cached(ctx, m.tool_calls)
      out[#out + 1] = raw or m
    end
    local body = { model = ctx.model, messages = out, stream = false }
    if #tools > 0 then body.tools = tools end
    if ctx.max_tokens then body.max_tokens = ctx.max_tokens end
    return body
  end,
  parse = function(data)
    local choice = tbl(tbl(data.choices)[1])
    local message = choice.message
    if type(message) ~= "table" then
      if type(choice.text) == "string" then return choice.text, {} end
      return nil
    end
    local calls = {}
    for _, c in ipairs(tbl(message.tool_calls)) do
      local f = tbl(c["function"])
      calls[#calls + 1] = { id = str(c.id), name = str(f.name), arguments = arguments_string(f.arguments) }
    end
    return content_text(message.content), calls, message, str(choice.finish_reason) == "length"
  end,
}

adapters.responses = {
  build = function(ctx, messages, tools)
    local system, rest = split_system(messages)
    local input = {}
    for _, m in ipairs(rest) do
      if m.role == "tool" then
        input[#input + 1] = { type = "function_call_output", call_id = m.tool_call_id, output = str(m.content) }
      elseif m.tool_calls then
        local raw = cached(ctx, m.tool_calls)
        if raw then
          -- store=false: сервер ничего не помнит, поэтому ссылки по id и пустые размышления не возвращаем.
          for _, item in ipairs(raw) do
            if item.type ~= "reasoning" or type(item.encrypted_content) == "string" then
              local copy = {}
              for k, v in pairs(item) do if k ~= "id" or item.type == "reasoning" then copy[k] = v end end
              input[#input + 1] = copy
            end
          end
        else
          if str(m.content) ~= "" then input[#input + 1] = { role = "assistant", content = m.content } end
          for _, c in ipairs(m.tool_calls) do
            input[#input + 1] = { type = "function_call", call_id = c.id, name = c["function"].name,
                                  arguments = c["function"].arguments }
          end
        end
      else
        input[#input + 1] = { role = m.role, content = str(m.content) }
      end
    end
    local body = { model = ctx.model, input = input, store = false, stream = false }
    if system ~= "" then body.instructions = system end
    if #tools > 0 then
      local list = {}
      for _, t in ipairs(tools) do
        local f = t["function"]
        list[#list + 1] = { type = "function", name = f.name, description = f.description, parameters = f.parameters }
      end
      body.tools = list
    end
    if ctx.max_tokens then body.max_output_tokens = ctx.max_tokens end
    return body
  end,
  parse = function(data)
    if type(data.output) ~= "table" then
      if type(data.output_text) == "string" then return data.output_text, {} end
      return nil
    end
    local text, calls = {}, {}
    for _, item in ipairs(data.output) do
      if item.type == "message" then text[#text + 1] = content_text(item.content)
      elseif item.type == "function_call" then
        calls[#calls + 1] = { id = str(item.call_id), name = str(item.name), arguments = arguments_string(item.arguments) }
      end
    end
    return table.concat(text), calls, data.output, data.status == "incomplete"
  end,
}

adapters.anthropic = {
  build = function(ctx, messages, tools)
    local system, rest = split_system(messages)
    local out = {}
    local results
    for _, m in ipairs(rest) do
      if m.role == "tool" then
        if not results then
          results = {}
          out[#out + 1] = { role = "user", content = results }
        end
        results[#results + 1] = { type = "tool_result", tool_use_id = m.tool_call_id, content = str(m.content) }
      else
        results = nil
        if m.tool_calls then
          local content = cached(ctx, m.tool_calls)
          if not content then
            content = {}
            if str(m.content) ~= "" then content[#content + 1] = { type = "text", text = m.content } end
            for _, c in ipairs(m.tool_calls) do
              content[#content + 1] = { type = "tool_use", id = c.id, name = c["function"].name,
                                        input = arguments_table(c["function"].arguments) }
            end
          end
          out[#out + 1] = { role = "assistant", content = content }
        elseif str(m.content) ~= "" then
          out[#out + 1] = { role = m.role, content = m.content }
        end
      end
    end
    local body = { model = ctx.model, messages = out, max_tokens = ctx.max_tokens or 2048, stream = false }
    if system ~= "" then body.system = system end
    if #tools > 0 then
      local list = {}
      for _, t in ipairs(tools) do
        local f = t["function"]
        list[#list + 1] = { name = f.name, description = f.description, input_schema = f.parameters }
      end
      body.tools = list
    end
    return body
  end,
  parse = function(data)
    if type(data.content) ~= "table" then return nil end
    local text, calls = {}, {}
    for _, block in ipairs(data.content) do
      if block.type == "text" then text[#text + 1] = str(block.text)
      elseif block.type == "tool_use" then
        calls[#calls + 1] = { id = str(block.id), name = str(block.name), arguments = arguments_string(block.input) }
      end
    end
    return table.concat(text), calls, data.content, data.stop_reason == "max_tokens"
  end,
}

local function gemini_schema(s)
  if type(s) ~= "table" then return s end
  local out = {}
  for k, v in pairs(s) do
    if k == "properties" then
      local props = {}
      for name, child in pairs(v) do props[name] = gemini_schema(child) end
      out[k] = props
    elseif k == "items" then out[k] = gemini_schema(v)
    elseif k ~= "additionalProperties" and k ~= "$schema" then out[k] = v end
  end
  return out
end

adapters.gemini = {
  build = function(ctx, messages, tools)
    local system, rest = split_system(messages)
    local contents, names, results = {}, {}, nil
    for _, m in ipairs(rest) do
      if m.role == "tool" then
        if not results then
          results = {}
          contents[#contents + 1] = { role = "user", parts = results }
        end
        results[#results + 1] = { functionResponse = { name = names[m.tool_call_id] or "tool",
                                                       response = { result = str(m.content) } } }
      else
        results = nil
        if m.tool_calls then
          for _, c in ipairs(m.tool_calls) do names[c.id] = c["function"].name end
          local content = cached(ctx, m.tool_calls)
          if not content then
            local parts = {}
            for _, c in ipairs(m.tool_calls) do
              parts[#parts + 1] = { functionCall = { name = c["function"].name,
                                                     args = arguments_table(c["function"].arguments) } }
            end
            content = { role = "model", parts = parts }
          end
          contents[#contents + 1] = content
        elseif str(m.content) ~= "" then
          contents[#contents + 1] = { role = m.role == "assistant" and "model" or "user", parts = { { text = m.content } } }
        end
      end
    end
    local body = { contents = contents }
    if system ~= "" then body.system_instruction = { parts = { { text = system } } } end
    if #tools > 0 then
      local list = {}
      for _, t in ipairs(tools) do
        local f = t["function"]
        local params = gemini_schema(f.parameters)
        if type(params) ~= "table" or type(params.properties) ~= "table" or not next(params.properties) then params = nil end
        list[#list + 1] = { name = f.name, description = f.description, parameters = params }
      end
      body.tools = { { functionDeclarations = list } }
    end
    if ctx.max_tokens then body.generationConfig = { maxOutputTokens = ctx.max_tokens } end
    return body
  end,
  parse = function(data)
    local candidate = tbl(tbl(data.candidates)[1])
    local content = candidate.content
    if type(content) ~= "table" then return nil end
    local text, calls = {}, {}
    for _, part in ipairs(tbl(content.parts)) do
      if type(part.functionCall) == "table" then
        calls[#calls + 1] = { id = str(part.functionCall.id), name = str(part.functionCall.name),
                              arguments = arguments_string(part.functionCall.args) }
      elseif type(part.text) == "string" and part.thought ~= true then
        text[#text + 1] = part.text
      end
    end
    return table.concat(text), calls, content, candidate.finishReason == "MAX_TOKENS"
  end,
}

adapters.ollama = {
  build = function(ctx, messages, tools)
    local out = {}
    for _, m in ipairs(messages) do
      if m.tool_calls then
        local raw = cached(ctx, m.tool_calls)
        if not raw then
          local calls = {}
          for _, c in ipairs(m.tool_calls) do
            calls[#calls + 1] = { ["function"] = { name = c["function"].name,
                                                   arguments = arguments_table(c["function"].arguments) } }
          end
          raw = { role = "assistant", content = str(m.content), tool_calls = calls }
        end
        out[#out + 1] = raw
      elseif m.role == "tool" then
        out[#out + 1] = { role = "tool", content = str(m.content) }
      else
        out[#out + 1] = m
      end
    end
    local body = { model = ctx.model, messages = out, stream = false }
    if #tools > 0 then body.tools = tools end
    if ctx.max_tokens then body.options = { num_predict = ctx.max_tokens } end
    return body
  end,
  parse = function(data)
    local message = data.message
    if type(message) ~= "table" then return nil end
    local calls = {}
    for _, c in ipairs(tbl(message.tool_calls)) do
      local f = tbl(c["function"])
      calls[#calls + 1] = { id = str(c.id), name = str(f.name), arguments = arguments_string(f.arguments) }
    end
    return content_text(message.content), calls, message, data.done_reason == "length"
  end,
}

-- Свой формат: шаблон JSON с подстановками.
function custom_values(ctx, messages)
  local system, rest = split_system(messages)
  local prompt, lines, all, dialog = "", {}, {}, {}
  for _, m in ipairs(messages) do
    if m.role ~= "tool" and not m.tool_calls then all[#all + 1] = { role = m.role, content = str(m.content) } end
  end
  for _, m in ipairs(rest) do
    if m.role ~= "tool" and not m.tool_calls then
      dialog[#dialog + 1] = { role = m.role, content = str(m.content) }
      if m.role == "user" then prompt = str(m.content) end
      lines[#lines + 1] = (m.role == "user" and "Пользователь: " or "Ассистент: ") .. str(m.content)
    end
  end
  return { model = ctx.model, system = system, prompt = prompt, history = table.concat(lines, "\n"),
           messages = all, dialog = dialog, max_tokens = ctx.max_tokens or 2048 }
end

local function fill(node, values)
  if type(node) == "string" then
    local whole = node:match("^{{([%a_]+)}}$")
    if whole and values[whole] ~= nil then
      local v = values[whole]
      if type(v) == "table" and #v == 0 then return nil end
      return v
    end
    return (node:gsub("{{([%a_]+)}}", function(name)
      local v = values[name]
      if type(v) == "table" then fail("Подстановка {{" .. name .. "}} — это список: она должна быть всем значением строки") end
      if v == nil then fail("Неизвестная подстановка {{" .. name .. "}} в шаблоне") end
      return tostring(v)
    end))
  end
  if type(node) ~= "table" then return node end
  -- Изменяем на месте: так пустые списки и объекты из шаблона остаются собой.
  for k, v in pairs(node) do node[k] = fill(v, values) end
  return node
end

local function dig(data, path)
  path = trim(path):gsub("%[(%d+)%]", ".%1")
  local node = data
  for part in path:gmatch("[^%.]+") do
    if type(node) ~= "table" then return nil end
    local index = tonumber(part)
    node = index and node[index + 1] or node[part]
  end
  return node
end

adapters.custom = {
  build = function(ctx, messages)
    local template = json_object(ctx.p.template, "Шаблон запроса")
    if not template then fail("Для своего формата заполните «Шаблон запроса»") end
    return fill(template, custom_values(ctx, messages))
  end,
  parse = function(data, ctx, body)
    local path = trim(ctx.p.response_path)
    if path == "" then return trim(body), {} end
    if type(data) ~= "table" then return nil end
    local value = dig(data, path)
    if type(value) == "table" then value = content_text(value) end
    if type(value) ~= "string" then return nil end
    return value, {}
  end,
}

---------------------------------------------------------------- ответ сервера

local function server_message(data, ctx)
  if type(data) ~= "table" then return nil end
  local custom = trim(ctx.p.error_path)
  if custom ~= "" then
    local v = dig(data, custom)
    if type(v) == "string" and v ~= "" then return v end
  end
  local e = data.error
  if type(e) == "table" then return str(e.message) ~= "" and e.message or str(e.code) ~= "" and e.code or "ошибка без описания" end
  if type(e) == "string" and e ~= "" then return e end
  if data.type == "error" or data.success == false or data.ok == false then
    return str(data.message) ~= "" and data.message or "сервер сообщил об ошибке"
  end
end

local function network_error(raw, ctx)
  raw = str(raw)
  local host = ctx.u.host
  local function has(s) return raw:find(s, 1, true) ~= nil end
  if has("network_allow") then
    return "Ошибка URL: адрес " .. host .. " не разрешён в этой сборке плагина (см. инструкцию, раздел «Разрешённые адреса»)"
  end
  if has("таймаут") or has("превышено время") or has("timed out") then
    return "Таймаут: " .. host .. " не ответил за " .. math.floor(ctx.timeout / 1000) .. " с. Выберите модель быстрее или уменьшите размышления"
  end
  if has("нет соединения") then return "Сервер " .. host .. " недоступен: проверьте URL и интернет" end
  if has("redirect") or has("переход на запрещённый") then
    return "Ошибка URL: сервер перенаправляет запрос. Укажите конечный адрес API"
  end
  if has("больше 1 МБ") then return "Ответ сервера слишком большой" end
  if has("utf-8") or has("utf8") then return "Неправильный формат ответа: это не текст UTF-8" end
  local line = raw:gsub("^runtime error:%s*", ""):match("^[^\r\n]*")
  return "Ошибка сети (" .. host .. "): " .. clip(scrub(line, ctx.key), 120)
end

local function request(ctx, url, options)
  local ok, response = pcall(jarvis.fetch, url, options)
  if not ok then fail(network_error(tostring(response), ctx)) end
  return response
end

local function http_error(response, data, ctx)
  local status = response.status
  local detail = server_message(data, ctx)
  if not detail then
    detail = str(response.body):match("^%s*<") and "вместо JSON пришла HTML-страница" or trim(response.body)
  end
  detail = clip(scrub(detail, ctx.key):gsub("%s+", " "), 160)
  local title
  if status == 401 then title = "Ошибка авторизации: неверный API-ключ"
  elseif status == 403 then title = "Доступ запрещён: ключ заблокирован или нет прав"
  elseif status == 402 then title = "Закончились деньги на балансе"
  elseif status == 404 then title = "Не найдено: проверьте URL и название модели"
  elseif status == 400 or status == 422 then title = "Ошибка формата запроса"
  elseif status == 408 or status == 504 then title = "Таймаут на стороне сервера"
  elseif status == 429 then
    local after = tonumber(tbl(response.headers)["retry-after"])
    title = "Превышен лимит запросов" .. (after and (", повторите через " .. math.floor(after) .. " с") or "")
  elseif status == 529 or status >= 500 then title = "Ошибка сервера или модель перегружена"
  else title = "Сервер отклонил запрос" end
  return title .. " (HTTP " .. status .. ")" .. (detail ~= "" and ": " .. detail or "")
end

-- Некоторые посредники отдают поток SSE, даже когда его не просили: собираем текст.
local function read_sse(body, ctx)
  local text = {}
  for line in body:gmatch("[^\r\n]+") do
    local payload = line:match("^data:%s*(.+)$")
    if payload and payload ~= "[DONE]" then
      local ok, d = pcall(json.decode, payload)
      if ok and type(d) == "table" then
        local message = server_message(d, ctx)
        if message then fail("Ошибка сервера в потоке: " .. clip(scrub(message, ctx.key), 160)) end
        local streamed_tool = tbl(d.content_block).type == "tool_use" or tbl(d.item).type == "function_call"
        for _, part in ipairs(tbl(tbl(tbl(tbl(d.candidates)[1]).content).parts)) do
          if part.functionCall then streamed_tool = true end
        end
        if streamed_tool then fail("Сервер отвечает только потоком: инструменты с ним не работают, выключите их") end
        local piece
        if ctx.preset == "custom" then piece = dig(d, ctx.p.response_path)
        elseif ctx.preset == "anthropic" then piece = tbl(d.delta).text
        elseif ctx.preset == "responses" then piece = d.type == "response.output_text.delta" and d.delta or nil
        elseif ctx.preset == "gemini" then
          local parts = {}
          for _, part in ipairs(tbl(tbl(tbl(tbl(d.candidates)[1]).content).parts)) do
            if part.thought ~= true and type(part.text) == "string" then parts[#parts + 1] = part.text end
          end
          piece = table.concat(parts)
        else
          local choice = tbl(tbl(d.choices)[1])
          if tbl(choice.delta).tool_calls then fail("Сервер отвечает только потоком: инструменты с ним не работают, выключите их") end
          piece = tbl(choice.delta).content
        end
        if type(piece) == "string" then text[#text + 1] = piece end
      end
    end
  end
  return table.concat(text)
end

local function remember(ctx, calls, raw)
  if not raw or not calls[1] then return end
  local id = turn_key(ctx, calls)
  if not raw_turns[id] then raw_order[#raw_order + 1] = id end
  raw_turns[id] = raw
  while #raw_order > 8 do raw_turns[table.remove(raw_order, 1)] = nil end
end

local call_counter = 0

local function exchange(ctx, messages, tools)
  local adapter = adapters[ctx.preset] or fail("Неизвестный формат API")
  local get = ctx.preset == "custom" and str(ctx.p.method) == "GET"
  local body = get and {} or adapter.build(ctx, messages, tools)
  if ctx.params then merge(body, ctx.params) end
  local url = build_url(ctx.u, endpoint(ctx.u, ctx.preset, ctx.model), ctx.query)
  local method = get and "GET" or "POST"
  local options = { method = method, headers = ctx.headers, timeout_ms = ctx.timeout }
  if method == "GET" then
    local values = custom_values(ctx, messages)
    url = url:gsub("{{([%a_]+)}}", function(name)
      local v = values[name]
      if v == nil or type(v) == "table" then fail("В URL нельзя подставить {{" .. name .. "}}") end
      return urlencode(tostring(v))
    end)
  end
  if method == "POST" then
    options.body = json.encode(body)
    if #options.body > 1024 * 1024 then fail("Запрос больше 1 МБ: очистите историю разговора") end
  end
  local response = request(ctx, url, options)
  local text_body = str(response.body)
  local ok, data = pcall(json.decode, text_body)
  if not ok then data = nil end
  if not response.ok then fail(http_error(response, data, ctx)) end

  local text, calls, raw, cut
  if text_body:match("^%s*data:") or text_body:match("^%s*event:") then
    text, calls = read_sse(text_body, ctx), {}
  else
    local message = server_message(data, ctx)
    if message then fail("Ошибка API: " .. clip(scrub(message, ctx.key), 200)) end
    local plain = ctx.preset == "custom" and trim(ctx.p.response_path) == ""
    if not plain and type(data) ~= "table" then
      fail("Неправильный формат ответа: вместо JSON " .. (text_body:match("^%s*<") and "пришла HTML-страница, проверьте URL" or "пришло что-то другое"))
    end
    local parsed
    parsed, text, calls, raw, cut = pcall(adapter.parse, data, ctx, text_body)
    if not parsed then fail("Неправильный формат ответа: структура не соответствует выбранному формату API") end
    if text == nil then fail("Неправильный формат ответа: в ответе нет текста. Проверьте «Формат API» и путь к тексту") end
  end

  text = trim((str(text):gsub("<think>.-</think>", "")))
  local seen, rewritten = {}, false
  for _, c in ipairs(calls) do
    if c.name == "" then fail("Неправильный формат ответа: вызов инструмента без имени") end
    if c.id == "" or #c.id > 128 or seen[c.id] then
      call_counter = call_counter + 1
      rewritten = true
      c.id = "bridge_" .. call_counter .. "_" .. math.random(100000, 999999)
    end
    seen[c.id] = true
    local good, args = pcall(json.decode, c.arguments)
    if not good or type(args) ~= "table" then fail("Модель прислала испорченные аргументы инструмента") end
  end
  if text == "" and #calls == 0 then
    if cut then fail("Пустой ответ: модель потратила весь лимит токенов на размышления. Увеличьте «Макс. токенов»") end
    fail("Неправильный формат ответа: пустой текст")
  end
  -- Если id пришлось заменить, исходный ответ с прежними id возвращать нельзя.
  -- У Gemini и Ollama id в ответе не обязателен, там он нужен.
  if #calls > 0 and (not rewritten or ctx.preset == "gemini" or ctx.preset == "ollama") then
    remember(ctx, calls, raw)
  end
  return clip(text, MAX_ANSWER), calls
end

-- STT получает WAV от ядра и передаёт его отдельной частью multipart.
local function transcribe_audio(ctx, audio_b64, language)
  if str(audio_b64) == "" then fail("Нет аудиозаписи для распознавания") end
  local headers = {}
  for name, value in pairs(ctx.headers) do
    -- Boundary формирует HTTP-клиент.
    if name:lower() ~= "content-type" then headers[name] = value end
  end
  local parts = {
    { name = "model", value = ctx.model },
    { name = "file", filename = "audio.wav", content_type = "audio/wav", data_base64 = audio_b64 },
  }
  if trim(language) ~= "" then parts[#parts + 1] = { name = "language", value = trim(language) } end
  if ctx.params then
    for name, value in pairs(ctx.params) do
      if name ~= "model" and name ~= "file" and name ~= "language"
        and (type(value) == "string" or type(value) == "number" or type(value) == "boolean") then
        parts[#parts + 1] = { name = name, value = tostring(value) }
      end
    end
  end
  local url = build_url(ctx.u, endpoint(ctx.u, ctx.preset, ctx.model), ctx.query)
  local response = request(ctx, url, { method = "POST", headers = headers, multipart = parts, timeout_ms = ctx.timeout })
  local ok, data = pcall(json.decode, str(response.body))
  if not ok then data = nil end
  if not response.ok then fail(http_error(response, data, ctx)) end
  local message = server_message(data, ctx)
  if message then fail("Ошибка API: " .. clip(scrub(message, ctx.key), 200)) end
  if type(data) ~= "table" or type(data.text) ~= "string" then
    fail("Неправильный формат ответа: ожидался JSON с полем text")
  end
  return data.text
end

---------------------------------------------------------------- проверка подключения

local function list_models(ctx)
  if ctx.preset == "custom" or ctx.preset == "transcription" then return nil end
  local ok, result = pcall(function()
    local response = request(ctx, build_url(ctx.u, models_url(ctx.u, ctx.preset), ctx.query),
      { headers = ctx.headers, timeout_ms = 3000 })
    if not response.ok then return nil end
    local data = json.decode(response.body)
    local ids = {}
    for _, m in ipairs(tbl(data.data or data.models)) do
      local id = str(m.id) ~= "" and m.id or str(m.name)
      if id ~= "" then ids[#ids + 1] = (id:gsub("^models/", "")) end
    end
    return #ids > 0 and ids or nil
  end)
  if ok then return result end
end

local function problem(e)
  if type(e) == "table" and e.bridge then return e.bridge end
  return "Внутренняя ошибка плагина"
end

local function check(name)
  local p = find_profile(name)
  if not p then return "Подключение не найдено. Сохраните настройки и повторите" end
  local ok, ctx = pcall(context, p)
  if not ok then return "❌ " .. problem(ctx) end
  ctx.timeout = math.min(ctx.timeout, 14000)
  local good, answer
  if ctx.preset == "transcription" then
    -- Короткий WAV с тишиной проверяет формат запроса и ответа.
    good, answer = pcall(transcribe_audio, ctx, "UklGRqQMAABXQVZFZm10IBAAAAABAAEAgD4AAAB9AAACABAAZGF0YYAMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==", "")
  else
    good, answer = pcall(exchange, ctx, { { role = "user", content = "Ответь одним словом: готов" } }, {})
  end
  if good then
    return clip("✅ «" .. p.name .. "»: подключение работает, модель " .. (ctx.model ~= "" and ctx.model or "по умолчанию")
      .. " отвечает: " .. clip(answer, 120), 480)
  end
  local text = "❌ " .. problem(answer)
  if text:find("HTTP 404", 1, true) or text:find("HTTP 400", 1, true) then
    local ids = list_models(ctx)
    if ids then
      local found = false
      for _, id in ipairs(ids) do if id == ctx.model then found = true end end
      if found then text = text .. ". Модель есть в списке сервера"
      else
        text = text .. ". Модели «" .. clip(ctx.model, 40) .. "» нет у сервера. Доступны: "
          .. table.concat(ids, ", ", 1, math.min(#ids, 8))
      end
    end
  end
  return clip(text, 480)
end

---------------------------------------------------------------- панель и статус

local function choose(label)
  local options = {}
  for _, p in ipairs(profiles()) do
    if #options < 100 and not p.duplicate then options[#options + 1] = { value = p.name, label = p.name } end
  end
  return { prompt = { type = "select", step = "pick", label = label, options = options } }
end

local function ask_key(p)
  if p.unnamed then return { message = "❌ Сначала дайте подключению название и сохраните: ключ привязывается к нему" } end
  local ok, u = pcall(parse_url, p.url)
  if not ok then return { message = "❌ Сначала исправьте URL: " .. problem(u) } end
  pending_key_profile = { name = p.name, origin = u.origin }
  return { prompt = { type = "password", step = "secret",
                      label = clip("Ключ для «" .. clip(p.name, 40) .. "» → " .. u.origin, 110) } }
end

local function action(args)
  local id, step, value = args.action, str(args.step), str(args.value)
  local all = profiles()
  if #all == 0 then return { message = "Сначала добавьте подключение и нажмите «Сохранить»" } end
  if id == "check" then
    if step == "pick" then return { message = check(value) } end
    if #all == 1 then return { message = check(all[1].name) } end
    return choose("Какое подключение проверить?")
  end
  if id == "set-key" then
    if step == "secret" then
      local target = pending_key_profile
      pending_key_profile = nil
      local token = trim(value)
      if not target then return { message = "Начните заново: нажмите «Задать API-ключ»" } end
      if token == "" or token:find("[%c]") then return { message = "❌ Ключ пустой или содержит переносы строк" } end
      local data = secrets()
      data[target.name] = { token = token, origin = target.origin }
      jarvis.store.set(SECRETS, data)
      return { message = clip("Ключ для «" .. target.name .. "» сохранён. Нажмите «Проверить подключение»", 480) }
    end
    if step == "pick" then
      local p = find_profile(value)
      if not p then return { message = "Подключение не найдено" } end
      return ask_key(p)
    end
    if #all == 1 then return ask_key(all[1]) end
    return choose("Для какого подключения ключ?")
  end
  if id == "del-key" then
    local name = step == "pick" and value or (#all == 1 and all[1].name)
    if not name then return choose("У какого подключения удалить ключ?") end
    local data = secrets()
    local had = data[name] ~= nil
    data[name] = nil
    jarvis.store.set(SECRETS, next(data) and data or nil)
    return { message = clip(had and ("Ключ «" .. name .. "» удалён") or ("У «" .. name .. "» нет ключа"), 480) }
  end
  return { message = "Неизвестное действие" }
end

local function update_status()
  local ok, p = pcall(active_profile)
  if not ok then return jarvis.status(clip(problem(p), 190)) end
  local fine, ctx = pcall(context, p)
  if not fine then return jarvis.status(clip(problem(ctx), 190)) end
  jarvis.status(clip("Активно: " .. p.name .. (ctx.model ~= "" and " · " .. ctx.model or ""), 190))
end

-- Удалённые подключения не должны оставлять ключи. Пустой список не трогаем:
-- так выглядят и настройки, которые ядро не смогло прочитать.
local function forget_orphans()
  local all = profiles()
  if #all == 0 then return end
  local names, data, changed = {}, secrets(), false
  for _, p in ipairs(all) do names[p.name] = true end
  for name in pairs(data) do
    if not names[name] then data[name], changed = nil, true end
  end
  if changed then jarvis.store.set(SECRETS, next(data) and data or nil) end
end

return {
  init = update_status,

  configure = function()
    forget_orphans()
    update_status()
  end,

  panel_action = function(args)
    local ok, result = pcall(action, args)
    update_status()
    if ok then return result end
    return { message = clip("❌ " .. problem(result), 480) }
  end,

  page_render = function(params)
    local values = tbl(params.values)
    local options = {}
    for _, p in ipairs(profiles(values.profiles and values or nil)) do
      if not p.duplicate then
        options[#options + 1] = { value = p.name, label = p.name .. (str(p.model) ~= "" and " · " .. p.model or "") }
      end
    end
    return { fields = { active = { options = options } } }
  end,

  transcribe = function(req)
    local ok, result = pcall(function()
      local selected, model
      local requested = trim(req.model)
      for _, p in ipairs(profiles()) do
        if p.preset == "transcription" and not p.duplicate then
          if not selected then selected = p end
          if requested == p.name then selected, model = p, nil; break end
          local prefix = p.name .. "/"
          if requested:sub(1, #prefix) == prefix then selected, model = p, requested:sub(#prefix + 1); break end
          if requested ~= "" and requested == trim(p.model) then selected, model = p, requested; break end
        end
      end
      if not selected then fail("Добавьте подключение с форматом OpenAI Audio Transcriptions") end
      if requested ~= "" and not model and requested ~= selected.name then model = requested end
      local ctx = context(selected, model)
      return { text = transcribe_audio(ctx, req.audio_b64, req.language) }
    end)
    if ok then return result end
    error(problem(result), 0)
  end,

  chat = function(req)
    local ok, result = pcall(function()
      local p, model = select_profile(req.model)
      local ctx = context(p, model)
      if ctx.preset == "transcription" then fail("Для LLM выберите текстовое подключение") end
      local tools = {}
      if p.tools ~= false and ctx.preset ~= "custom" then tools = tbl(req.tools) end
      local text, calls = exchange(ctx, req.messages, tools)
      if #calls > 0 then
        if #tools == 0 then fail("Модель вызвала инструмент, хотя инструменты выключены") end
        return { text = text, tool_calls = calls }
      end
      return text
    end)
    if ok then return result end
    error(problem(result), 0)
  end,
}
