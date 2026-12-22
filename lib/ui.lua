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

function M.hline(frame, y, style)
  local w = frame.width
  if w <= 0 then return end
  frame:print(1, y, (style or M.styles.divider)(string.rep("─", w)))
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

-- Render a rounded chat bubble (right-aligned for reader's own messages, left-aligned for others).
function M.render_bubble(header_text, text, mentions, col_width, right_align)
  local cw = math.max(28, math.floor(col_width or 76))
  local max_box_w = right_align and math.max(28, math.floor(cw * 0.78)) or math.max(28, math.floor(cw * 0.85))
  max_box_w = math.min(max_box_w, cw - 1)
  local inner_max = math.max(16, max_box_w - 4)

  local body_lines = M.wrap_lines(text or "", inner_max)
  if mentions and #mentions > 0 then
    local mline = "@" .. table.concat(mentions, " @")
    for _, wl in ipairs(M.wrap_lines(mline, inner_max)) do
      body_lines[#body_lines + 1] = wl
    end
  end
  if #body_lines == 0 then body_lines[1] = "" end

  local hdr_w = rex.text.width(header_text or "")
  local content_w = hdr_w + 2
  for _, l in ipairs(body_lines) do
    local lw = rex.text.width(l)
    if lw > content_w then content_w = lw end
  end
  local inner_w = math.min(inner_max, math.max(16, content_w))
  local box_w = inner_w + 4
  local pad = right_align and string.rep(" ", math.max(0, cw - box_w)) or ""

  local top_dashes = math.max(1, box_w - 4 - hdr_w - 1)
  local top = pad .. "╭─ " .. (header_text or "") .. " " .. string.rep("─", top_dashes) .. "╮"
  local bot = pad .. "╰" .. string.rep("─", box_w - 2) .. "╯"

  local out = { top }
  for _, l in ipairs(body_lines) do
    local lw = rex.text.width(l)
    local rpad = string.rep(" ", math.max(0, inner_w - lw))
    out[#out + 1] = pad .. "│ " .. l .. rpad .. " │"
  end
  out[#out + 1] = bot
  return out
end

-- Clean inline Markdown cleanup (outside code spans) for crisp plain-text terminal rendering.
local function clean_inline_md(s)
  if not s or s == "" then return "" end
  -- Split by inline `code` spans so we never alter code
  local parts = {}
  local pos = 1
  while pos <= #s do
    local b1 = s:find("`", pos, true)
    if not b1 then
      parts[#parts + 1] = { code = false, text = s:sub(pos) }
      break
    end
    local b2 = s:find("`", b1 + 1, true)
    if not b2 then
      parts[#parts + 1] = { code = false, text = s:sub(pos) }
      break
    end
    if b1 > pos then
      parts[#parts + 1] = { code = false, text = s:sub(pos, b1 - 1) }
    end
    parts[#parts + 1] = { code = true, text = s:sub(b1, b2) }
    pos = b2 + 1
  end
  for i, p in ipairs(parts) do
    if not p.code then
      local t = p.text
      t = t:gsub("%[([^%]]+)%]%(([^%)]+)%)", "%1 (%2)")
      t = t:gsub("%*%*([^%*]+)%*%*", "%1")
      t = t:gsub("__([^_]+)__", "%1")
      parts[i] = t
    else
      parts[i] = p.text
    end
  end
  return table.concat(parts)
end

-- Render Markdown assistant text cleanly wrapped to col_width.
function M.render_markdown(text, col_width)
  local cw = math.max(24, math.floor(col_width or 76))
  local out = {}
  if not text or text == "" then return out end
  local s = tostring(text):gsub("\r\n", "\n"):gsub("\r", "\n")

  local in_code = false
  local code_w = math.max(20, cw - 3)
  local rule_w = math.min(cw - 2, 60)

  local start = 1
  while true do
    local nl = s:find("\n", start, true)
    local line = nl and s:sub(start, nl - 1) or s:sub(start)

    local fence_lang = line:match("^%s*```(.*)$")
    if fence_lang ~= nil then
      if not in_code then
        in_code = true
        local lang = fence_lang:match("^%s*(.-)%s*$")
        local hdr = lang ~= "" and ("┌─ " .. lang .. " ") or "┌─ "
        local dashes = math.max(2, math.min(cw - 2, 64) - rex.text.width(hdr))
        out[#out + 1] = hdr .. string.rep("─", dashes)
      else
        in_code = false
        out[#out + 1] = "└" .. string.rep("─", math.max(4, math.min(cw - 2, 64) - 1))
      end
    elseif in_code then
      if line == "" then
        out[#out + 1] = "│"
      else
        for _, wl in ipairs(M.wrap_lines(line, code_w)) do
          out[#out + 1] = "│ " .. wl
        end
      end
    elseif line:match("^%s*$") then
      out[#out + 1] = ""
    elseif line:match("^%s*[%-%*_=][%-%*_=][%-%*_=]+%s*$") then
      out[#out + 1] = string.rep("─", rule_w)
    else
      local hashes, htext = line:match("^%s*(#+)%s+(.*)$")
      if hashes then
        local lvl = #hashes
        local prefix = (lvl == 1 and "━━ ") or (lvl == 2 and "▸ ") or "▪ "
        local clean = clean_inline_md(htext)
        for idx, wl in ipairs(M.wrap_lines(clean, cw - rex.text.width(prefix))) do
          out[#out + 1] = (idx == 1 and prefix or string.rep(" ", rex.text.width(prefix))) .. wl
        end
      else
        local qtext = line:match("^%s*>%s?(.*)$")
        if qtext then
          local clean = clean_inline_md(qtext)
          for _, wl in ipairs(M.wrap_lines(clean, cw - 3)) do
            out[#out + 1] = "▎ " .. wl
          end
        else
          local bindent, btext = line:match("^(%s*)[%-%*%+]%s+(.*)$")
          if btext then
            local pad = string.rep(" ", math.min(8, #bindent))
            local prefix = pad .. "• "
            local cont = pad .. "  "
            local clean = clean_inline_md(btext)
            for idx, wl in ipairs(M.wrap_lines(clean, cw - #prefix)) do
              out[#out + 1] = (idx == 1 and prefix or cont) .. wl
            end
          else
            local nindent, num, ntext = line:match("^(%s*)(%d+[%.%)])%s+(.*)$")
            if ntext then
              local pad = string.rep(" ", math.min(8, #nindent))
              local prefix = pad .. num .. " "
              local cont = string.rep(" ", #prefix)
              local clean = clean_inline_md(ntext)
              for idx, wl in ipairs(M.wrap_lines(clean, cw - #prefix)) do
                out[#out + 1] = (idx == 1 and prefix or cont) .. wl
              end
            else
              local clean = clean_inline_md(line)
              for _, wl in ipairs(M.wrap_lines(clean, cw)) do
                out[#out + 1] = wl
              end
            end
          end
        end
      end
    end

    if not nl then break end
    start = nl + 1
  end

  if in_code then
    out[#out + 1] = "└" .. string.rep("─", math.max(4, math.min(cw - 2, 64) - 1))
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
