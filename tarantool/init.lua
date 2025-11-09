
box.cfg{
  listen = os.getenv('TARANTOOL_LISTEN') or '0.0.0.0:3301',
  memtx_memory = 256 * 1024 * 1024,
}

-- юзер/права (если не используешь официальный entrypoint c TARANTOOL_USER_NAME)
local u = os.getenv('TARANTOOL_USER_NAME') or 'guest'
if u ~= 'guest' then
  if not box.schema.user.exists(u) then
    box.schema.user.create(u, { password = os.getenv('TARANTOOL_USER_PASSWORD') or '' })
  end
  box.schema.user.grant(u, 'read,write,execute', 'universe', nil, { if_not_exists = true })
else
  -- dev-режим
  box.schema.user.grant('guest', 'read,write,execute', 'universe', nil, { if_not_exists = true })
end

-- Space: messages
local s = box.space.messages
if not s then
  s = box.schema.space.create('messages', { if_not_exists = true })

  -- формат кортежа: {from, to, text, ts_iso}
  s:format({
    { name = 'from',  type = 'string' },
    { name = 'to',    type = 'string' },
    { name = 'text',  type = 'string' },
    { name = 'ts',    type = 'string' }, -- RFC3339Nano
  })

  -- PK: (from,to,ts) — ОБЯЗАТЕЛЬНО unique=true
  s:create_index('pk', {
    type = 'TREE',
    unique = true,
    parts = {
      {field = 'from', type = 'string'},
      {field = 'to',   type = 'string'},
      {field = 'ts',   type = 'string'},
    },
    if_not_exists = true,
  })

  -- Для /dialog/: LIST по паре пользователей: сортировка по ts
  s:create_index('dialog', {
    type = 'TREE',
    unique = false,
    parts = {
      {field = 'from', type = 'string'},
      {field = 'to',   type = 'string'},
      {field = 'ts',   type = 'string'},
    },
    if_not_exists = true,
  })

  -- Для /dialogs: быстрый поиск последних сообщений по пользователю (cover index)
  s:create_index('by_user_ts', {
    type = 'TREE',
    unique = false,
    parts = {
      {field = 'from', type = 'string'},
      {field = 'ts',   type = 'string'},
    },
    if_not_exists = true,
  })
end

-- ==== UDF ====

-- insert message
function udf_send_message(from, to, text, ts_iso)
  box.space.messages:insert{ from, to, text, ts_iso }
  return true
end

-- get dialog (a<->b), limit/offset по ts
function udf_get_dialog(a, b, limit, offset)
  limit = limit or 100
  offset = offset or 0
  local res = {}
  -- прямое направление
  for _, t in box.space.messages.index.dialog:pairs{a, b} do
    table.insert(res, t)
  end
  -- обратное направление
  for _, t in box.space.messages.index.dialog:pairs{b, a} do
    table.insert(res, t)
  end
  -- отсортируем по ts (ISO строка — лексикографически = хронологически)
  table.sort(res, function(x, y) return x[4] < y[4] end)
  -- пагинация
  local out = {}
  local from_i = offset + 1
  local to_i   = math.min(#res, offset + limit)
  for i = from_i, to_i do table.insert(out, res[i]) end
  return out
end

-- list dialogs for user (peer, last_text, ts_iso)
function udf_list_user_dialogs(user, limit, offset)
  limit = limit or 100
  offset = offset or 0
  local last = {} -- key: peer, val: {peer, text, ts}
  for _, t in box.space.messages.index.by_user_ts:pairs{user} do
    local peer = t[2] -- to
    if not last[peer] or last[peer][3] < t[4] then
      last[peer] = { peer, t[3], t[4] }
    end
  end
  -- также сообщения, где пользователь был в поле 'to'
  -- (т.к. by_user_ts индекс по from, сделаем прямой обход по space)
  for _, t in box.space.messages:pairs() do
    if t[2] == user then
      local peer = t[1]
      if not last[peer] or last[peer][3] < t[4] then
        last[peer] = { peer, t[3], t[4] }
      end
    end
  end
  local arr = {}
  for _, v in pairs(last) do table.insert(arr, v) end
  table.sort(arr, function(x, y) return x[3] > y[3] end) -- по убыванию ts
  -- пагинация
  local out = {}
  local from_i = offset + 1
  local to_i   = math.min(#arr, offset + limit)
  for i = from_i, to_i do table.insert(out, arr[i]) end
  return out
end

box.schema.func.create('udf_send_message',       { if_not_exists = true })
box.schema.func.create('udf_get_dialog',         { if_not_exists = true })
box.schema.func.create('udf_list_user_dialogs',  { if_not_exists = true })
