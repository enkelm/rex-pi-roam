-- Shared TUI styling, formatting, and native Rex split helpers for rex-pi-roam.

local M = {}

M.styles = {
  title      = rex.tui.style{ bold = true, fg = "cyan" },
  subtitle   = rex.tui.style{ dim = true },
  divider    = rex.tui.style{ dim = true },
  accent     = rex.tui.style{ bold = true, fg = "bright_cyan" },
  ok         = rex.tui.style{ fg = "green" },
  ok_bold    = rex.tui.style{ bold = true, fg = "green" },
  warn       = rex.tui.style{ fg = "yellow" },
  warn_bold  = rex.tui.style{ bold = true, fg = "yellow" },
  err        = rex.tui.style{ fg = "red" },
  err_bold   = rex.tui.style{ bold = true, fg = "red" },
  thing      = rex.tui.style{ fg = "magenta" },
  project    = rex.tui.style{ bold = true, fg = "blue" },
  session    = rex.tui.style{ fg = "cyan" },
  tab_active = rex.tui.style{ bold = true, reverse = true },
  tab_dim    = rex.tui.style{ dim = true },
  badge_dim  = rex.tui.style{ dim = true },
  bold       = rex.tui.style{ bold = true },
  dim        = rex.tui.style{ dim = true },
  prompt_lbl = rex.tui.style{ bold = true, fg = "green" },
}

function M.hline(frame, y, style)
  local w = frame.width
  if w <= 0 then return end
  local line = string.rep("─", w)
  frame:print(1, y, (style or M.styles.divider)(line))
end

function M.header(frame, left_span, right_span)
  local top, rest = frame:cut_top(2)
  local row1 = top:row(1)
  local row2 = top:row(2)
  if left_span then row1:print(1, 1, left_span) end
  if right_span then row1:print_right(1, right_span) end
  M.hline(row2, 1, M.styles.divider)
  return rest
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

function M.attention_tag(child)
  local p = child and child.presence
  if type(p) ~= "table" or p.kind ~= "present" then return "" end
  local a = p.attention
  if a == "working" then return "● working" end
  if a == "needs-you" then return "▲ needs you" end
  if a == "failed" then return "✕ failed" end
  return ""
end

-- Resolve which session owns a block, then open a new block in a split beside it.
function M.open_split(anchor_block_id, flavor, label, options, before_ratio)
  local resolved, rerr = rex.call("target.resolve", {
    kinds = { "session" },
    queries = { anchor_block_id },
  })
  local session_id = nil
  if resolved and type(resolved.results) == "table" then
    local first = resolved.results[1]
    if first and first.target then
      session_id = first.target.session_id or first.target.id
    elseif first and first.session_id then
      session_id = first.session_id
    end
  end
  if not session_id then
    return nil, rerr or ("Could not resolve session for block: " .. tostring(rex.json.encode(resolved)))
  end

  local ratio = before_ratio or 0.35
  if ratio > 1 then ratio = ratio / 100 end

  local spec = {
    flavor = flavor,
    label = label,
    options = options or {},
  }
  local res, err = rex.session.new_split{
    session_id = session_id,
    anchor_id = anchor_block_id,
    direction = "horizontal",
    side = "after",
    ratio = ratio,
    focus = true,
    layout = rex.layout.block(spec),
  }
  return res, err
end

-- Pretty-print a Lua value (tables/arrays/primitives) as readable indented lines.
function M.pretty_json(val, indent)
  indent = indent or 0
  local pad = string.rep("  ", indent)
  local t = type(val)
  if val == nil then return "null" end
  if t == "boolean" or t == "number" then return tostring(val) end
  if t == "string" then
    return string.format("%q", val)
  end
  if t ~= "table" then return tostring(val) end

  -- Detect array vs object
  local count = 0
  local max_i = 0
  local is_array = true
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

return M
