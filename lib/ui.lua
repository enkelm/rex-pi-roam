-- Terminal-theme-native TUI styling, formatting, and native Rex block launchers.
-- Uses ONLY standard 16 ANSI colors + attributes (zero hardcoded RGB/hex) so every view
-- automatically harmonizes with the user's active Rex light/dark terminal theme.

local M = {}

M.styles = {
  -- Primary / structural (inherits terminal default fg/bg)
  plain          = rex.tui.style{},
  bold           = rex.tui.style{ bold = true },
  dim            = rex.tui.style{ dim = true },
  italic         = rex.tui.style{ italic = true },
  underline      = rex.tui.style{ underline = true },
  reverse        = rex.tui.style{ reverse = true },
  selected       = rex.tui.style{ bold = true, reverse = true },
  title          = rex.tui.style{ bold = true },
  divider        = rex.tui.style{ dim = true },

  -- Navigation, tabs & chrome
  pi_brand       = rex.tui.style{ bold = true, fg = "magenta" },
  tab_active     = rex.tui.style{ bold = true, fg = "cyan", underline = true },
  tab_dim        = rex.tui.style{ dim = true },
  plus_action    = rex.tui.style{ bold = true, fg = "green" },
  new_action     = rex.tui.style{ bold = true, fg = "green" },
  search_action  = rex.tui.style{ fg = "blue" },
  pin_star       = rex.tui.style{ fg = "yellow" },
  session_active = rex.tui.style{ bold = true, fg = "cyan" },
  project        = rex.tui.style{ bold = true, fg = "blue" },
  session        = rex.tui.style{},

  -- Composer & footer metadata
  border_focus   = rex.tui.style{ fg = "cyan" },
  border_dim     = rex.tui.style{ dim = true },
  send_ok        = rex.tui.style{ bold = true, fg = "green" },
  stop_btn       = rex.tui.style{ bold = true, fg = "red" },
  model_name     = rex.tui.style{ fg = "cyan" },
  model_think    = rex.tui.style{ fg = "magenta" },
  location       = rex.tui.style{ fg = "blue" },
  cache_hit      = rex.tui.style{ fg = "green" },
  cost           = rex.tui.style{ fg = "green" },

  -- Rich Markdown & transcript
  h1             = rex.tui.style{ bold = true, fg = "bright_cyan" },
  h2             = rex.tui.style{ bold = true, fg = "blue" },
  h3             = rex.tui.style{ bold = true, fg = "cyan" },
  code_inline    = rex.tui.style{ fg = "cyan" },
  code_fence     = rex.tui.style{ dim = true },
  code_lang      = rex.tui.style{ bold = true, fg = "magenta" },
  code_body      = rex.tui.style{ fg = "green" },
  quote_bar      = rex.tui.style{ fg = "magenta" },
  quote_text     = rex.tui.style{ dim = true, italic = true },
  bullet         = rex.tui.style{ fg = "cyan" },
  link_url       = rex.tui.style{ fg = "blue", underline = true },
  user_border    = rex.tui.style{ fg = "cyan" },
  user_hdr       = rex.tui.style{ bold = true, fg = "cyan" },
  other_border   = rex.tui.style{ fg = "blue" },
  other_hdr      = rex.tui.style{ bold = true, fg = "blue" },
  mention        = rex.tui.style{ fg = "magenta" },
  sending        = rex.tui.style{ fg = "yellow" },
  timestamp      = rex.tui.style{ dim = true },
  thinking_hdr   = rex.tui.style{ dim = true, fg = "magenta" },
  thinking       = rex.tui.style{ dim = true, italic = true },
  tool_ok        = rex.tui.style{ fg = "green" },
  tool_err       = rex.tui.style{ fg = "red" },
  tool_name      = rex.tui.style{ fg = "magenta" },
  tool_dim       = rex.tui.style{ dim = true },
  spinner        = rex.tui.style{ bold = true, fg = "yellow" },
  marker         = rex.tui.style{ dim = true, fg = "blue" },
  error_banner   = rex.tui.style{ bold = true, fg = "red" },
  scrollbar      = rex.tui.style{ dim = true },
  scrollbar_thumb = rex.tui.style{ fg = "cyan" },

  -- Git diff
  diff_add       = rex.tui.style{ fg = "green" },
  diff_del       = rex.tui.style{ fg = "red" },
  diff_hunk      = rex.tui.style{ bold = true, fg = "cyan" },
  diff_hdr       = rex.tui.style{ bold = true, fg = "blue" },

  -- Semantic accents (mapped through terminal theme ANSI palette)
  accent         = rex.tui.style{ bold = true, fg = "cyan" },
  cyan           = rex.tui.style{ fg = "cyan" },
  link           = rex.tui.style{ fg = "blue" },
  ok             = rex.tui.style{ fg = "green" },
  ok_bold        = rex.tui.style{ bold = true, fg = "green" },
  warn           = rex.tui.style{ fg = "yellow" },
  warn_bold      = rex.tui.style{ bold = true, fg = "yellow" },
  warn_bar       = rex.tui.style{ fg = "yellow", reverse = true },
  err            = rex.tui.style{ fg = "red" },
  err_bold       = rex.tui.style{ bold = true, fg = "red" },
  thing          = rex.tui.style{ fg = "magenta" },
  cmd_name       = rex.tui.style{ bold = true, fg = "cyan" },
}

M.SPINNER_FRAMES = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

