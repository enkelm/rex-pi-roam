-- Shared persistent NDJSON stdio bridge between Rex Lua blocks and Pi Roam's Chord server.
-- Runs inside a single plugin-level rex.after(0, ...) coroutine so the Node Chord bridge
-- stays alive for the plugin's entire lifetime and stops cleanly on reload/shutdown.

local M = {}

local proc = nil
local supervisor_started = false
local stdout_buf = ""
local next_req_id = 1
local pending = {}       -- req_id -> callback(ok, result_or_err)
local subs = {}          -- sub_id -> { type, args, on_event }
local status_cbs = {}    -- key -> fn(status)
local inbox_cbs = {}     -- key -> fn(requests)
local queued_msgs = {}   -- messages queued while bridge is starting

M.status = {
  connected = false,
  port = 8799,
  baseUrl = "http://127.0.0.1:8799",
  me = nil,
  error = "Connecting to Pi Roam…",
}
M.inbox = {}

local function file_exists(path)
  local f = io.open(path, "r")
  if f then f:close() return true end
  return false
end

local function script_dir()
  local info = debug.getinfo(1, "S")
  local src = info and info.source or ""
  if src:sub(1, 1) == "@" then
    src = src:sub(2)
  end
  local dir = src:match("^(.*)/lib/bridge%.lua$")
  if dir and file_exists(dir .. "/bridge/bridge.mjs") then
    return dir
  end
  local home = os.getenv("HOME") or ""
  local candidates = {
    (os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")) .. "/rex/rex-pi-roam",
    home .. "/Projects/oss/rex-pi-roam",
  }
  for _, c in ipairs(candidates) do
    if file_exists(c .. "/bridge/bridge.mjs") then
      return c
    end
  end
  return dir or "."
end

local function find_node_bin()
  local override = os.getenv("PI_ROAM_NODE")
  if override and override ~= "" then
    return override
  end
  local home = os.getenv("HOME") or ""
  local support = os.getenv("PI_ROAM_SUPPORT_DIR") or (home .. "/Library/Application Support/Pi")
  local r = rex.exec({
    "/bin/sh",
    "-c",
    'ls -td "' .. support .. '/runtime"/*/node/bin/node 2>/dev/null | head -n 1',
  }, { timeout = 3 })
  if r and r.ok and r.stdout then
    local bin = r.stdout:gsub("%s+$", "")
    if bin ~= "" then return bin end
  end
  local path_bin = rex.exec({ "/bin/sh", "-c", "command -v node" }, {
    env = { PATH = rex.exec.login_path() },
    timeout = 3,
  })
  if path_bin and path_bin.ok and path_bin.stdout then
    local bin = path_bin.stdout:gsub("%s+$", "")
    if bin ~= "" then return bin end
  end
  return "node"
end

local function notify_status()
  for _, cb in pairs(status_cbs) do
    local ok, err = pcall(cb, M.status)
    if not ok then
      rex.log("warn", "pi-roam status cb failed: " .. tostring(err))
    end
  end
end

local function notify_inbox()
  for _, cb in pairs(inbox_cbs) do
    local ok, err = pcall(cb, M.inbox)
    if not ok then
      rex.log("warn", "pi-roam inbox cb failed: " .. tostring(err))
    end
  end
end

local function write_msg(tbl)
  local encoded, err = rex.json.encode(tbl)
  if not encoded then
    return false, tostring(err)
  end
  if not proc or not proc:running() then
    queued_msgs[#queued_msgs + 1] = encoded .. "\n"
    return true
  end
  return proc:write(encoded .. "\n")
end

local function flush_queued_and_subs()
  if not proc or not proc:running() then return end
  for sub_id, entry in pairs(subs) do
    local args = {}
    for k, v in pairs(entry.args or {}) do args[k] = v end
    args.sub = sub_id
    args.type = entry.type
    local enc = rex.json.encode({ op = "sub", args = args })
    if enc then proc:write(enc .. "\n") end
  end
  local q = queued_msgs
  queued_msgs = {}
  for _, line in ipairs(q) do
    proc:write(line)
  end
end

local function handle_line(line)
  if line == "" then return end
  local ok, msg = pcall(rex.json.decode, line)
  if not ok or type(msg) ~= "table" then
    rex.log("warn", "pi-roam bridge bad JSON line: " .. tostring(line):sub(1, 160))
    return
  end

  if msg.id ~= nil then
    local cb = pending[msg.id]
    pending[msg.id] = nil
    if cb then
      local cok, cerr = pcall(cb, msg.ok == true, msg.ok and msg.result or msg.error)
      if not cok then
        rex.log("warn", "pi-roam rpc cb error: " .. tostring(cerr))
      end
    end
    return
  end

  if msg.event == "status" then
    local p = msg.port or M.status.port or 8799
    M.status = {
      connected = msg.connected == true,
      port = p,
      baseUrl = msg.baseUrl or ("http://127.0.0.1:" .. tostring(p)),
      me = msg.me or M.status.me,
      error = msg.error,
    }
    notify_status()
    return
  end

  if msg.event == "inbox" then
    M.inbox = type(msg.requests) == "table" and msg.requests or {}
    notify_inbox()
    return
  end

  if msg.sub and subs[msg.sub] then
    local entry = subs[msg.sub]
    if entry.on_event then
      local cok, cerr = pcall(entry.on_event, msg.event, msg.data)
      if not cok then
        rex.log("warn", "pi-roam sub cb error (" .. tostring(msg.sub) .. "): " .. tostring(cerr))
      end
    end
  end
end

local function run_supervisor()
  local root = script_dir()
  local bridge_js = root .. "/bridge/bridge.mjs"
  local node_bin = find_node_bin()

  while true do
    stdout_buf = ""
    M.status.connected = false
    M.status.error = "Connecting to Pi Roam…"
    notify_status()

    local h, err = rex.exec.start({ node_bin, bridge_js }, {
      stdin = true,
      timeout = 31536000, -- 1 year (overrides Rex's 30s default exec timeout)
      stdout = function(chunk)
        stdout_buf = stdout_buf .. chunk
        while true do
          local nl = stdout_buf:find("\n", 1, true)
          if not nl then break end
          local line = stdout_buf:sub(1, nl - 1):gsub("\r$", "")
          stdout_buf = stdout_buf:sub(nl + 1)
          handle_line(line)
        end
      end,
      stderr = function(chunk)
        for line in chunk:gmatch("[^\r\n]+") do
          rex.log("warn", "pi-roam bridge: " .. line)
        end
      end,
    })

    if not h then
      M.status.connected = false
      M.status.error = "Failed to start bridge: " .. tostring(err)
      notify_status()
      rex.sleep(3)
    else
      proc = h
      flush_queued_and_subs()
      local res = h:wait()
      if proc == h then proc = nil end
      M.status.connected = false
      M.status.error = "Bridge disconnected (code=" .. tostring(res and res.code) .. "); reconnecting…"
      notify_status()
      rex.sleep(2)
    end
  end
end

function M.start_supervisor()
  if supervisor_started then return end
  supervisor_started = true
  rex.after(0, run_supervisor)
end

function M.restart()
  if proc and proc:running() then
    pcall(function() proc:kill("SIGTERM") end)
  end
end

function M.on_status(key, cb)
  status_cbs[key] = cb
end

function M.off_status(key)
  status_cbs[key] = nil
end

function M.on_inbox(key, cb)
  inbox_cbs[key] = cb
end

function M.off_inbox(key)
  inbox_cbs[key] = nil
end

function M.subscribe(sub_id, sub_type, args, on_event)
  subs[sub_id] = { type = sub_type, args = args or {}, on_event = on_event }
  local payload_args = {}
  for k, v in pairs(args or {}) do payload_args[k] = v end
  payload_args.sub = sub_id
  payload_args.type = sub_type
  write_msg({ op = "sub", args = payload_args })
end

function M.unsubscribe(sub_id)
  if subs[sub_id] then
    subs[sub_id] = nil
    write_msg({ op = "unsub", args = { sub = sub_id } })
  end
end

function M.request(op, args, cb)
  local id = next_req_id
  next_req_id = next_req_id + 1
  if cb then
    pending[id] = cb
  end
  local ok, err = write_msg({ id = id, op = op, args = args or {} })
  if not ok and cb then
    pending[id] = nil
    pcall(cb, false, err or "write failed")
  end
end

function M.get_root()
  return script_dir()
end

function M.get_node_bin()
  return find_node_bin()
end

return M
