-- dialog_benchmark_debug.lua
-- 1/3 POST /dialog/:peer/send, 1/3 GET /dialog/:peer/list, 1/3 GET /dialogs
-- Счётчики ведутся внутри потоков через wrk.thread:get/set и агрегируются в done().

math.randomseed(os.time())

local uuid_v4  = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"
local uuid_any = "^[%x%-]+$"

local all_users, all_tokens = {}, {}
local threads = {}  -- список потоков для агрегации в done()

local function randstr(n)
  local t = {}
  for i = 1, n do t[i] = string.char(math.random(97,122)) end
  return table.concat(t)
end

local function read_lines(path, filter)
  local arr = {}
  local f = io.open(path, "r"); if not f then error("cannot open file "..path) end
  for line in f:lines() do
    line = line:match("^%s*(.-)%s*$")
    if line ~= "" and (not filter or filter(line)) then table.insert(arr, line) end
  end
  f:close(); return arr
end

-- ===== setup(thread): регистрируем поток и инициализируем его счётчики =====
function setup(thread)
  table.insert(threads, thread)
  -- стартовые значения счётчиков в *контексте* потока
  thread:set("ok", 0)
  thread:set("err", 0)
  thread:set("send", 0)
  thread:set("list", 0)
  thread:set("dialogs", 0)
  -- популярные коды
  for _, c in ipairs({200,201,204,400,401,403,404,409,429,500,502,503}) do
    thread:set("code_"..c, 0)
  end
end

-- ===== init(args): вызывается в каждом потоке =====
function init(args)
  -- грузим входные файлы в первом потоке; остальные увидят готовые таблицы
  if #all_users == 0 then
    local users_path  = args[1] or "user_ids.txt"
    local tokens_path = args[2] or "tokens.txt"
    all_users = read_lines(users_path, function(l) return #l==36 and l:match(uuid_v4) end)
    if #all_users == 0 then
      all_users = read_lines(users_path, function(l) return #l==36 and l:match(uuid_any) end)
    end
    all_tokens = read_lines(tokens_path)

    print("=== Benchmark Init ===")
    print("Users loaded:  " .. #all_users)
    print("Tokens loaded: " .. #all_tokens)
    if #all_users  > 0 then print("First user:  " .. all_users[1]) end
    if #all_tokens > 0 then print("First token: " .. all_tokens[1]) end

    if #all_users == 0  then error("no valid UUIDs in "..users_path) end
    if #all_tokens == 0 then error("no tokens found in "..tokens_path) end
  end

  -- привязываем к этому потоку конкретного пользователя/токен
  local tid = tonumber(wrk.thread:get("id")) or #threads  -- wrk сам id не даёт, fallback по длине
  local ui  = ((tid - 1) % #all_users)  + 1
  local ti  = ((tid - 1) % #all_tokens) + 1

  local user_id = all_users[ui]
  local token   = all_tokens[ti]

  -- список получателей (все, кроме себя)
  local receivers = {}
  for _, u in ipairs(all_users) do if u ~= user_id then table.insert(receivers, u) end end
  if #receivers == 0 then receivers = { user_id } end
  local ri = 0
  local function next_peer() ri = ri + 1; if ri > #receivers then ri = 1 end; return receivers[ri] end

  local headers_send = { ["Authorization"]="Bearer "..token, ["Content-Type"]="application/json" }
  local headers_get  = { ["Authorization"]="Bearer "..token }

  -- ГЛОБАЛЬНАЯ функция request, вызываемая wrk
  request = function()
    local r = math.random()
    if r < 0.3333 then
      wrk.thread:set("send", (wrk.thread:get("send") or 0) + 1)
      local peer = next_peer()
      local body = string.format('{"text":"%s"}', randstr(40))
      local path = "/dialog/" .. peer .. "/send"
      return wrk.format("POST", path, headers_send, body)
    elseif r < 0.6666 then
      wrk.thread:set("list", (wrk.thread:get("list") or 0) + 1)
      local peer = next_peer()
      local path = "/dialog/" .. peer .. "/list?limit=100&offset=0"
      return wrk.format("GET", path, headers_get)
    else
      wrk.thread:set("dialogs", (wrk.thread:get("dialogs") or 0) + 1)
      local path = "/dialogs?limit=100&offset=0"
      return wrk.format("GET", path, headers_get)
    end
  end

  -- обработчик ответов *в контексте потока*: инкрементим thread-локальные счётчики
  response = function(status, headers, body)
    local key = "code_"..tostring(status)
    if wrk.thread:get(key) ~= nil then
      wrk.thread:set(key, wrk.thread:get(key) + 1)
    end
    if status >= 200 and status < 300 then
      wrk.thread:set("ok", (wrk.thread:get("ok") or 0) + 1)
    else
      wrk.thread:set("err", (wrk.thread:get("err") or 0) + 1)
    end
  end
end

-- ===== done(): агрегируем по всем потокам =====
function done(summary, latency, requests)
  local OK, ERR = 0, 0
  local SEND, LIST, DIALOGS = 0, 0, 0
  local codes = {200,201,204,400,401,403,404,409,429,500,502,503}
  local code_tot = {}

  for _, t in ipairs(threads) do
    OK      = OK      + (t:get("ok") or 0)
    ERR     = ERR     + (t:get("err") or 0)
    SEND    = SEND    + (t:get("send") or 0)
    LIST    = LIST    + (t:get("list") or 0)
    DIALOGS = DIALOGS + (t:get("dialogs") or 0)
    for _, c in ipairs(codes) do
      code_tot[c] = (code_tot[c] or 0) + (t:get("code_"..c) or 0)
    end
  end

  print("\n=== Benchmark Results ===")
  print(string.format("OK: %d, ERR: %d", OK, ERR))
  print(string.format("Routes: send=%d, list=%d, dialogs=%d", SEND, LIST, DIALOGS))
  print("\nStatus histogram (common codes):")
  for _, c in ipairs(codes) do
    if (code_tot[c] or 0) > 0 then
      print(string.format("  %d: %d", c, code_tot[c]))
    end
  end
end