function M.key_match(ev)
  local k = ev and ev.key or ""
  local t = ev and ev.text or ""
  local ch = (t ~= "") and t or k
  return k, ch
end

function M.is_esc(ev)
  local k = ev and ev.key or ""
  return k == "esc" or k == "escape"
end

function M.is_left_click(ev)
  if type(ev) ~= "table" then return false end
  local kind = ev.kind or ev.action or ev.type or ""
  if kind ~= "press" then return false end
  local btn = ev.button
  return btn == nil or btn == "left" or btn == 0 or btn == 1
end

function M.is_right_click(ev)
  if type(ev) ~= "table" then return false end
  local kind = ev.kind or ev.action or ev.type or ""
  if kind ~= "press" then return false end
  local btn = ev.button
  return btn == "right" or btn == "secondary" or btn == 2 or btn == 3
end

local function clamp_num(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local attached_sessions = {}

-- Compute exact normalized window rectangle { x, y, w, h } in [0, 1] for a block
-- by querying `session.view` (attaching once via `session.attach` if needed; never inside pcall!).
function M.block_window_rect(block_id)
  local fallback = { x = 0, y = 0, w = 1, h = 1 }
  if not block_id or block_id == "" then return fallback end

  local target = M.resolve_block(block_id)
  if not target or not target.session_id then return fallback end

  local sid = target.session_id
  local view
  if attached_sessions[sid] then
    view = rex.call("session.view", { session_id = sid })
  end
  if type(view) ~= "table" or type(view.windows) ~= "table" then
    local attached = rex.call("session.attach", { session_id = sid })
    if type(attached) == "table" and type(attached.view) == "table" then
      attached_sessions[sid] = true
      view = attached.view
    end
  end
  if type(view) ~= "table" or type(view.windows) ~= "table" then return fallback end

  local target_bid = target.block_id or block_id
  local target_wid = target.window_id

  local function walk(node)
    if type(node) ~= "table" then return nil end
    if node.block_id == target_bid and type(node.rect) == "table" then
      local r = node.rect
      local rx = tonumber(r[1] ~= nil and r[1] or r.x)
      local ry = tonumber(r[2] ~= nil and r[2] or r.y)
      local rw = tonumber(r[3] ~= nil and r[3] or r.w)
      local rh = tonumber(r[4] ~= nil and r[4] or r.h)
      if rx and ry and rw and rh then
        return { x = rx, y = ry, w = rw, h = rh }
      end
    end
    if type(node.split) == "table" then
      local found = walk(node.split.before)
      if found then return found end
      found = walk(node.split.after)
      if found then return found end
    end
    if type(node.before) == "table" then
      local found = walk(node.before)
      if found then return found end
    end
    if type(node.after) == "table" then
      local found = walk(node.after)
      if found then return found end
    end
    return nil
  end

  local function search_windows(only_wid)
    for _, win in ipairs(view.windows) do
      local wid = win and (win.window_id or win.id)
      if not only_wid or not wid or wid == only_wid then
        for _, layer in ipairs((win and win.layers) or {}) do
          local found = walk(layer and layer.layout)
          if found then return found end
        end
      end
    end
    return nil
  end

  if target_wid and target_wid ~= "" then
    local found = search_windows(target_wid)
    if found then return found end
  end
  return search_windows(nil) or fallback
end

-- Compute compact normalized floating menu bounds { x, y, w, h } anchored right at
-- the mouse pointer (ev.x, ev.y) in `block`, with smart edge flipping.
function M.cursor_menu_bounds(block, ev, menu_cols, menu_rows)
  local rect = M.block_window_rect(block and block.id)
  local fw = math.max(1, (block and block.cache and tonumber(block.cache.frame_w)) or 80)
  local fh = math.max(1, (block and block.cache and tonumber(block.cache.frame_h)) or 30)

  local total_cols = fw / math.max(0.05, rect.w)
  local total_rows = fh / math.max(0.05, rect.h)

  local cx = math.max(1, math.min(fw, tonumber(ev and ev.x) or 1))
  local cy = math.max(1, math.min(fh, tonumber(ev and ev.y) or 1))
  local win_x = rect.x + ((cx - 1) / fw) * rect.w
  local win_y = rect.y + ((cy - 1) / fh) * rect.h

  local cols = tonumber(menu_cols) or 30
  local rows = tonumber(menu_rows) or 10
  local bw = clamp_num(cols / total_cols, 0.11, 0.36)
  local bh = clamp_num(rows / total_rows, 0.10, 0.44)

  local x
  if win_x + bw <= 0.99 then
    x = clamp_num(win_x, 0.01, math.max(0.01, 0.99 - bw))
  else
    x = clamp_num(win_x - bw, 0.01, math.max(0.01, 0.99 - bw))
  end

  local y
  if win_y + bh <= 0.97 then
    y = clamp_num(win_y, 0.02, math.max(0.02, 0.97 - bh))
  else
    y = clamp_num(win_y - bh, 0.02, math.max(0.02, 0.97 - bh))
  end

  return { x = x, y = y, w = bw, h = bh }
end

-- Responsive Chat & Composer column width for a given pane width.
function M.chat_column_width(frame_w)
  local w = math.max(1, math.floor(tonumber(frame_w) or 80))
  if w <= 104 then
    return math.max(36, w - 4)
  end
  return math.min(144, math.max(96, math.floor(w * 0.80)))
end

-- Compute clamped normalized floating layer bounds { x, y, w, h } in [0.04, 0.96]
-- anchored near a right-click position in Rail or Main (fallback wrapper).
function M.context_menu_bounds(anchor_side, rel_y_frac, w, h, rel_x_frac)
  local is_rail = (anchor_side == "rail")
  local bw = clamp_num(tonumber(w) or 0.24, 0.11, 0.88)
  local bh = clamp_num(tonumber(h) or (is_rail and 0.32 or 0.36), 0.10, 0.88)
  local ry = clamp_num(tonumber(rel_y_frac) or 0.25, 0.0, 1.0)
  local rx = clamp_num(tonumber(rel_x_frac) or 0.30, 0.0, 1.0)

  local x
  if is_rail then
    x = clamp_num(0.25, 0.01, math.max(0.01, 0.99 - bw))
  else
    x = clamp_num(0.25 + rx * 0.72, 0.01, math.max(0.01, 0.99 - bw))
  end
  local y = clamp_num(ry, 0.02, math.max(0.02, 0.97 - bh))
  return { x = x, y = y, w = bw, h = bh }
end

function M.handle_focus(block, ev)
  if type(ev) == "table" then
    if ev.focused ~= nil then
      block.cache.focused = (ev.focused == true)
    elseif ev.action == "in" then
      block.cache.focused = true
    elseif ev.action == "out" then
      block.cache.focused = false
    end
  end
  block:redraw()
end

function M.hline(frame, y, style)
  local w = frame.width
  if w <= 0 then return end
  frame:print(1, y, (style or M.styles.divider)(string.rep("─", w)))
end

-- Print an ordered list of `{ text = "...", style = st }` segments across a single row,
-- advancing x by display width and clipping safely at max_x (defaults to frame.width).
function M.print_spans(frame, x, y, spans, max_x)
  local limit = max_x or frame.width
  local cx = x
  for _, seg in ipairs(spans or {}) do
    if cx > limit then break end
    local txt = seg.text
    if txt and txt ~= "" then
      local avail = limit - cx + 1
      local w = rex.text.width(txt)
      if w > avail then
        local ok, trunc = pcall(rex.text.truncate, txt, avail)
        if ok and trunc then
          txt = trunc
          w = rex.text.width(txt)
        else
          txt = txt:sub(1, avail)
          w = rex.text.width(txt)
        end
      end
      if txt ~= "" then
        local st = seg.style or M.styles.plain
        frame:print(cx, y, st(txt))
        cx = cx + w
      end
    end
  end
  return cx
end

function M.header(frame, left, right)
  local top, body = frame:cut_top(2)
  local r1 = top:row(1)
  if left then r1:print(2, 1, left) end
  if right then r1:print_right(1, right) end
  M.hline(top:row(2), 1, M.styles.divider)
  return body
end

function M.short_kind(kind)
  if not kind or kind == "" then return "" end
  return (kind:gsub("^pi%.", ""))
end

function M.kind_badge(kind)
  if not kind then return "THING" end
  if kind == "pi.coding.project" then return "PROJ" end
  if kind == "pi.sessions.session" then return "CHAT" end
  if kind == "pi.markdown-documents.document" then return "DOC" end
  if kind == "pi.prompt.instructions" then return "INSTR" end
  if kind:find("^pi%.prompt%.") then return "PROMPT" end
  if kind:find("^pi%.tools%.") or kind:find("%.tools$") then return "TOOLS" end
  if kind:find("^pi%.providers%.") then return "MODEL" end
  if kind:find("^pi%.environments%.") or kind:find("^pi%.ssh%.") or kind:find("^pi%.radius%.") then return "HOST" end
  if kind:find("^pi%.mcp%.") then return "MCP" end
  if kind:find("^pi%.secrets%.") then return "VAULT" end
  if kind == "pi.sessions.defaults" then return "DEFLT" end
  if kind == "pi.sessions.agent" then return "AGENT" end
  if kind == "pi.canvas.board" then return "BOARD" end
  if kind == "pi.html-widgets.widget" then return "HTML" end
  if kind == "pi.backup.backup" then return "BKUP" end
  if kind == "pi.ports.forwards" then return "PORTS" end
  return "THING"
end

-- Category-colored ANSI style for Thing kind badges.
function M.kind_style(kind)
  local badge = M.kind_badge(kind)
  local st = M.styles
  if badge == "DOC" or badge == "DEFLT" or badge == "BOARD" or badge == "HTML" or badge == "CHAT" or badge == "BKUP" then
    return st.cyan
  elseif badge == "TOOLS" or badge == "MCP" or badge == "PORTS" then
    return st.warn
  elseif badge == "PROMPT" or badge == "INSTR" or badge == "AGENT" then
    return st.thing
  elseif badge == "MODEL" then
    return st.ok
  elseif badge == "HOST" or badge == "PROJ" then
    return st.link
  elseif badge == "VAULT" then
    return st.err
  end
  return st.thing
end

function M.is_content_kind(kind)
  return kind == "pi.markdown-documents.document"
    or kind == "pi.canvas.board"
    or kind == "pi.html-widgets.widget"
end

function M.is_web_thing_kind(kind)
  return kind == "pi.html-widgets.widget" or kind == "pi.canvas.board"
end

local LADYBIRD_APP_BIN = "/Applications/Ladybird.app/Contents/MacOS/Ladybird"
local cached_browser_auto = nil

local function file_readable(path)
  if not path or path == "" then return false end
  local f = io.open(path, "r")
  if f then f:close() return true end
  return false
end

local function which_in_path(name)
  local path_env = rex.exec.login_path()
  local r = rex.exec({ "/bin/sh", "-c", 'command -v "$1"', "_", name }, {
    env = { PATH = path_env },
    timeout = 2,
  })
  if r and r.ok and r.stdout then
    local bin = r.stdout:gsub("%s+$", "")
    if bin ~= "" then return bin end
  end
  return nil
end

local function read_browser_config()
  local home = os.getenv("HOME") or ""
  local cfg_root = os.getenv("XDG_CONFIG_HOME") or (home ~= "" and (home .. "/.config") or "")
  if cfg_root == "" then return nil end
  local f = io.open(cfg_root .. "/rex/pi-roam-browser.json", "r")
  if not f then return nil end
  local raw = f:read("*a")
  f:close()
  if not raw or raw == "" then return nil end
  local ok, decoded = pcall(rex.json.decode, raw)
  if ok and type(decoded) == "table" then return decoded end
  return nil
end

local function normalize_browser_engine(val)
  if type(val) ~= "string" then return nil end
  local v = val:lower():match("^%s*(.-)%s*$")
  if v == "ladybird" or v == "terminal-browser" or v == "kb" or v == "external" then
    return v
  end
  return nil
end

local function browser_display_label(engine)
  if engine == "ladybird" then return "Ladybird" end
  if engine == "terminal-browser" then return "terminal-browser" end
  if engine == "kb" then return "kb" end
  return "External"
end

-- Detect configured or installed embedded terminal browser engine.
-- Priority: REX_PI_ROAM_BROWSER env > pi-roam-browser.json > Ladybird > terminal-browser > kb > external.
function M.detect_browser(force)
  if force then cached_browser_auto = nil end

  local cfg = read_browser_config() or {}
  local env_engine = normalize_browser_engine(os.getenv("REX_PI_ROAM_BROWSER"))
  local cfg_engine = normalize_browser_engine(cfg.engine or cfg.browser)
  local env_dpr = tonumber(os.getenv("REX_PI_ROAM_BROWSER_DPR") or "")
  local env_profile = os.getenv("REX_PI_ROAM_BROWSER_PROFILE")
  if env_profile == "" then env_profile = nil end

  local info = {
    profile = env_profile or cfg.profile or "rex",
    dpr = env_dpr or tonumber(cfg.dpr) or 1,
    ratio = tonumber(cfg.ratio) or 0.5,
    bin = cfg.bin,
  }

  local chosen = env_engine or cfg_engine
  if chosen then
    info.engine = chosen
    info.label = browser_display_label(chosen)
    if chosen == "ladybird" and (not info.bin or info.bin == "") then
      info.bin = LADYBIRD_APP_BIN
    elseif (chosen == "terminal-browser" or chosen == "kb") and (not info.bin or info.bin == "") then
      info.bin = which_in_path(chosen) or chosen
    end
    return chosen, info
  end

  if not cached_browser_auto then
    if file_readable(LADYBIRD_APP_BIN) then
      cached_browser_auto = { engine = "ladybird", bin = LADYBIRD_APP_BIN }
    else
      local tb = which_in_path("terminal-browser")
      if tb then
        cached_browser_auto = { engine = "terminal-browser", bin = tb }
      else
        local kb = which_in_path("kb")
        if kb then
          cached_browser_auto = { engine = "kb", bin = kb }
        else
          cached_browser_auto = { engine = "external", bin = nil }
        end
      end
    end
  end

  info.engine = cached_browser_auto.engine
  info.label = browser_display_label(info.engine)
  info.bin = info.bin or cached_browser_auto.bin
  return info.engine, info
end

function M.browser_label()
  local _, info = M.detect_browser()
  return (info and info.label) or "Browser"
end

local function schedule_async(block, fn)
  if type(block) == "table" and type(block.after) == "function" then
    block:after(0, fn)
    return
  end
  local ok, hub = pcall(require, "rex-pi-roam.lib.hub")
  if ok and hub and type(hub.defer_on_workspace) == "function" then
    hub.defer_on_workspace(fn, 0)
    return
  end
  rex.after(0, fn)
end

-- Open a URL in the user's external browser via `rex open`, falling back to macOS `open`.
function M.open_external_url(url, opts)
  if not url or url == "" then return false, "Missing URL" end
  opts = opts or {}
  local target_url = tostring(url)
  local path_env = rex.exec.login_path()
  schedule_async(opts.block, function()
    local h, err = rex.exec.start({ "rex", "open", target_url }, {
      env = { PATH = path_env },
      timeout = 15,
    })
    local ok = false
    if h then
      local res = h:wait()
      ok = (res and res.ok == true) or (res and res.code == 0)
    else
      rex.log("warn", "pi-roam rex open failed to start: " .. tostring(err))
    end
    if not ok then
      local h2 = rex.exec.start({ "/usr/bin/open", target_url }, { timeout = 15 })
      if h2 then h2:wait() end
    end
  end)
  return true
end

-- Open a URL in an embedded terminal browser split (`com.superlogical.terminal.shell`),
-- defaulting to Ladybird (`--headless=terminal --profile rex --device-pixel-ratio 1`),
-- or falling back to `open_external_url` when engine is "external".
function M.open_browser_split(anchor_block_id, url, label, opts)
  if not url or url == "" then return nil, "Missing URL" end
  opts = opts or {}
  local engine, info = M.detect_browser()
  if opts.engine then
    engine = normalize_browser_engine(opts.engine) or engine
  end
  if engine == "external" then
    return M.open_external_url(url)
  end

  local cmd
  local bridge = require("rex-pi-roam.lib.bridge")
  local root = bridge.get_root()
  local node_bin = bridge.get_node_bin()
  local bin
  if engine == "ladybird" then
    bin = opts.bin or info.bin or LADYBIRD_APP_BIN
  elseif engine == "terminal-browser" then
    bin = opts.bin or info.bin or "terminal-browser"
  elseif engine == "kb" then
    bin = opts.bin or info.bin or "kb"
  else
    return M.open_external_url(url)
  end

  if opts.standalone_widget and opts.workspace and opts.thing then
    local profile = tostring(opts.profile or info.profile or "rex")
    local dpr = tostring(opts.dpr or info.dpr or 1)
    cmd = {
      node_bin,
      root .. "/bridge/browser-open.mjs",
      "--engine", engine,
      "--bin", bin,
      "--profile", profile,
      "--dpr", dpr,
      "--widget",
      "--workspace", tostring(opts.workspace),
      "--thing", tostring(opts.thing),
    }
  elseif engine == "ladybird" then
    local profile = tostring(opts.profile or info.profile or "rex")
    local dpr = tostring(opts.dpr or info.dpr or 1)
    cmd = {
      node_bin,
      root .. "/bridge/browser-open.mjs",
      "--engine", "ladybird",
      "--bin", bin,
      "--profile", profile,
      "--dpr", dpr,
      "--url", tostring(url),
    }
  else
    cmd = { bin, tostring(url) }
  end

  local split_label = (label and label ~= "") and label or info.label or "Browser"
  return M.open_split(anchor_block_id, "com.superlogical.terminal.shell", split_label, {
    command = cmd,
  }, {
    direction = opts.direction or "horizontal",
    side = opts.side or "after",
    ratio = opts.ratio or info.ratio or 0.5,
    focus = opts.focus ~= false,
  })
end

-- Resolve a Pi Roam workspace or Thing URL via the bridge and open it in either
-- the embedded browser split or the external browser (`opts.external = true`).
-- HTML Widgets (`pi.html-widgets.widget`) automatically open in chromeless standalone mode
-- (zero Pi Roam sidebar/chrome, live hot-reload on new versions, `pi.send` bridge).
-- Always launches the Rex split on a block coroutine (`block:after(0, ...)`) so yielding
-- `rex.call` never runs inside the bridge RPC `pcall` callback.
function M.open_pi_url_in_browser(anchor_block_id, req_args, opts)
  opts = opts or {}
  local bridge = require("rex-pi-roam.lib.bridge")
  local on_toast = opts.on_toast or function() end
  bridge.request("thing_url", req_args or {}, function(ok, res)
    if not ok or type(res) ~= "table" or not res.url then
      on_toast("Could not resolve Pi Roam URL: " .. tostring(res), true)
      return
    end
    local target_url = res.url
    if opts.external then
      M.open_external_url(target_url, opts)
      on_toast("Opened in external browser", false)
      return
    end
    local launch_opts = {}
    for k, v in pairs(opts) do launch_opts[k] = v end
    if res.standaloneWidget == true and res.workspace and res.thing then
      launch_opts.standalone_widget = true
      launch_opts.workspace = res.workspace
      launch_opts.thing = res.thing
    end
    schedule_async(opts.block, function()
      local sres, serr = M.open_browser_split(anchor_block_id, target_url, launch_opts.label, launch_opts)
      if not sres then
        on_toast("Browser launch failed: " .. tostring(serr), true)
      end
    end)
  end)
end

-- Mint a one-time owner sign-in URL via the bridge and open it in the embedded browser
-- (`Ladybird --profile rex`) so Pi Roam web views authenticate seamlessly.
function M.open_pi_signin_in_browser(anchor_block_id, opts)
  opts = opts or {}
  local bridge = require("rex-pi-roam.lib.bridge")
  local on_toast = opts.on_toast or function() end
  bridge.request("owner_signin_url", {}, function(ok, res)
    if not ok or type(res) ~= "table" or not res.url then
      on_toast("Could not mint owner sign-in link: " .. tostring(res), true)
      return
    end
    local target_url = res.url
    local engine_lbl = M.browser_label()
    schedule_async(opts.block, function()
      local sres, serr = M.open_browser_split(anchor_block_id, target_url, opts.label or "Pi Roam · Sign In", opts)
      if sres then
        on_toast("Opened owner sign-in in " .. engine_lbl, false)
      else
        on_toast("Browser sign-in failed: " .. tostring(serr), true)
      end
    end)
  end)
end

function M.time_ago(epoch_ms)
  if type(epoch_ms) ~= "number" or epoch_ms <= 0 then return "" end
  local now_s = os.time()
  local ts_s = math.floor(epoch_ms / 1000)
  local diff = now_s - ts_s
  if diff < 60 then return "now" end
  if diff < 3600 then return tostring(math.floor(diff / 60)) .. "m" end
  if diff < 86400 then return tostring(math.floor(diff / 3600)) .. "h" end
  if diff < 86400 * 30 then return tostring(math.floor(diff / 86400)) .. "d" end
  return os.date("%d %b", ts_s)
end

function M.format_clock(epoch_ms)
  if type(epoch_ms) ~= "number" or epoch_ms <= 0 then return "" end
  local ts_s = math.floor(epoch_ms / 1000)
  return os.date("%H:%M", ts_s)
end

function M.format_duration(ms)
  ms = tonumber(ms) or 0
  if ms <= 0 then return "" end
  if ms < 1000 then return tostring(math.floor(ms)) .. "ms" end
  local s = ms / 1000
  if s < 60 then return string.format("%.1fs", s) end
  local m = math.floor(s / 60)
  local rem = math.floor(s % 60)
  return string.format("%dm %ds", m, rem)
end

function M.format_elapsed(sec)
  sec = math.max(0, math.floor(tonumber(sec) or 0))
  if sec < 60 then return tostring(sec) .. "s" end
  local m = math.floor(sec / 60)
  local rem = sec % 60
  return string.format("%dm %ds", m, rem)
end

function M.wrap_lines(text, width)
  width = math.max(12, math.floor(width or 72))
  local out = {}
  if not text or text == "" then return out end
  local s = tostring(text):gsub("\r\n", "\n"):gsub("\r", "\n")
  local start = 1
  while true do
    local nl = s:find("\n", start, true)
    local raw = nl and s:sub(start, nl - 1) or s:sub(start)
    if raw == "" then
      out[#out + 1] = ""
    else
      local ok, wrapped = pcall(rex.text.wrap, raw, width)
      if ok and type(wrapped) == "table" and #wrapped > 0 then
        for _, wl in ipairs(wrapped) do
          out[#out + 1] = wl
        end
      else
        out[#out + 1] = raw
      end
    end
    if not nl then break end
    start = nl + 1
  end
  return out
end

function M.format_tokens(n)
  n = tonumber(n) or 0
  if n <= 0 then return "0" end
  if n < 1000 then return tostring(math.floor(n)) end
  if n < 1000000 then
    local k = n / 1000
    if k >= 100 then return string.format("%.0fK", k) end
    return string.format("%.1fK", k)
  end
  return string.format("%.1fM", n / 1000000)
end

function M.format_cost(c)
  c = tonumber(c) or 0
  if c <= 0 then return "$0.00" end
  if c < 0.01 then return "<$0.01" end
  if c < 100 then return string.format("$%.2f", c) end
  return string.format("$%.0f", c)
end

-- Dynamic context meter: green (<60%), yellow (60-85%), red (>=85%).
function M.meter(used, limit, width)
  width = width or 6
  if not limit or limit <= 0 then
    return string.rep("─", width), M.styles.dim
  end
  local u = tonumber(used) or 0
  local pct = math.max(0, math.min(1, u / limit))
  local filled = math.floor(pct * width + 0.5)
  if u > 0 and filled == 0 then filled = 1 end
  local bar = string.rep("━", filled) .. string.rep("─", width - filled)
  if pct >= 0.85 then return bar, M.styles.err end
  if pct >= 0.60 then return bar, M.styles.warn end
  return bar, M.styles.ok
end

function M.short_path(p)
  if not p or p == "" then return "" end
  local home = os.getenv("HOME") or ""
  if home ~= "" and p:sub(1, #home) == home then
    return "~" .. p:sub(#home + 1)
  end
  return p
end

-- Resolve the session holding a block.
function M.resolve_session(anchor_block_id)
  local resolved, rerr = rex.call("target.resolve", {
    kinds = { "session" },
    queries = { anchor_block_id },
  })
  if resolved and type(resolved.results) == "table" then
    local first = resolved.results[1]
    if first and first.target then
      return first.target.session_id or first.target.id
    elseif first and first.session_id then
      return first.session_id
    end
  end
  return nil, rerr
end

-- Resolve full block location ({ session_id, window_id, layer_id, block_id }).
function M.resolve_block(anchor_block_id)
  if not anchor_block_id or anchor_block_id == "" then
    return nil, "Missing block id"
  end
  local resolved, rerr = rex.call("target.resolve", {
    kinds = { "block" },
    queries = { anchor_block_id },
  })
  if resolved and type(resolved.results) == "table" then
    local first = resolved.results[1]
    if first and first.status == "resolved" and first.target then
      return first.target
    end
    if first and first.status == "not_found" then
      return nil, "Block not found"
    end
  end
  local sid, serr = M.resolve_session(anchor_block_id)
  if not sid then
    return nil, rerr or serr or "Could not resolve block"
  end
  local r2 = rex.call("target.resolve", {
    scope = { session = sid },
    kinds = { "block" },
    queries = { anchor_block_id },
  })
  if r2 and type(r2.results) == "table" then
    local f2 = r2.results[1]
    if f2 and f2.status == "resolved" and f2.target then
      return f2.target
    end
    if f2 and f2.status == "not_found" then
      return nil, "Block not found"
    end
  end
  return { session_id = sid, block_id = anchor_block_id }
end

-- Open any Rex block flavor in a split beside/below an anchor block.
function M.open_split(anchor_block_id, flavor, label, options, opts)
  opts = opts or {}
  local session_id, rerr = M.resolve_session(anchor_block_id)
  if not session_id then
    return nil, rerr or "Could not resolve Rex session for block"
  end
  local ratio = opts.ratio or 0.35
  if ratio > 1 then ratio = ratio / 100 end
  local res, err = rex.session.new_split{
    session_id = session_id,
    anchor_id = anchor_block_id,
    direction = opts.direction or "horizontal",
    side = opts.side or "after",
    ratio = ratio,
    focus = opts.focus ~= false,
    layout = rex.layout.block{
      flavor = flavor,
      label = label,
      options = options or {},
    },
  }
  return res, err
end

-- Spawn a REAL native Rex terminal pane (`com.superlogical.terminal.shell`) below the anchor,
-- either attached to a live Pi Roam session terminal PTY (`term-attach.mjs`) or a local shell in `cwd`.
function M.open_pi_terminal(anchor_block_id, opts)
  opts = opts or {}
  local bridge = require("rex-pi-roam.lib.bridge")
  local root = bridge.get_root()
  local node_bin = bridge.get_node_bin()
  local term_opts = {}
  local label = opts.label or "Pi Terminal"

  if opts.local_shell then
    if opts.folder and opts.folder ~= "" then
      term_opts.cwd = opts.folder
    end
    label = opts.label or "Shell"
  else
    local cmd = { node_bin, root .. "/bridge/term-attach.mjs", "--session", tostring(opts.session or "") }
    if opts.terminal and opts.terminal ~= "" then
      cmd[#cmd + 1] = "--terminal"
      cmd[#cmd + 1] = tostring(opts.terminal)
    end
    if opts.machine and opts.machine ~= "" then
      cmd[#cmd + 1] = "--machine"
      cmd[#cmd + 1] = tostring(opts.machine)
    end
    if opts.folder and opts.folder ~= "" then
      cmd[#cmd + 1] = "--folder"
      cmd[#cmd + 1] = tostring(opts.folder)
    end
    term_opts.command = cmd
  end

  return M.open_split(anchor_block_id, "com.superlogical.terminal.shell", label, term_opts, {
    direction = opts.direction or "vertical",
    side = opts.side or "after",
    ratio = opts.ratio or 0.68,
    focus = true,
  })
end

-- Open Rex's built-in native File Browser (`com.superlogical.fs.browser`) beside the anchor.
function M.open_rex_files(anchor_block_id, folder)
  local options = {}
  if folder and folder ~= "" then
    options.path = folder
  end
  return M.open_split(anchor_block_id, "com.superlogical.fs.browser", "Files", options, {
    direction = "horizontal",
    side = "after",
    ratio = 0.65,
    focus = true,
  })
end

local function read_file_mtime(path)
  local r = rex.exec({ "/usr/bin/stat", "-f", "%m", path }, { timeout = 2 })
  if r and r.ok and r.stdout then
    local m = r.stdout:match("(%d+)")
    if m then return m end
  end
  local r2 = rex.exec({ "/bin/sh", "-c", 'stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null', "_", path }, { timeout = 2 })
  if r2 and r2.ok and r2.stdout then
    return r2.stdout:match("(%d+)")
  end
  return nil
end

local function resolve_editor_bin()
  local path_env = rex.exec.login_path()
  local r = rex.exec({ "/bin/sh", "-c", "command -v nvim" }, {
    env = { PATH = path_env },
    timeout = 2,
  })
  if r and r.ok and r.stdout then
    local bin = r.stdout:gsub("%s+$", "")
    if bin ~= "" then return bin end
  end
  local env_ed = os.getenv("EDITOR") or os.getenv("VISUAL") or ""
  if env_ed ~= "" then
    local tok = env_ed:match("^%s*(%S+)")
    if tok and tok ~= "" then
      local r2 = rex.exec({ "/bin/sh", "-c", 'command -v "$1"', "_", tok }, {
        env = { PATH = path_env },
        timeout = 2,
      })
      if r2 and r2.ok and r2.stdout then
        local bin = r2.stdout:gsub("%s+$", "")
        if bin ~= "" then return bin end
      end
      return tok
    end
  end
  return "nvim"
end

function M.stop_nvim_sync(block)
  if block and block.cache and block.cache.nvim_sync_timer then
    pcall(function() block.cache.nvim_sync_timer:stop() end)
    block.cache.nvim_sync_timer = nil
    block.cache.nvim_sync_path = nil
  end
end

function M.stop_nvim_compose(block)
  if block and block.cache and block.cache.compose_nvim_timer then
    pcall(function() block.cache.compose_nvim_timer:stop() end)
    block.cache.compose_nvim_timer = nil
    block.cache.compose_nvim_path = nil
  end
end

-- Open a real native Rex Neovim split for composing a (possibly multi-line) prompt,
-- writing initial text to /tmp/rex-piroam-compose-<block.id>.md and watching every 0.5s for saves.
function M.open_nvim_compose(block, initial_text, on_update, on_toast)
  on_toast = on_toast or function() end
  local safe_id = tostring(block.id or "main"):gsub("[^%w%-_]", "_")
  local tmp_path = "/tmp/rex-piroam-compose-" .. safe_id .. ".md"
  local content = tostring(initial_text or "")

  local f, ferr = io.open(tmp_path, "wb")
  if not f then
    on_toast("Failed to create compose file: " .. tostring(ferr), true)
    return false
  end
  f:write(content)
  f:close()

  local editor_bin = resolve_editor_bin()
  local res, err = M.open_split(block.id, "com.superlogical.terminal.shell", "nvim · Compose", {
    command = { editor_bin, tmp_path },
  }, {
    direction = "horizontal",
    side = "after",
    ratio = 0.50,
    focus = true,
  })
  if not res then
    on_toast("Could not launch Neovim: " .. tostring(err), true)
    return false
  end

  M.stop_nvim_compose(block)
  local last_mtime = read_file_mtime(tmp_path)
  local last_raw = content

  block.cache.compose_nvim_path = tmp_path
  block.cache.compose_nvim_timer = block:every(0.5, function()
    local mtime = read_file_mtime(tmp_path)
    if not mtime or mtime == last_mtime then return end
    last_mtime = mtime

    local rf = io.open(tmp_path, "rb")
    if not rf then return end
    local new_raw = rf:read("*a")
    rf:close()
    if new_raw == nil or new_raw == last_raw then return end
    last_raw = new_raw

    if type(on_update) == "function" then
      on_update(new_raw)
    end
  end)

  on_toast("Composing in Neovim (:w to sync)", false)
  return true
end

-- Write a Markdown document or Instructions Thing to /tmp/rex-piroam-edit-<thing>.md,
-- launch a real native Rex terminal running Neovim beside the pane, and auto-sync saves back to Pi Roam.
function M.open_nvim_editor(block, opts)
  opts = opts or {}
  local bridge = require("rex-pi-roam.lib.bridge")
  local kind = opts.kind or ""
  local thing_id = tostring(opts.thing or "doc")
  local workspace = opts.workspace or ""
  local content = tostring(opts.content or "")
  local on_toast = opts.on_toast or function() end

  local safe_id = thing_id:gsub("[^%w%-_]", "_")
  local ext = (kind == "pi.html-widgets.widget") and ".html" or ".md"
  local tmp_path = "/tmp/rex-piroam-edit-" .. safe_id .. ext

  local f, ferr = io.open(tmp_path, "wb")
  if not f then
    on_toast("Failed to create temp file: " .. tostring(ferr), true)
    return false
  end
  f:write(content)
  f:close()

  local editor_bin = resolve_editor_bin()
  local label = "nvim · " .. tostring(opts.title or "doc")
  local res, err = M.open_split(block.id, "com.superlogical.terminal.shell", label, {
    command = { editor_bin, tmp_path },
  }, {
    direction = "horizontal",
    side = "after",
    ratio = 0.50,
    focus = true,
  })
  if not res then
    on_toast("Could not launch Neovim: " .. tostring(err), true)
    return false
  end

  M.stop_nvim_sync(block)
  local last_mtime = read_file_mtime(tmp_path)
  local last_content = content
  local saving = false

  block.cache.nvim_sync_path = tmp_path
  block.cache.nvim_sync_timer = block:every(0.8, function()
    if saving then return end
    local mtime = read_file_mtime(tmp_path)
    if not mtime or mtime == last_mtime then return end
    last_mtime = mtime

    local rf = io.open(tmp_path, "rb")
    if not rf then return end
    local new_text = rf:read("*a")
    rf:close()
    if new_text == nil or new_text == last_content then return end

    saving = true
    last_content = new_text
    if kind == "pi.markdown-documents.document" then
      bridge.request("doc_write", {
        workspace = workspace,
        thing = thing_id,
        markdown = new_text,
      }, function(ok, werr)
        saving = false
        if ok then
          on_toast("Synced from Neovim", false)
        else
          on_toast("Neovim sync failed: " .. tostring(werr), true)
        end
      end)
    elseif kind == "pi.prompt.instructions" then
      bridge.request("instructions_set", {
        workspace = workspace,
        thing = thing_id,
        text = new_text,
      }, function(ok, werr)
        saving = false
        if ok then
          on_toast("Synced from Neovim", false)
        else
          on_toast("Neovim sync failed: " .. tostring(werr), true)
        end
      end)
    elseif kind == "pi.html-widgets.widget" then
      bridge.request("widget_write", {
        workspace = workspace,
        thing = thing_id,
        html = new_text,
      }, function(ok, werr)
        saving = false
        if ok then
          on_toast("Saved new widget version from Neovim", false)
        else
          on_toast("Widget sync failed: " .. tostring(werr), true)
        end
      end)
    else
      saving = false
    end
  end)

  on_toast("Opened in Neovim (auto-sync on :w)", false)
  return true
end

function M.pretty_json(val, indent)
  indent = indent or 0
  local pad = string.rep("  ", indent)
  local t = type(val)
  if val == nil then return "null" end
  if t == "boolean" or t == "number" then return tostring(val) end
  if t == "string" then return string.format("%q", val) end
  if t ~= "table" then return tostring(val) end

  local count, max_i, is_array = 0, 0, true
  for k in pairs(val) do
    count = count + 1
    if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then
      is_array = false
    elseif k > max_i then
      max_i = k
    end
  end
  if count == 0 then return "{}" end

  local lines = {}
  if is_array and max_i == count then
    lines[#lines + 1] = "["
    for i = 1, count do
      local comma = (i < count) and "," or ""
      lines[#lines + 1] = pad .. "  " .. M.pretty_json(val[i], indent + 1) .. comma
    end
    lines[#lines + 1] = pad .. "]"
  else
    local keys = {}
    for k in pairs(val) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    lines[#lines + 1] = "{"
    for i, k in ipairs(keys) do
      local comma = (i < #keys) and "," or ""
      lines[#lines + 1] = pad .. "  " .. tostring(k) .. ": " .. M.pretty_json(val[k], indent + 1) .. comma
    end
    lines[#lines + 1] = pad .. "}"
  end
  return table.concat(lines, "\n")
end

-- Center a column of max_w inside frame (returns sub-frame of width <= max_w).
function M.center_column(frame, max_w)
  local w = frame.width
  if w <= max_w then return frame end
  local margin = math.floor((w - max_w) / 2)
  local _, right = frame:cut_left(margin)
  local col, _ = right:cut_left(max_w)
  return col
end

return M
