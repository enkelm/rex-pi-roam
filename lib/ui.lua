-- Terminal-theme-native TUI styling, formatting, and native Rex block launchers.
-- Uses ONLY semantic ANSI styles (no hardcoded RGB colors) so every view automatically
-- inherits the user's active Rex light/dark terminal theme.

local M = {}

M.styles = {
  -- Primary / structural (inherits terminal default fg/bg)
  plain      = rex.tui.style{},
  bold       = rex.tui.style{ bold = true },
  dim        = rex.tui.style{ dim = true },
  italic     = rex.tui.style{ italic = true },
  underline  = rex.tui.style{ underline = true },
  reverse    = rex.tui.style{ reverse = true },
  selected   = rex.tui.style{ bold = true, reverse = true },
  tab_active = rex.tui.style{ bold = true, underline = true },
  tab_dim    = rex.tui.style{ dim = true },
  divider    = rex.tui.style{ dim = true },
  title      = rex.tui.style{ bold = true },

  -- Semantic accents (mapped through terminal theme ANSI palette)
  accent     = rex.tui.style{ bold = true, fg = "cyan" },
  link       = rex.tui.style{ fg = "blue" },
  ok         = rex.tui.style{ fg = "green" },
  ok_bold    = rex.tui.style{ bold = true, fg = "green" },
  warn       = rex.tui.style{ fg = "yellow" },
  warn_bold  = rex.tui.style{ bold = true, fg = "yellow" },
  warn_bar   = rex.tui.style{ fg = "yellow", reverse = true },
  err        = rex.tui.style{ fg = "red" },
  err_bold   = rex.tui.style{ bold = true, fg = "red" },
  thing      = rex.tui.style{ fg = "magenta" },
  project    = rex.tui.style{ bold = true, fg = "blue" },
  session    = rex.tui.style{},
}

function M.hline(frame, y, style)
  local w = frame.width
  if w <= 0 then return end
  frame:print(1, y, (style or M.styles.divider)(string.rep("─", w)))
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

function M.is_content_kind(kind)
  return kind == "pi.markdown-documents.document"
    or kind == "pi.canvas.board"
    or kind == "pi.html-widgets.widget"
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

function M.meter(used, limit, width)
  width = width or 6
  if not limit or limit <= 0 then
    return string.rep("─", width), M.styles.dim
  end
  local pct = math.max(0, math.min(1, (used or 0) / limit))
  local filled = math.floor(pct * width + 0.5)
  local bar = string.rep("━", filled) .. string.rep("─", width - filled)
  if pct >= 0.95 then return bar, M.styles.err end
  if pct >= 0.80 then return bar, M.styles.warn end
  return bar, M.styles.dim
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
