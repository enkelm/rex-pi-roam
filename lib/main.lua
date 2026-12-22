-- 1:1 Pi Roam Main Workspace custom Lua block (com.enkelm.piroam.main)
-- Hosts Chat (Pi Roam-faithful live-streaming transcript, right-aligned user bubbles,
-- optimistic send, auto-scroll, spinner/elapsed timer, slash commands, searchable model picker,
-- figures & subagent modals), Start Screen, Home, Settings, Inbox, Search, and Thing Editor.
-- Integrates natively with Rex Terminals (com.superlogical.terminal.shell) and Rex File Browser (com.superlogical.fs.browser).
-- Strictly preserves 100% native Rex terminal theming (semantic ANSI styles only, zero hardcoded RGB).

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local THINKING_LEVELS = { "off", "minimal", "low", "medium", "high", "xhigh", "max" }
local CODING_TOOLS = { "read", "write", "edit", "bash" }
local DETAIL_NAMES = { "Answers", "Standard", "Thinking", "Every step" }

local SLASH_COMMANDS = {
  { cmd = "/compact",  usage = "/compact [note]", desc = "Compact context" },
  { cmd = "/model",    usage = "/model",          desc = "Choose model" },
  { cmd = "/terminal", usage = "/terminal",       desc = "Pi Roam terminal" },
  { cmd = "/term",     usage = "/term",           desc = "Pi Roam terminal" },
  { cmd = "/shell",    usage = "/shell",          desc = "Local shell" },
  { cmd = "/files",    usage = "/files",          desc = "Rex File Browser" },
  { cmd = "/changes",  usage = "/changes",        desc = "Git changes" },
  { cmd = "/info",     usage = "/info",           desc = "Session info" },
  { cmd = "/new",      usage = "/new",            desc = "New session" },
  { cmd = "/home",     usage = "/home",           desc = "Home" },
  { cmd = "/settings", usage = "/settings",       desc = "Settings" },
  { cmd = "/inbox",    usage = "/inbox",          desc = "Inbox" },
  { cmd = "/search",   usage = "/search",         desc = "Search" },
}

local function set_toast(block, msg, is_err)
  block.cache.toast = msg
  block.cache.toast_err = is_err == true
  block.cache.toast_gen = (block.cache.toast_gen or 0) + 1
  local gen = block.cache.toast_gen
  block:redraw()
  block:after(4, function()
    if block.cache.toast_gen == gen then
      block.cache.toast = nil
      block:redraw()
    end
  end)
end

local function is_switch_kind(kind)
  return kind == "pi.prompt.agents-files"
    or kind == "pi.prompt.skills"
    or kind == "pi.prompt.templates"
    or kind == "pi.tools.coding"
end

local function flatten_models(provider_models)
  local list = {}
  for _, p in ipairs(provider_models or {}) do
    for _, m in ipairs(p.models or {}) do
      list[#list + 1] = {
        provider = p.provider,
        provider_name = p.name or p.providerName or p.provider,
        model = m.model,
        name = m.name or m.model,
        reasoning = m.reasoning == true,
        contextWindow = m.contextWindow or 0,
      }
    end
  end
  return list
end

local function filter_models(all_models, query)
  local q = (query or ""):lower():match("^%s*(.-)%s*$")
  if q == "" then return all_models or {} end
  local tokens = {}
  for tok in q:gmatch("%S+") do tokens[#tokens + 1] = tok end
  local out = {}
  for _, m in ipairs(all_models or {}) do
    local hay = (tostring(m.name or "") .. " " .. tostring(m.model or "") .. " " .. tostring(m.provider_name or "") .. " " .. tostring(m.provider or "")):lower()
    local ok = true
    for _, tok in ipairs(tokens) do
      if not hay:find(tok, 1, true) then
        ok = false
        break
      end
    end
    if ok then out[#out + 1] = m end
  end
  return out
end

local function match_slash_commands(text)
  if type(text) ~= "string" or text:sub(1, 1) ~= "/" or text:find("\n", 1, true) then
    return nil
  end
  local prefix = (text:match("^(/%S*)") or "/"):lower()
  local matches = {}
  for _, c in ipairs(SLASH_COMMANDS) do
    if c.cmd:sub(1, #prefix) == prefix then
      matches[#matches + 1] = c
    end
  end
  return matches
end

local function stop_spinner_timer(block)
  if block.cache.spinner_timer then
    pcall(function() block.cache.spinner_timer:stop() end)
    block.cache.spinner_timer = nil
  end
end

local function combined_entries(block, data)
  local out = {}
  local seen = {}
  for _, e in ipairs(block.cache.earlier_entries or {}) do
    if e and (e.id == nil or not seen[e.id]) then
      if e.id ~= nil then seen[e.id] = true end
      out[#out + 1] = e
    end
  end
  for _, e in ipairs((data and data.entries) or {}) do
    if e and (e.id == nil or not seen[e.id]) then
      if e.id ~= nil then seen[e.id] = true end
      out[#out + 1] = e
    end
  end
  return out
end

local function has_earlier_entries(block, data)
  if block.cache.earlier_more ~= nil then
    return block.cache.earlier_more == true
  end
  return data ~= nil and data.hasEarlier == true
end

local function reconcile_optimistic(block, data)
  local opt = block.cache.optimistic
  if not opt then return end
  local now_ms = os.time() * 1000
  if (now_ms - (opt.sent_at or now_ms)) > 20000 then
    block.cache.optimistic = nil
    return
  end
  if not data then return end
  local entries = data.entries or {}
  for i = #entries, math.max(1, #entries - 6), -1 do
    local e = entries[i]
    if e and e.role == "user" then
      if (opt.baseline_id and e.id and e.id > opt.baseline_id) or (e.text == opt.text) then
        block.cache.optimistic = nil
        return
      end
    end
  end
  local queued = (data.live and data.live.queued) or {}
  for _, q in ipairs(queued) do
    if q and q.text == opt.text then
      block.cache.optimistic = nil
      return
    end
  end
end

local function push_lines(dst, src)
  for _, l in ipairs(src) do dst[#dst + 1] = l end
end

local function format_tool_summary(tool_names, total_ms)
  local count = #tool_names
  if count == 0 then return nil end
  local shown = {}
  local seen = {}
  local unique_count = 0
  for _, n in ipairs(tool_names) do
    if not seen[n] then
      seen[n] = true
      unique_count = unique_count + 1
      if #shown < 4 then shown[#shown + 1] = n end
    end
  end
  local suffix = (unique_count > 4) and ", …" or ""
  local names_str = table.concat(shown, ", ") .. suffix
  local dur = ui.format_duration(total_ms)
  local base = string.format("▸ Ran %d tool%s (%s)", count, count == 1 and "" or "s", names_str)
  if dur ~= "" then base = base .. " · " .. dur end
  return base
end

local function format_chat_transcript(block, data, detail_level, col_width)
  if not data and not block.cache.optimistic then return "" end
  data = data or {}
  local entries = combined_entries(block, data)
  local live = data.live or {}
  local lines = {}
  local w = math.max(36, math.min(90, (col_width or 76) - 1))
  detail_level = detail_level or 2

  -- Top edge row
  local edge
  if block.cache.loading_earlier then
    edge = "Loading earlier messages…"
  elseif has_earlier_entries(block, data) then
    edge = "↑ Earlier messages (press E to load)"
  else
    edge = "Start of conversation"
  end
  local epad = math.max(0, math.floor((w - rex.text.width(edge)) / 2))
  lines[#lines + 1] = string.rep(" ", epad) .. edge
  lines[#lines + 1] = ""

  local i = 1
  while i <= #entries do
    local e = entries[i]
    if e.role == "user" then
      local ts = ui.format_clock(e.timestamp)
      local hdr = ts ~= "" and ("You · " .. ts) or "You"
      push_lines(lines, ui.render_bubble(hdr, e.text or "", e.mentions, w, true))
      lines[#lines + 1] = ""
      i = i + 1
    elseif e.role == "chat" or e.role == "subagent" then
      local tag = (e.role == "chat")
        and ("Chat · " .. (e.authorName or ""))
        or ("Subagent · " .. (e.authorName or ""))
      local ts = ui.format_clock(e.timestamp)
      local hdr = ts ~= "" and (tag .. " · " .. ts) or tag
      push_lines(lines, ui.render_bubble(hdr, e.text or "", e.mentions, w, false))
      lines[#lines + 1] = ""
      i = i + 1
    elseif e.role == "marker" then
      local lbl = "── " .. (e.label or "Marker") .. " ──"
      local mpad = math.max(0, math.floor((w - rex.text.width(lbl)) / 2))
      lines[#lines + 1] = string.rep(" ", mpad) .. lbl
      lines[#lines + 1] = ""
      i = i + 1
    elseif (detail_level == 2 or detail_level == 3)
      and ((e.role == "assistant" and e.toolCalls and #e.toolCalls > 0 and (not e.text or e.text == "") and (not e.errorMessage or e.errorMessage == "") and (detail_level < 3 or not e.thinking or e.thinking == ""))
        or e.role == "tool")
    then
      -- Group consecutive tool-call assistant steps and tool results into one compact ticker
      local tool_names = {}
      local total_ms = 0
      local tool_errors = {}
      while i <= #entries do
        local cur = entries[i]
        if cur.role == "assistant"
          and cur.toolCalls and #cur.toolCalls > 0
          and (not cur.text or cur.text == "")
          and (not cur.errorMessage or cur.errorMessage == "")
          and (detail_level < 3 or not cur.thinking or cur.thinking == "")
        then
          for _, tc in ipairs(cur.toolCalls) do
            tool_names[#tool_names + 1] = tc.name or "tool"
          end
          i = i + 1
        elseif cur.role == "tool" then
          if #tool_names == 0 then
            tool_names[#tool_names + 1] = cur.toolName or "tool"
          end
          total_ms = total_ms + (tonumber(cur.durationMs) or 0)
          if cur.isError then
            local msg = (cur.text or ""):gsub("%s+", " "):sub(1, math.max(20, w - 16))
            tool_errors[#tool_errors + 1] = "  ✕ " .. (cur.toolName or "tool") .. ": " .. msg
          end
          i = i + 1
        else
          break
        end
      end
      local ticker = format_tool_summary(tool_names, total_ms)
      if ticker then
        for _, wl in ipairs(ui.wrap_lines(ticker, w - 2)) do
          lines[#lines + 1] = "  " .. wl
        end
      end
      for _, err_l in ipairs(tool_errors) do
        lines[#lines + 1] = err_l
      end
      lines[#lines + 1] = ""
    elseif e.role == "assistant" then
      if detail_level >= 3 and e.thinking and e.thinking ~= "" then
        lines[#lines + 1] = "  ┄ Thought ┄"
        for _, wl in ipairs(ui.wrap_lines(e.thinking, w - 4)) do
          lines[#lines + 1] = "  " .. wl
        end
        lines[#lines + 1] = ""
      end
      if e.toolCalls and #e.toolCalls > 0 and detail_level >= 2 then
        if detail_level >= 4 then
          for _, tc in ipairs(e.toolCalls) do
            lines[#lines + 1] = "  ▸ " .. tostring(tc.name or "tool")
            if tc.arguments then
              local encoded = tostring(rex.json.encode(tc.arguments) or "")
              for _, wl in ipairs(ui.wrap_lines(encoded:sub(1, 400), w - 6)) do
                lines[#lines + 1] = "    " .. wl
              end
            end
          end
          lines[#lines + 1] = ""
        else
          -- Collect any immediately following tool results into the ticker
          local tool_names = {}
          local total_ms = 0
          local tool_errors = {}
          for _, tc in ipairs(e.toolCalls) do
            tool_names[#tool_names + 1] = tc.name or "tool"
          end
          local j = i + 1
          while j <= #entries and entries[j].role == "tool" do
            local tr = entries[j]
            total_ms = total_ms + (tonumber(tr.durationMs) or 0)
            if tr.isError then
              local msg = (tr.text or ""):gsub("%s+", " "):sub(1, math.max(20, w - 16))
              tool_errors[#tool_errors + 1] = "  ✕ " .. (tr.toolName or "tool") .. ": " .. msg
            end
            j = j + 1
          end
          local ticker = format_tool_summary(tool_names, total_ms)
          if ticker then
            for _, wl in ipairs(ui.wrap_lines(ticker, w - 2)) do
              lines[#lines + 1] = "  " .. wl
            end
          end
          for _, err_l in ipairs(tool_errors) do
            lines[#lines + 1] = err_l
          end
          if e.text and e.text ~= "" then
            lines[#lines + 1] = ""
          end
          if not (e.text and e.text ~= "") and not (e.errorMessage and e.errorMessage ~= "") then
            lines[#lines + 1] = ""
          else
            if e.text and e.text ~= "" then
              push_lines(lines, ui.render_markdown(e.text, w))
              local ts = ui.format_clock(e.timestamp)
              local foot_parts = {}
              if ts ~= "" then foot_parts[#foot_parts + 1] = ts end
              if detail_level >= 3 and e.durationMs and e.durationMs > 0 then
                foot_parts[#foot_parts + 1] = ui.format_duration(e.durationMs)
              end
              if #foot_parts > 0 then
                lines[#lines + 1] = "  " .. table.concat(foot_parts, " · ")
              end
              lines[#lines + 1] = ""
            end
            if e.errorMessage and e.errorMessage ~= "" then
              for _, wl in ipairs(ui.wrap_lines("⚠ Error: " .. e.errorMessage, w)) do
                lines[#lines + 1] = wl
              end
              lines[#lines + 1] = ""
            end
          end
          i = j
          local consumed = true
          if consumed then
            -- Handled above; do not fall through
          end
        end
      end

      if not (e.toolCalls and #e.toolCalls > 0 and detail_level >= 2 and detail_level < 4) then
        if e.text and e.text ~= "" then
          push_lines(lines, ui.render_markdown(e.text, w))
          local ts = ui.format_clock(e.timestamp)
          local foot_parts = {}
          if ts ~= "" then foot_parts[#foot_parts + 1] = ts end
          if detail_level >= 3 and e.durationMs and e.durationMs > 0 then
            foot_parts[#foot_parts + 1] = ui.format_duration(e.durationMs)
          end
          if detail_level >= 4 and e.model and e.model ~= "" then
            foot_parts[#foot_parts + 1] = e.model
          end
          if #foot_parts > 0 then
            lines[#lines + 1] = "  " .. table.concat(foot_parts, " · ")
          end
          lines[#lines + 1] = ""
        end
        if e.errorMessage and e.errorMessage ~= "" then
          for _, wl in ipairs(ui.wrap_lines("⚠ Error: " .. e.errorMessage, w)) do
            lines[#lines + 1] = wl
          end
          lines[#lines + 1] = ""
        end
        i = i + 1
      end
    elseif e.role == "tool" then
      if detail_level >= 4 then
        local icon = e.isError and "✕" or "✓"
        local dur = ui.format_duration(e.durationMs)
        lines[#lines + 1] = "  " .. icon .. " " .. (e.toolName or "tool") .. (dur ~= "" and (" (" .. dur .. ")") or "")
        if e.text and e.text ~= "" then
          local wrapped = ui.wrap_lines(e.text, w - 6)
          local cap = math.min(#wrapped, 12)
          for k = 1, cap do
            lines[#lines + 1] = "    " .. wrapped[k]
          end
          if #wrapped > cap then
            lines[#lines + 1] = "    … (" .. tostring(#wrapped - cap) .. " more lines)"
          end
        end
        lines[#lines + 1] = ""
      elseif detail_level >= 2 and e.isError then
        local msg = (e.text or ""):gsub("%s+", " "):sub(1, math.max(20, w - 16))
        lines[#lines + 1] = "  ✕ " .. (e.toolName or "tool") .. " failed: " .. msg
        lines[#lines + 1] = ""
      end
      i = i + 1
    else
      i = i + 1
    end
  end

  -- Optimistic just-sent user message (instant feedback before Chord roundtrip)
  if block.cache.optimistic then
    push_lines(lines, ui.render_bubble("You · Sending…", block.cache.optimistic.text or "", nil, w, true))
    lines[#lines + 1] = ""
  end

  -- Live streaming state with Braille spinner + elapsed timer
  local is_busy = live.busy == true
  local has_activity = is_busy or live.compacting == true or block.cache.optimistic ~= nil
  if has_activity then
    local frames = ui.SPINNER_FRAMES
    local spin = frames[((block.cache.spinner_idx or 1) - 1) % #frames + 1]
    local start_sec = block.cache.busy_started_at or os.time()
    if live.startedAt and type(live.startedAt) == "number" and live.startedAt > 0 then
      start_sec = math.floor(live.startedAt / 1000)
    end
    local elapsed = math.max(0, os.time() - start_sec)
    local elapsed_str = elapsed > 0 and (" " .. ui.format_elapsed(elapsed)) or ""

    local status_label
    if live.compacting then
      status_label = "Compacting context…"
    elseif live.activeTools and #live.activeTools > 0 then
      local tnames = {}
      for _, t in ipairs(live.activeTools) do
        tnames[#tnames + 1] = t.name or "tool"
      end
      status_label = "Running " .. table.concat(tnames, ", ") .. "…"
    elseif live.work and live.work.step then
      local sk = live.work.step.kind
      if sk == "tools" and live.work.step.names and #live.work.step.names > 0 then
        status_label = "Running " .. table.concat(live.work.step.names, ", ") .. "…"
      elseif sk == "thinking" then
        status_label = "Thinking…"
      elseif sk == "compacting" then
        status_label = "Compacting context…"
      else
        status_label = "Working…"
      end
    elseif live.streamingThinking and live.streamingThinking ~= "" and (not live.streamingText or live.streamingText == "") then
      status_label = "Thinking…"
    elseif not is_busy and block.cache.optimistic then
      status_label = "Sending…"
    else
      status_label = "Working…"
    end

    if live.streamingThinking and live.streamingThinking ~= "" and detail_level >= 2 then
      local tlines = ui.wrap_lines(live.streamingThinking, w - 4)
      local start_i = detail_level >= 3 and 1 or math.max(1, #tlines - 4)
      lines[#lines + 1] = "  ┄ Thinking ┄"
      for j = start_i, #tlines do
        lines[#lines + 1] = "  " .. tlines[j]
      end
      lines[#lines + 1] = ""
    end

    if live.streamingText and live.streamingText ~= "" then
      push_lines(lines, ui.render_markdown(live.streamingText, w))
      lines[#lines + 1] = ""
    end

    lines[#lines + 1] = spin .. " " .. status_label .. elapsed_str
    lines[#lines + 1] = ""
  end

  if live.runFailure then
    local fmsg = "⚠ Run ended: " .. tostring(live.runFailure.reason or "failed")
      .. (live.runFailure.detail and (" — " .. tostring(live.runFailure.detail)) or "")
    push_lines(lines, ui.wrap_lines(fmsg, w))
    lines[#lines + 1] = ""
  end

  if live.queued and #live.queued > 0 then
    for idx, q in ipairs(live.queued) do
      local qhdr = "Queued (" .. tostring(q.mode) .. ")"
      if idx == #live.queued then qhdr = qhdr .. " · W to withdraw" end
      push_lines(lines, ui.render_bubble(qhdr, tostring(q.text or ""), nil, w, true))
      lines[#lines + 1] = ""
    end
  end

  return table.concat(lines, "\n")
end

local function refresh_transcript(block, force_bottom)
  if block.state.mode ~= "chat" then return end
  block.cache.tv.text = format_chat_transcript(
    block,
    block.cache.session_data,
    block.state.detail_level or 2,
    block.cache.last_width
  )
  if force_bottom or block.cache.follow_tail ~= false then
    block.cache.need_scroll_bottom = true
    pcall(function() block.cache.tv:scroll(999999) end)
  end
end

local function sync_spinner_timer(block)
  local data = block.cache.session_data
  local active = (block.state.mode == "chat")
    and (((data and data.live and (data.live.busy == true or data.live.compacting == true)) == true)
      or block.cache.optimistic ~= nil)

  if active then
    if not block.cache.busy_started_at then
      local live_start = data and data.live and data.live.startedAt
      block.cache.busy_started_at = (type(live_start) == "number" and live_start > 0)
        and math.floor(live_start / 1000)
        or os.time()
    end
    if not block.cache.spinner_timer then
      block.cache.spinner_idx = block.cache.spinner_idx or 1
      block.cache.spinner_timer = block:every(0.15, function()
        block.cache.spinner_idx = ((block.cache.spinner_idx or 1) % #ui.SPINNER_FRAMES) + 1
        refresh_transcript(block, false)
        block:redraw()
      end)
    end
  else
    stop_spinner_timer(block)
    block.cache.busy_started_at = nil
  end
end

local function build_thing_switches(data)
  local kind = data and data.kind or ""
  local state = data and data.content and data.content.state or {}
  local rows = {}
  if kind == "pi.tools.coding" then
    local dis = {}
    for _, t in ipairs(state.disabled or {}) do dis[t] = true end
    for _, tool in ipairs(CODING_TOOLS) do
      rows[#rows + 1] = { key = tool, mode = "coding_tool", enabled = not dis[tool], label = tool, desc = (not dis[tool]) and "enabled" or "disabled" }
    end
    rows[#rows + 1] = { key = "maxLines", mode = "readonly", label = "maxLines", desc = tostring(state.maxLines or "") }
    rows[#rows + 1] = { key = "maxBytes", mode = "readonly", label = "maxBytes", desc = tostring(state.maxBytes or "") }
    return rows
  end
  local keys = {}
  for k, v in pairs(state) do
    if type(v) == "boolean" then keys[#keys + 1] = k end
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    rows[#rows + 1] = { key = k, mode = "bool_switch", enabled = state[k] == true, label = k, desc = state[k] and "on" or "off" }
  end
  return rows
end

local function format_thing_body(data)
  if not data then return "Loading Thing…" end
  local kind = data.kind or ""
  local content = data.content or {}
  local row = data.row or {}
  if kind == "pi.markdown-documents.document" then
    if content.error then return "Error: " .. tostring(content.error) end
    local md = content.markdown or ""
    return md ~= "" and md or "(empty document — press a to append or e to edit)"
  end
  if kind == "pi.prompt.instructions" then
    local txt = content.state and content.state.text or ""
    return txt ~= "" and txt or "(empty instructions — press a to append or e to edit)"
  end
  local lines = {
    "Name:       " .. tostring(row.name or ""),
    "Kind:       " .. tostring(kind),
    "Thing ID:   " .. tostring(data.thing or ""),
    "Workspace:  " .. tostring(row.from or data.workspace or "Root"),
  }
  if row.ticks and #row.ticks > 0 then
    lines[#lines + 1] = "Ticks:      " .. table.concat(row.ticks, ", ")
  end
  if content.type == "state" and content.state then
    lines[#lines + 1] = ""
    lines[#lines + 1] = ui.pretty_json(content.state)
  elseif content.type == "error" then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Error: " .. tostring(content.error)
  end
  return table.concat(lines, "\n")
end

local function clear_active_sub(block)
  stop_spinner_timer(block)
  if block.cache.active_sub then
    bridge.unsubscribe(block.cache.active_sub)
    block.cache.active_sub = nil
  end
end

local function navigate_to(block, target)
  target = target or { mode = "start" }
  clear_active_sub(block)
  block.state.mode = target.mode or "start"
  block.state.session = target.session or ""
  block.state.conversation = target.conversation or "1"
  block.state.workspace = target.workspace or ""
  block.state.thing = target.thing or ""
  block.state.kind = target.kind or ""
  block.state.request = target.request or ""
  block.state.title = target.title or ""

  block.cache.modal = nil
  block.cache.modal_sel = 1
  block.cache.modal_list = nil
  block.cache.main_list = nil
  block.cache.list_sel = 1
  block.cache.session_data = nil
  block.cache.thing_data = nil
  block.cache.request_data = nil
  block.cache.search_hits = {}
  block.cache.switch_rows = {}
  block.cache.optimistic = nil
  block.cache.earlier_entries = {}
  block.cache.earliest_id = nil
  block.cache.earlier_more = nil
  block.cache.loading_earlier = false
  block.cache.busy_started_at = nil
  block.cache.follow_tail = true
  block.cache.need_scroll_bottom = true

  if block.state.mode == "chat" and block.state.session ~= "" then
    block.cache.composing = true
    block:set_title("Chat · " .. (block.state.title ~= "" and block.state.title or "Pi Roam"))
    local sub_id = "main-sess:" .. block.id
    block.cache.active_sub = sub_id
    bridge.subscribe(sub_id, "session", {
      session = block.state.session,
      conversation = tostring(block.state.conversation or "1"),
    }, function(_, data)
      block.cache.session_data = data
      reconcile_optimistic(block, data)
      local nm = (data and data.info and data.info.name) or block.state.title or "Chat"
      block:set_title("Chat · " .. nm)
      sync_spinner_timer(block)
      refresh_transcript(block, false)
      block:redraw()
    end)
  elseif block.state.mode == "start" then
    block.cache.composing = true
    block.cache.start_project = nil
    block.cache.start_folder = nil
    block:set_title("Pi Roam · New")
  elseif block.state.mode == "home" then
    block.cache.composing = false
    block:set_title("Pi Roam · Home")
  elseif block.state.mode == "settings" then
    block.cache.composing = false
    block:set_title("Pi Roam · " .. (block.state.title ~= "" and block.state.title or "Settings"))
  elseif block.state.mode == "inbox" then
    block.cache.composing = false
    block:set_title("Pi Roam · Inbox")
  elseif block.state.mode == "search" then
    block.cache.composing = true
    block.cache.search_field.text = ""
    block:set_title("Pi Roam · Search")
  elseif block.state.mode == "thing" and block.state.thing ~= "" then
    block.cache.composing = false
    block:set_title("π " .. (block.state.title ~= "" and block.state.title or "Thing"))
    local sub_id = "main-thing:" .. block.id
    block.cache.active_sub = sub_id
    bridge.subscribe(sub_id, "thing", {
      workspace = block.state.workspace or "",
      thing = block.state.thing,
      kind = block.state.kind,
    }, function(_, data)
      block.cache.thing_data = data
      if data and data.kind then block.state.kind = data.kind end
      if data and data.row and data.row.name then
        block.state.title = data.row.name
        block:set_title("π " .. data.row.name)
      end
      block.cache.switch_rows = build_thing_switches(data)
      block.cache.tv.text = format_thing_body(data)
      block:redraw()
    end)
  end

  block:redraw()
end

local function build_add_pane_items(block)
  local data = block.cache.session_data or {}
  local items = {
    { id = "files", label = "1  Files", desc = "Native Rex File Browser at session folder" },
    { id = "pi_term", label = "2  Terminal (Pi Roam PTY)", desc = "Real Rex terminal attached to Pi Roam session" },
    { id = "local_shell", label = "3  Local Shell", desc = "Real Rex shell in session working folder" },
    { id = "changes", label = "4  Changes (Git)", desc = "VCS diffs & review comments" },
    { id = "info", label = "5  Session Info", desc = "Overview, trace, usage & Durable docs" },
    { id = "new_doc", label = "6  New Markdown Document", desc = "Create a document Thing in this session" },
  }
  for _, t in ipairs(data.terminals or {}) do
    items[#items + 1] = {
      id = "attach_term",
      terminal = t.terminal,
      label = "   Attach Terminal #" .. tostring(t.number or "?") .. (t.name ~= "" and (" · " .. t.name) or ""),
      desc = t.location and ui.short_path(t.location.folder) or "",
    }
  end
  for _, th in ipairs(data.things or {}) do
    if ui.is_content_kind(th.kind) and not th.hidden then
      items[#items + 1] = {
        id = "open_thing",
        thing = th,
        label = "   Thing: " .. (th.name or "(doc)"),
        desc = ui.short_kind(th.kind),
      }
    end
  end
  return items
end

local function execute_add_pane(block, item)
  if not item then return end
  local data = block.cache.session_data or {}
  local loc = data.location or {}
  local folder = loc.folder or os.getenv("HOME") or "/"
  block.cache.modal = nil

  if item.id == "files" then
    local _, err = ui.open_rex_files(block.id, folder)
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "pi_term" then
    local _, err = ui.open_pi_terminal(block.id, {
      session = block.state.session,
      machine = loc.machine,
      folder = loc.folder,
      label = "Pi Terminal",
    })
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "attach_term" then
    local _, err = ui.open_pi_terminal(block.id, {
      session = block.state.session,
      terminal = item.terminal,
      label = "Pi Term",
    })
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "local_shell" then
    local _, err = ui.open_pi_terminal(block.id, {
      local_shell = true,
      folder = folder,
      label = "Shell",
    })
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "changes" then
    local _, err = ui.open_split(block.id, "com.enkelm.piroam.changes", "Changes", {
      session = block.state.session,
      machine = loc.machine or "",
      folder = loc.folder or "",
    }, { direction = "horizontal", side = "after", ratio = 0.55 })
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "info" then
    local _, err = ui.open_split(block.id, "com.enkelm.piroam.info", "Session Info", {
      session = block.state.session,
      conversation = tostring(block.state.conversation or "1"),
    }, { direction = "horizontal", side = "after", ratio = 0.55 })
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "new_doc" then
    local name = block:input{ title = "New Markdown Document name" }
    if not name or name == "" then return end
    bridge.request("make_thing", {
      workspace = block.state.session,
      kind = "pi.markdown-documents.document",
      name = name,
      input = { markdown = "# " .. name .. "\n\n" },
    }, function(ok, res)
      if not ok then set_toast(block, tostring(res), true)
      elseif type(res) == "table" and res.thing then
        block:after(0, function()
          ui.open_split(block.id, "com.enkelm.piroam.main", name, {
            mode = "thing",
            workspace = block.state.session,
            thing = res.thing,
            kind = "pi.markdown-documents.document",
            title = name,
          }, { direction = "horizontal", side = "after", ratio = 0.55 })
        end)
      end
    end)
  elseif item.id == "open_thing" and item.thing then
    ui.open_split(block.id, "com.enkelm.piroam.main", item.thing.name or "Thing", {
      mode = "thing",
      workspace = block.state.session,
      thing = item.thing.thing,
      kind = item.thing.kind,
      title = item.thing.name,
    }, { direction = "horizontal", side = "after", ratio = 0.55 })
  end
  block:redraw()
end

local function build_subagent_items(block)
  local data = block.cache.session_data or {}
  local items = {}
  local seen = {}
  local function add_conv(c, is_sub)
    local key = tostring(c.conversation or c.key or "")
    if key == "" or seen[key] then return end
    seen[key] = true
    local rk = (type(c.run) == "table" and c.run.kind) or c.status or "idle"
    local status_str = (rk == "busy" or rk == "running") and "running"
      or (rk == "failed" and "failed")
      or ((rk == "idle" or rk == "stopped") and (is_sub and "done" or "idle"))
      or tostring(rk)
    local model_str = (type(c.model) == "table" and c.model.model) or ""
    items[#items + 1] = {
      conversation = key,
      name = c.name or (key == "1" and "Main" or ("Subagent #" .. key)),
      status = status_str,
      model = model_str,
      current = tostring(block.state.conversation or "1") == key,
      is_sub = is_sub,
    }
  end
  for _, c in ipairs(data.conversations or {}) do
    add_conv(c, tostring(c.conversation or "1") ~= "1")
  end
  for _, s in ipairs(data.subagents or {}) do
    add_conv(s, true)
  end
  return items
end

local function open_model_picker(block)
  local provider_models = (block.cache.session_data and block.cache.session_data.models)
    or (hub.rail_data and hub.rail_data.models)
    or {}
  local flat = flatten_models(provider_models)
  block.cache.model_search_field.text = ""
  if #flat == 0 then
    set_toast(block, "Loading models…")
    local ws = block.state.session ~= "" and block.state.session
      or (hub.rail_data and hub.rail_data.workspaces and hub.rail_data.workspaces[""] and hub.rail_data.workspaces[""].info and hub.rail_data.workspaces[""].info.workspace)
      or ""
    bridge.request("list_models", { workspace = ws, agents = block.state.session ~= "" and "own" or "new" }, function(ok, res)
      if ok and res and res.models then
        block.cache.modal_models = flatten_models(res.models)
        block.cache.modal = "model"
        block.cache.modal_sel = 1
        block.cache.modal_thinking = (block.cache.session_data and block.cache.session_data.model and block.cache.session_data.model.thinking) or "medium"
        block:redraw()
      else
        set_toast(block, "No models available — add a model provider in Settings", true)
      end
    end)
    return
  end
  block.cache.modal_models = flat
  block.cache.modal = "model"
  block.cache.modal_sel = 1
  local cur_m = block.cache.session_data and block.cache.session_data.model
  block.cache.modal_thinking = (cur_m and cur_m.thinking) or block.cache.start_thinking or "medium"
  if cur_m then
    for i, m in ipairs(flat) do
      if m.provider == cur_m.provider and m.model == cur_m.model then
        block.cache.modal_sel = i
        break
      end
    end
  end
  block:redraw()
end

local function apply_model_choice(block, m)
  if not m then return end
  local choice = {
    provider = m.provider,
    model = m.model,
    thinking = m.reasoning and (block.cache.modal_thinking or "medium") or "off",
  }
  block.cache.modal = nil
  if block.state.mode == "start" then
    block.cache.start_model = choice
    block.cache.start_thinking = choice.thinking
    set_toast(block, "Model: " .. m.name)
  elseif block.state.mode == "chat" and block.state.session ~= "" then
    bridge.request("set_model", {
      session = block.state.session,
      conversation = tostring(block.state.conversation or "1"),
      model = choice,
    }, function(ok, err)
      set_toast(block, ok and ("Model → " .. m.name .. " · " .. choice.thinking) or ("Model switch failed: " .. tostring(err)), not ok)
    end)
  end
  block:redraw()
end

local function load_earlier_messages(block)
  if block.cache.loading_earlier then return end
  local data = block.cache.session_data
  if not data or not has_earlier_entries(block, data) then
    set_toast(block, "Already at start of conversation")
    return
  end
  local first_id = block.cache.earliest_id or data.firstRawEntryId
  if not first_id then
    local entries = combined_entries(block, data)
    if entries[1] and entries[1].id then first_id = entries[1].id end
  end
  if not first_id or first_id <= 1 then
    block.cache.earlier_more = false
    refresh_transcript(block, false)
    block:redraw()
    return
  end

  block.cache.loading_earlier = true
  block.cache.follow_tail = false
  refresh_transcript(block, false)
  block:redraw()

  bridge.request("chat_load_earlier", {
    session = block.state.session,
    conversation = tostring(block.state.conversation or "1"),
    maxEntry = first_id - 1,
    limit = 50,
  }, function(ok, res)
    block.cache.loading_earlier = false
    if not ok or type(res) ~= "table" then
      set_toast(block, "Load earlier failed: " .. tostring(res), true)
      refresh_transcript(block, false)
      block:redraw()
      return
    end
    local loaded = res.entries or {}
    local merged = {}
    for _, e in ipairs(loaded) do merged[#merged + 1] = e end
    for _, e in ipairs(block.cache.earlier_entries or {}) do merged[#merged + 1] = e end
    block.cache.earlier_entries = merged
    if res.firstId then block.cache.earliest_id = res.firstId end
    block.cache.earlier_more = res.more == true
    refresh_transcript(block, false)
    set_toast(block, "Loaded " .. tostring(#loaded) .. " earlier message" .. (#loaded == 1 and "" or "s"))
  end)
end

local function run_slash_command(block, text)
  local cmd, rest = text:match("^(/%S+)%s*(.*)$")
  if not cmd then return false end
  local cl = cmd:lower()

  if cl == "/compact" then
    if block.state.mode ~= "chat" then
      set_toast(block, "/compact works inside an active Chat session", true)
      return true
    end
    block.cache.composer.text = ""
    bridge.request("chat_compact", {
      session = block.state.session,
      conversation = tostring(block.state.conversation or "1"),
      instructions = (rest and rest ~= "") and rest or nil,
    }, function(ok, err)
      set_toast(block, ok and "Compacting context…" or ("Compact failed: " .. tostring(err)), not ok)
    end)
    block:redraw()
    return true
  elseif cl == "/model" then
    block.cache.composer.text = ""
    open_model_picker(block)
    return true
  elseif cl == "/terminal" or cl == "/term" then
    block.cache.composer.text = ""
    if block.state.mode == "chat" then
      execute_add_pane(block, { id = "pi_term" })
    else
      execute_add_pane(block, { id = "local_shell" })
    end
    return true
  elseif cl == "/shell" then
    block.cache.composer.text = ""
    execute_add_pane(block, { id = "local_shell" })
    return true
  elseif cl == "/files" then
    block.cache.composer.text = ""
    execute_add_pane(block, { id = "files" })
    return true
  elseif cl == "/changes" then
    block.cache.composer.text = ""
    if block.state.mode ~= "chat" then
      set_toast(block, "/changes works inside an active Chat session", true)
      return true
    end
    execute_add_pane(block, { id = "changes" })
    return true
  elseif cl == "/info" then
    block.cache.composer.text = ""
    if block.state.mode ~= "chat" then
      set_toast(block, "/info works inside an active Chat session", true)
      return true
    end
    execute_add_pane(block, { id = "info" })
    return true
  elseif cl == "/new" then
    block.cache.composer.text = ""
    navigate_to(block, { mode = "start", title = "New Session" })
    return true
  elseif cl == "/home" then
    block.cache.composer.text = ""
    navigate_to(block, { mode = "home", title = "Home" })
    return true
  elseif cl == "/settings" then
    block.cache.composer.text = ""
    local ws = block.state.session ~= "" and block.state.session or ""
    local ttl = ws ~= "" and ((block.state.title ~= "" and block.state.title or "Session") .. " Settings") or "Global Settings"
    navigate_to(block, { mode = "settings", workspace = ws, title = ttl })
    return true
  elseif cl == "/inbox" then
    block.cache.composer.text = ""
    navigate_to(block, { mode = "inbox", title = "Inbox" })
    return true
  elseif cl == "/search" then
    block.cache.composer.text = ""
    navigate_to(block, { mode = "search", title = "Search" })
    return true
  end
  return false
end

local function submit_chat_or_start(block)
  local text = block.cache.composer.text or ""
  if text:match("^%s*$") then return end

  if text:sub(1, 1) == "/" then
    if run_slash_command(block, text) then
      return
    end
  end

  if block.state.mode == "start" then
    local title = text:gsub("\n.*", ""):sub(1, 48)
    block.cache.composer.text = ""
    local parent = block.cache.start_project and block.cache.start_project.workspace or ""
    local input = { nameFromFirstMessage = true }
    if block.cache.start_model then input.model = block.cache.start_model end
    if block.cache.start_folder and block.cache.start_machine then
      input.location = { machine = block.cache.start_machine, folder = block.cache.start_folder }
    end
    set_toast(block, "Starting session…")
    bridge.request("make_workspace", {
      parent = parent,
      kind = "pi.sessions.session",
      name = title,
      input = input,
    }, function(ok, res)
      if not ok or type(res) ~= "table" or not res.workspace then
        set_toast(block, "Could not start session: " .. tostring(res), true)
        return
      end
      local sid = res.workspace
      navigate_to(block, { mode = "chat", session = sid, title = title })
      hub.active_target = { mode = "chat", session = sid, title = title }
      hub.redraw_rails()
      -- Instant optimistic display for first message!
      block.cache.optimistic = { text = text, sent_at = os.time() * 1000, baseline_id = 0 }
      block.cache.follow_tail = true
      sync_spinner_timer(block)
      refresh_transcript(block, true)
      block:redraw()
      bridge.request("chat_submit", {
        session = sid,
        conversation = "1",
        text = text,
        whenBusy = "steer",
        to = "agent",
      }, function(ok2, err2)
        if not ok2 then
          block.cache.optimistic = nil
          sync_spinner_timer(block)
          refresh_transcript(block, false)
          set_toast(block, "Send failed: " .. tostring(err2), true)
        end
      end)
    end)
    block:redraw()
    return
  end

  -- Chat mode submit: Optimistic instant display + follow tail + spinner!
  local data = block.cache.session_data
  local entries = (data and data.entries) or {}
  local last_id = (#entries > 0 and entries[#entries].id) or 0
  block.cache.composer.text = ""
  block.cache.optimistic = { text = text, sent_at = os.time() * 1000, baseline_id = last_id }
  block.cache.follow_tail = true
  sync_spinner_timer(block)
  refresh_transcript(block, true)
  block:redraw()

  bridge.request("chat_submit", {
    session = block.state.session,
    conversation = tostring(block.state.conversation or "1"),
    text = text,
    whenBusy = block.state.when_busy or "steer",
    to = "agent",
  }, function(ok, err)
    if not ok then
      block.cache.optimistic = nil
      sync_spinner_timer(block)
      refresh_transcript(block, false)
      set_toast(block, "Send failed: " .. tostring(err), true)
    end
  end)
end

local function handle_modal_key(block, ev)
  local k, ch = ui.key_match(ev)

  if block.cache.modal == "figures" then
    if ui.is_esc(ev) or ch == "q" or ch == "$" or k == "enter" then
      block.cache.modal = nil
      block:redraw()
    end
    return true
  end

  if block.cache.modal == "model" then
    if ui.is_esc(ev) then
      block.cache.modal = nil
      block:redraw()
      return true
    end
    local filtered = filter_models(block.cache.modal_models, block.cache.model_search_field.text)
    if k == "down" or k == "ctrl+j" or (ev and ev.ctrl and k == "j") then
      block.cache.modal_sel = math.min(math.max(1, #filtered), (block.cache.modal_sel or 1) + 1)
      block:redraw()
      return true
    elseif k == "up" or k == "ctrl+k" or (ev and ev.ctrl and k == "k") then
      block.cache.modal_sel = math.max(1, (block.cache.modal_sel or 1) - 1)
      block:redraw()
      return true
    elseif k == "tab" then
      local cur = block.cache.modal_thinking or "medium"
      local idx = 4
      for i, lvl in ipairs(THINKING_LEVELS) do
        if lvl == cur then idx = (i % #THINKING_LEVELS) + 1 break end
      end
      block.cache.modal_thinking = THINKING_LEVELS[idx]
      block:redraw()
      return true
    elseif k == "enter" then
      apply_model_choice(block, filtered[block.cache.modal_sel or 1])
      return true
    else
      block.cache.model_search_field:key(ev)
      block.cache.modal_sel = 1
      block:redraw()
      return true
    end
  end

  if ui.is_esc(ev) or ch == "q" then
    block.cache.modal = nil
    block:redraw()
    return true
  end

  if block.cache.modal == "add_pane" then
    local items = build_add_pane_items(block)
    local num = tonumber(ch)
    if num and num >= 1 and num <= #items then
      execute_add_pane(block, items[num])
      return true
    elseif ch == "j" or k == "down" then
      block.cache.modal_sel = math.min(#items, (block.cache.modal_sel or 1) + 1)
      block:redraw()
      return true
    elseif ch == "k" or k == "up" then
      block.cache.modal_sel = math.max(1, (block.cache.modal_sel or 1) - 1)
      block:redraw()
      return true
    elseif k == "enter" then
      execute_add_pane(block, items[block.cache.modal_sel or 1])
      return true
    end
    return true
  end

  if block.cache.modal == "subagents" then
    local items = build_subagent_items(block)
    if ch == "j" or k == "down" then
      block.cache.modal_sel = math.min(math.max(1, #items), (block.cache.modal_sel or 1) + 1)
      block:redraw()
      return true
    elseif ch == "k" or k == "up" then
      block.cache.modal_sel = math.max(1, (block.cache.modal_sel or 1) - 1)
      block:redraw()
      return true
    elseif k == "enter" then
      local it = items[block.cache.modal_sel or 1]
      if it then
        block.cache.modal = nil
        navigate_to(block, {
          mode = "chat",
          session = block.state.session,
          conversation = it.conversation,
          title = block.state.title,
        })
      end
      return true
    elseif ch == "o" then
      local it = items[block.cache.modal_sel or 1]
      if it then
        block.cache.modal = nil
        ui.open_split(block.id, "com.enkelm.piroam.main", it.name, {
          mode = "chat",
          session = block.state.session,
          conversation = it.conversation,
          title = it.name,
        }, { direction = "horizontal", side = "after", ratio = 0.5 })
        block:redraw()
      end
      return true
    end
    return true
  end

  return false
end

local function draw_modal(block, frame)
  local st = ui.styles
  local col = ui.center_column(frame, 76)
  block.cache.modal_list = nil
  block.cache.modal_thinking_hit = nil

  if block.cache.modal == "add_pane" then
    local top, rest = col:cut_top(2)
    top:row(1):print(1, 1, st.bold("+ Add Pane to Session"))
    top:row(1):print_right(1, st.dim("Esc to close"))
    ui.hline(top:row(2), 1, st.divider)
    local items = build_add_pane_items(block)
    block.cache.modal_items = items
    local litems = {}
    for _, it in ipairs(items) do
      litems[#litems + 1] = { st.bold(it.label), st.dim(it.desc) }
    end
    block.cache.modal_list = rest:list{
      items = litems,
      columns = { { width = 30 }, { width = "auto" } },
      selected = block.cache.modal_sel or 1,
    }
    return
  end

  if block.cache.modal == "model" then
    local top, rest = col:cut_top(2)
    top:row(1):print(1, 1, st.bold("Choose a model"))
    local think_str = "Thinking: " .. tostring(block.cache.modal_thinking or "medium") .. " (Tab)"
    top:row(1):print_right(1, st.accent(think_str))
    local col_margin = frame.width > 76 and math.floor((frame.width - 76) / 2) or 0
    local tx2 = col_margin + col.width
    local tx1 = math.max(col_margin + 1, tx2 - rex.text.width(think_str) + 1)
    block.cache.modal_thinking_hit = { y = 3, x1 = tx1, x2 = tx2 }
    ui.hline(top:row(2), 1, st.divider)

    -- Live search field row
    local srow, after_s = rest:cut_top(2)
    srow:row(1):print(1, 1, st.accent("⌕ "))
    local _, sfield = srow:row(1):cut_left(2)
    sfield:field(block.cache.model_search_field, {
      focused = true,
      placeholder = "Filter models (sonnet, opus, gpt, gemini…)",
    })
    ui.hline(srow:row(2), 1, st.divider)

    local mid, foot = after_s:cut_bottom(1)
    local filtered = filter_models(block.cache.modal_models, block.cache.model_search_field.text)
    block.cache.modal_filtered_models = filtered
    if (block.cache.modal_sel or 1) > #filtered then
      block.cache.modal_sel = math.max(1, #filtered)
    end

    if #filtered == 0 then
      mid:print(2, 2, st.dim("No matching models."))
    else
      local litems = {}
      for _, m in ipairs(filtered) do
        local ctx_str = m.contextWindow > 0 and ui.format_tokens(m.contextWindow) or "—"
        litems[#litems + 1] = {
          m.name,
          st.dim(m.provider_name),
          st.dim(ctx_str),
          m.reasoning and st.accent("think") or st.dim(""),
        }
      end
      block.cache.modal_list = mid:list{
        items = litems,
        columns = {
          { title = "Model", width = "auto" },
          { title = "Provider", width = 18 },
          { title = "Ctx", width = 7 },
          { title = "Mode", width = 6 },
        },
        selected = block.cache.modal_sel or 1,
      }
    end
    foot:hints{
      { key = "Type", label = "filter" },
      { key = "↑↓/^J^K", label = "move" },
      { key = "Tab", label = "thinking" },
      { key = "↵", label = "select" },
      { key = "Esc", label = "cancel" },
    }
    return
  end

  if block.cache.modal == "figures" then
    local data = block.cache.session_data or {}
    local f = data.figures or {}
    local m = data.model or {}
    local used = tonumber(f.contextUsed) or 0
    local win = tonumber(f.contextWindow) or 0
    local free = win > 0 and math.max(0, win - used) or 0
    local pct = win > 0 and math.floor(((used / win) * 100) + 0.5) or 0
    local bar, bar_st = ui.meter(used, win, 24)

    local top, rest = col:cut_top(2)
    top:row(1):print(1, 1, st.bold("$ Context, Cache & Cost"))
    top:row(1):print_right(1, st.dim("Esc to close"))
    ui.hline(top:row(2), 1, st.divider)

    local mid, foot = rest:cut_bottom(1)
    local function print_row_pairs(y_row, pairs_list)
      local x = 4
      for _, p in ipairs(pairs_list) do
        local lbl, val, vst = p[1], tostring(p[2] or ""), p[3] or st.plain
        mid:print(x, y_row, st.dim(lbl))
        x = x + rex.text.width(lbl)
        mid:print(x, y_row, vst(val))
        x = x + rex.text.width(val) + 4
      end
    end

    local y = 2
    mid:print(2, y, st.bold("Context Window"))
    y = y + 1
    mid:print(4, y, bar_st(bar))
    mid:print(30, y, st.bold(win > 0 and (tostring(pct) .. "% used") or "—"))
    y = y + 1
    print_row_pairs(y, {
      { "Used: ", ui.format_tokens(used), st.plain },
      { "Free: ", win > 0 and ui.format_tokens(free) or "—", st.plain },
      { "Window: ", win > 0 and ui.format_tokens(win) or "—", st.plain },
    })
    y = y + 2

    mid:print(2, y, st.bold("Prompt Cache"))
    y = y + 1
    local ch_str = f.cacheHitPct ~= nil and (tostring(f.cacheHitPct) .. "%") or "—"
    print_row_pairs(y, {
      { "Cache hit rate: ", ch_str, st.accent },
    })
    y = y + 1
    print_row_pairs(y, {
      { "Cache read: ", ui.format_tokens(f.totalCacheRead), st.plain },
      { "Cache write: ", ui.format_tokens(f.totalCacheWrite), st.plain },
    })
    y = y + 2

    mid:print(2, y, st.bold("Token Breakdown (Session Total)"))
    y = y + 1
    local tot_tok = (tonumber(f.totalInput) or 0) + (tonumber(f.totalOutput) or 0)
      + (tonumber(f.totalCacheRead) or 0) + (tonumber(f.totalCacheWrite) or 0)
    print_row_pairs(y, {
      { "Input: ", ui.format_tokens(f.totalInput), st.plain },
      { "Output: ", ui.format_tokens(f.totalOutput), st.plain },
      { "Total: ", ui.format_tokens(tot_tok), st.bold },
    })
    y = y + 2

    mid:print(2, y, st.bold("Cost & Active Model"))
    y = y + 1
    print_row_pairs(y, {
      { "Total cost: ", ui.format_cost(f.totalCost), st.ok_bold },
    })
    y = y + 1
    local m_lbl = m.model and (tostring(m.model) .. (m.thinking and m.thinking ~= "off" and (" · " .. m.thinking) or "")) or "(none)"
    print_row_pairs(y, {
      { "Model: ", m_lbl, st.plain },
    })

    foot:hints{
      { key = "Esc/q/$", label = "close" },
    }
    return
  end

  if block.cache.modal == "subagents" then
    local top, rest = col:cut_top(2)
    top:row(1):print(1, 1, st.bold("▸ Conversations & Subagents"))
    top:row(1):print_right(1, st.dim("Esc to close"))
    ui.hline(top:row(2), 1, st.divider)
    local mid, foot = rest:cut_bottom(1)
    local items = build_subagent_items(block)
    block.cache.modal_subagents = items
    if #items == 0 then
      mid:print(2, 2, st.dim("No subagents in this session."))
    else
      local litems = {}
      for _, it in ipairs(items) do
        local badge, bst
        if it.status == "running" then badge, bst = "● running", st.warn_bold
        elseif it.status == "failed" then badge, bst = "✕ failed", st.err_bold
        elseif it.status == "done" then badge, bst = "✓ done", st.ok
        else badge, bst = "○ idle", st.dim end
        local nm = (it.current and "▸ " or "  ") .. it.name
        litems[#litems + 1] = {
          it.current and st.bold(nm) or st.plain(nm),
          bst(badge),
          st.dim(it.model),
          st.dim("#" .. it.conversation),
        }
      end
      block.cache.modal_list = mid:list{
        items = litems,
        columns = {
          { title = "Conversation", width = "auto" },
          { title = "Status", width = 11 },
          { title = "Model", width = 22 },
          { title = "Key", width = 6 },
        },
        selected = block.cache.modal_sel or 1,
      }
    end
    foot:hints{
      { key = "↵", label = "switch" },
      { key = "o", label = "open split" },
      { key = "j/k", label = "move" },
      { key = "Esc", label = "close" },
    }
  end
end

local function draw_composer_dock(block, area, opts, start_y)
  local st = ui.styles
  local col = ui.center_column(area, 76)
  local col_x0 = area.width > 76 and math.floor((area.width - 76) / 2) or 0
  local has_warning = opts.no_model == true
  local slash_matches = opts.slash_matches
  local y_area = col
  local cur_y = start_y or 1

  block.cache.hit = block.cache.hit or {}

  -- Dock row above composer (Chat only: Subagents / Follow left, Detail/Bell right)
  if opts.show_dock ~= false then
    local dock_row
    dock_row, y_area = y_area:cut_top(1)
    local lx = 1
    if opts.subagent_count and opts.subagent_count > 0 then
      local s_lbl = "▸ Subagents · " .. tostring(opts.subagent_count) .. " (B)"
      dock_row:print(lx, 1, st.accent(s_lbl))
      local sw = rex.text.width(s_lbl)
      block.cache.hit.subagents = { y = cur_y, x1 = col_x0 + lx, x2 = col_x0 + lx + sw - 1 }
      lx = lx + sw + 2
    end
    if opts.follow_paused then
      local f_lbl = "↓ Follow (G)"
      dock_row:print(lx, 1, st.warn_bold(f_lbl))
      local fw = rex.text.width(f_lbl)
      block.cache.hit.follow = { y = cur_y, x1 = col_x0 + lx, x2 = col_x0 + lx + fw - 1 }
    end
    local detail_lbl = "Detail:" .. (DETAIL_NAMES[block.state.detail_level or 2] or "Standard") .. " · 🔔"
    dock_row:print_right(1, st.dim(detail_lbl))
    local dw = rex.text.width(detail_lbl)
    block.cache.hit.detail = { y = cur_y, x1 = col_x0 + col.width - dw + 1, x2 = col_x0 + col.width }
    cur_y = cur_y + 1
  end

  -- Inline slash-command hint bar when composer starts with `/`
  if slash_matches then
    local srow
    srow, y_area = y_area:cut_top(1)
    if #slash_matches == 0 then
      srow:print(2, 1, st.dim("No matching slash command"))
    else
      local parts = {}
      local max_w = math.max(20, srow.width - 4)
      local used_w = 0
      for i, c in ipairs(slash_matches) do
        local seg = (i == 1 and (c.usage .. " (" .. c.desc .. ")") or c.cmd)
        local add_w = rex.text.width(seg) + (i > 1 and 3 or 0)
        if used_w + add_w > max_w then break end
        parts[#parts + 1] = seg
        used_w = used_w + add_w
      end
      srow:print(2, 1, st.accent(table.concat(parts, " · ")))
      if srow.width >= 50 then
        srow:print_right(1, st.dim("Tab ↹"))
      end
    end
    cur_y = cur_y + 1
  end

  -- Warning banner (1:1 from screenshot: "⚠ No model is chosen      Choose model")
  if has_warning then
    local wrow
    wrow, y_area = y_area:cut_top(1)
    wrow:apply(st.warn_bar)
    wrow:print(2, 1, st.warn_bold("⚠ No model is chosen"))
    wrow:print_right(1, st.warn_bold("Choose model (^P) "))
    block.cache.hit.warn_model = { y = cur_y, x1 = col_x0 + 1, x2 = col_x0 + col.width }
    cur_y = cur_y + 1
  end

  -- Composer Box: top border + input row + bottom action row + bottom border
  local comp_y1 = cur_y
  local box_top, after_top = y_area:cut_top(1)
  local w = box_top.width
  if w >= 4 then
    box_top:print(1, 1, (block.cache.composing and st.plain or st.dim)("╭" .. string.rep("─", w - 2) .. "╮"))
  end
  cur_y = cur_y + 1

  local in_row, after_in = after_top:cut_top(1)
  local b_st = block.cache.composing and st.plain or st.dim
  in_row:print(1, 1, b_st("│ "))
  local _, inner = in_row:cut_left(2)
  local field_area, right_border = inner:cut_right(2)
  right_border:print(1, 1, b_st(" │"))
  field_area:field(block.cache.composer, {
    focused = block.cache.composing,
    placeholder = opts.placeholder or "Message Pi…",
  })
  cur_y = cur_y + 1

  local act_row, after_act = after_in:cut_top(1)
  act_row:print(1, 1, b_st("│ "))
  act_row:print(3, 1, st.bold("+"))
  if opts.busy then
    local wb_lbl = " [" .. tostring(block.state.when_busy or "steer") .. " ^F]"
    act_row:print(5, 1, st.dim(wb_lbl))
  end
  local send_str = opts.busy and "■ Stop (^C)" or "↑"
  local send_st = opts.busy and st.err_bold or (block.cache.composing and st.bold or st.dim)
  local sw = rex.text.width(send_str)
  local sx = math.max(5, act_row.width - sw - 2)
  act_row:print(sx, 1, send_st(send_str))
  act_row:print_right(1, b_st(" │"))
  if opts.busy then
    block.cache.hit.stop_btn = { y = cur_y, x1 = col_x0 + sx, x2 = col_x0 + sx + sw - 1 }
  end
  cur_y = cur_y + 1

  local box_bot, meta_area = after_act:cut_top(1)
  if w >= 4 then
    box_bot:print(1, 1, b_st("╰" .. string.rep("─", w - 2) .. "╯"))
  end
  block.cache.hit.composer = { y1 = comp_y1, y2 = cur_y, x1 = col_x0 + 1, x2 = col_x0 + col.width }
  cur_y = cur_y + 1

  -- Meta footer directly beneath box
  if meta_area.height >= 1 then
    local mrow = meta_area:row(1)
    local model_lbl = opts.model_label or "Choose a model"
    mrow:print(1, 1, opts.no_model and st.dim(model_lbl) or st.plain(model_lbl))
    local mw = rex.text.width(model_lbl)
    block.cache.hit.model_footer = { y = cur_y, x1 = col_x0 + 1, x2 = col_x0 + mw + 1 }

    local right_meta = {}
    if opts.location_label and opts.location_label ~= "" then
      right_meta[#right_meta + 1] = "🖥 " .. opts.location_label
    end
    if opts.figures then
      local f = opts.figures
      local bar = ui.meter(f.contextUsed, f.contextWindow, 5)
      local ctx_str = ui.format_tokens(f.contextUsed) .. "/" .. (f.contextWindow > 0 and ui.format_tokens(f.contextWindow) or "—")
      local ch_str = f.cacheHitPct ~= nil and ("CH " .. tostring(f.cacheHitPct) .. "%") or "CH —"
      right_meta[#right_meta + 1] = bar .. " " .. ctx_str
      right_meta[#right_meta + 1] = ch_str
      right_meta[#right_meta + 1] = ui.format_cost(f.totalCost)
    end
    local rstr = table.concat(right_meta, "  ")
    mrow:print_right(1, st.dim(rstr))
    if opts.figures and rstr ~= "" then
      local rw = rex.text.width(rstr)
      block.cache.hit.figures_footer = { y = cur_y, x1 = col_x0 + col.width - rw + 1, x2 = col_x0 + col.width }
    end
  end
end

local function draw_chat(block, frame)
  local st = ui.styles
  local data = block.cache.session_data or {}
  local me_name = (hub.rail_data and hub.rail_data.me and hub.rail_data.me.name) or ""
  block.cache.hit = {}
  block.cache.main_list = nil

  -- Top tab strip: [Chat]  [+]                           [Enkelm]
  local top, body = frame:cut_top(2)
  local tbar = top:row(1)
  local conv_suffix = (tostring(block.state.conversation or "1") ~= "1") and (" #" .. tostring(block.state.conversation)) or ""
  local tab_lbl = "Chat" .. conv_suffix
  tbar:print(2, 1, st.tab_active(tab_lbl))
  local plus_x = 2 + rex.text.width(tab_lbl) + 2
  local term_n = #(data.terminals or {})
  local plus_lbl = term_n > 0 and ("+  (Term:" .. tostring(term_n) .. ")") or "+"
  tbar:print(plus_x, 1, st.dim(plus_lbl))
  block.cache.hit.tab_plus = { y = 1, x1 = plus_x - 1, x2 = plus_x + rex.text.width(plus_lbl) + 1 }
  if me_name ~= "" then
    tbar:print_right(1, st.dim(me_name .. " "))
  end
  ui.hline(top:row(2), 1, st.divider)

  if block.cache.modal then
    draw_modal(block, body)
    return
  end

  local no_model = (data.model == nil)
  local slash_matches = block.cache.composing and match_slash_commands(block.cache.composer.text or "") or nil
  local composer_h = 6 + (no_model and 1 or 0) + (slash_matches and 1 or 0)
  local mid, hints_row = body:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end
  local comp_area
  mid, comp_area = mid:cut_bottom(composer_h)

  -- Centered transcript column
  local tcol = ui.center_column(mid, 92)
  if block.cache.last_width ~= tcol.width then
    block.cache.last_width = tcol.width
    if data.entries or block.cache.optimistic then
      refresh_transcript(block, false)
    end
  end
  tcol:text_view(block.cache.tv)
  if block.cache.need_scroll_bottom then
    block.cache.need_scroll_bottom = false
    pcall(function() block.cache.tv:scroll(999999) end)
    -- Schedule one redraw on next tick so scrolled viewport paints immediately
    block:after(0, function() block:redraw() end)
  end

  -- Composer Dock (starts at row 2 + mid.height + 1)
  local comp_start_y = 2 + mid.height + 1
  local model_lbl = "Choose a model"
  if data.model and data.model.model then
    model_lbl = tostring(data.model.model)
    if data.model.thinking and data.model.thinking ~= "off" then
      model_lbl = model_lbl .. " · " .. tostring(data.model.thinking)
    end
  end
  local loc_lbl = "This device"
  if data.location and data.location.folder then
    local f = data.location.folder
    if f:find("/Pi/scratch/", 1, true) then
      loc_lbl = "This device"
    else
      local base = f:match("([^/]+)$") or ui.short_path(f)
      if #base > 18 then base = "…" .. base:sub(-17) end
      loc_lbl = base
    end
  end

  draw_composer_dock(block, comp_area, {
    no_model = no_model,
    busy = (data.live and data.live.busy == true) or block.cache.optimistic ~= nil,
    model_label = model_lbl,
    location_label = loc_lbl,
    figures = data.figures,
    subagent_count = #(data.subagents or {}),
    follow_paused = block.cache.follow_tail == false,
    slash_matches = slash_matches,
    placeholder = block.cache.composing and "Message Pi… (or /command)" or "Press i to message Pi…",
  }, comp_start_y)

  if toast_row then
    toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast))
  end

  if block.cache.composing then
    hints_row:hints{
      { key = "↵", label = "send" },
      { key = "/", label = "commands" },
      { key = "^P", label = "model" },
      { key = "^N", label = "+ pane" },
      { key = "^T", label = "terminal" },
      { key = "Esc", label = "normal" },
    }
  else
    local h = {
      { key = "i", label = "compose" },
      { key = "+", label = "pane" },
      { key = "m", label = "model" },
      { key = "v", label = "detail" },
      { key = "$", label = "figures" },
      { key = "Q", label = "quote" },
    }
    if has_earlier_entries(block, data) then
      h[#h + 1] = { key = "E", label = "earlier" }
    end
    if data.live and data.live.queued and #data.live.queued > 0 then
      h[#h + 1] = { key = "W", label = "withdraw" }
    end
    if block.cache.follow_tail == false then
      h[#h + 1] = { key = "G", label = "follow" }
    else
      h[#h + 1] = { key = "j/k", label = "scroll" }
    end
    hints_row:hints(h)
  end
end

local function draw_start(block, frame)
  local st = ui.styles
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  top:row(1):print(2, 1, st.bold("New Session"))
  local me_name = (hub.rail_data and hub.rail_data.me and hub.rail_data.me.name) or ""
  if me_name ~= "" then top:row(1):print_right(1, st.dim(me_name .. " ")) end
  ui.hline(top:row(2), 1, st.divider)

  if block.cache.modal then
    draw_modal(block, body)
    return
  end

  local mid, hints_row = body:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  local col = ui.center_column(mid, 76)
  local pad_top = math.max(1, math.floor((col.height - 13) / 2))
  local _, center = col:cut_top(pad_top)

  local heading = "What do you want to do?"
  local hpad = math.max(1, math.floor((center.width - #heading) / 2))
  center:print(math.max(1, math.floor(center.width / 2)), 1, st.bold("π"))
  center:print(hpad, 3, st.bold(heading))

  local where_str
  if block.cache.start_project then
    where_str = "Work on [" .. block.cache.start_project.name .. "]"
    if block.cache.start_folder then
      where_str = where_str .. " in [" .. ui.short_path(block.cache.start_folder) .. "]"
    end
  elseif block.cache.start_folder then
    where_str = "Work in [" .. ui.short_path(block.cache.start_folder) .. "]"
  else
    where_str = "Work [without a project]"
  end
  local wpad = math.max(1, math.floor((center.width - rex.text.width(where_str)) / 2))
  center:print(wpad, 5, st.dim(where_str))

  local _, comp_area = center:cut_top(6)
  local comp_start_y = 2 + pad_top + 6 + 1
  local sm = block.cache.start_model
  local model_lbl = sm and (sm.model .. (sm.thinking ~= "off" and (" · " .. sm.thinking) or "")) or "Choose a model (^P)"
  local slash_matches = block.cache.composing and match_slash_commands(block.cache.composer.text or "") or nil
  draw_composer_dock(block, comp_area, {
    show_dock = false,
    no_model = false,
    slash_matches = slash_matches,
    model_label = model_lbl,
    location_label = block.cache.start_folder and ui.short_path(block.cache.start_folder) or "This device",
    placeholder = "Message Pi… (or /command)",
  }, comp_start_y)

  if toast_row then
    toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast))
  end

  hints_row:hints{
    { key = "↵", label = "start session" },
    { key = "^P", label = "model" },
    { key = "^W", label = "folder" },
    { key = "^K", label = "project" },
    { key = "/", label = "commands" },
  }
end

local function draw_home(block, frame)
  local st = ui.styles
  local data = hub.rail_data or {}
  local me_name = (data.me and data.me.name) or "there"
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  top:row(1):print(2, 1, st.bold("π Pi Roam  Home"))
  top:row(1):print_right(1, st.dim(me_name .. " "))
  ui.hline(top:row(2), 1, st.divider)

  local mid, hints_row = body:cut_bottom(1)
  local col = ui.center_column(mid, 84)
  local col_x0 = mid.width > 84 and math.floor((mid.width - 84) / 2) or 0
  col:print(2, 2, st.bold("Welcome, " .. me_name))
  col:print(2, 3, st.dim("Craft anything, with anyone, anywhere — natively inside Rex."))

  col:print(2, 5, st.bold("Apps"))
  local x = 4
  local home_chips = {}
  local chip_defs = {
    { id = "start", label = "[1] New Session" },
    { id = "inbox", label = "[2] Inbox (" .. tostring(#(data.inbox or {})) .. ")" },
    { id = "settings", label = "[3] Settings" },
    { id = "search", label = "[4] Search" },
  }
  for _, c in ipairs(chip_defs) do
    col:print(x, 6, st.accent(c.label))
    local cw = rex.text.width(c.label)
    home_chips[#home_chips + 1] = { id = c.id, y = 2 + 6, x1 = col_x0 + x, x2 = col_x0 + x + cw - 1 }
    x = x + cw + 3
  end
  block.cache.hit.home_chips = home_chips

  col:print(2, 8, st.bold("Model Providers"))
  local y = 9
  local providers = data.models or {}
  if #providers == 0 then
    col:print(4, y, st.dim("Loading providers… (or open Global Settings)"))
    y = y + 1
  else
    for _, p in ipairs(providers) do
      local pname = p.name or p.provider or "Provider"
      col:print(4, y, st.ok("● "))
      col:print(6, y, st.plain(pname))
      col:print(6 + rex.text.width(pname) + 2, y, st.dim(tostring(#(p.models or {})) .. " models"))
      y = y + 1
    end
  end

  local root_ws = data.workspaces and data.workspaces[""]
  local things = root_ws and root_ws.things or {}
  col:print(2, y + 1, st.bold("Global Things (" .. tostring(#things) .. ")"))
  col:print(4, y + 2, st.dim("Press 3 to inspect/edit Global Things, or L in the Rail to toggle inline Things."))

  hints_row:hints{
    { key = "1", label = "new session" },
    { key = "2", label = "inbox" },
    { key = "3", label = "settings" },
    { key = "4", label = "search" },
  }
end

local function draw_settings(block, frame)
  local st = ui.styles
  local data = hub.rail_data or {}
  local ws_id = block.state.workspace or ""
  local ws = (data.workspaces and data.workspaces[ws_id]) or (data.workspaces and data.workspaces[""]) or {}
  local things = ws.things or {}
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  top:row(1):print(2, 1, st.bold("⚙ " .. (block.state.title ~= "" and block.state.title or "Global Settings")))
  top:row(1):print_right(1, st.dim(tostring(#things) .. " things "))
  ui.hline(top:row(2), 1, st.divider)

  local mid, hints_row = body:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  block.cache.settings_things = things
  if #things == 0 then
    mid:print(2, 2, st.dim("No things in this workspace."))
  else
    local items = {}
    for _, th in ipairs(things) do
      local flags = {}
      if th.fixed then flags[#flags + 1] = "fixed" end
      if th.hidden then flags[#flags + 1] = "disabled" end
      items[#items + 1] = {
        st.thing(ui.kind_badge(th.kind)),
        th.name or "(unnamed)",
        st.dim(ui.short_kind(th.kind)),
        st.dim(table.concat(flags, " ")),
      }
    end
    block.cache.main_list = mid:list{
      items = items,
      columns = {
        { title = "Type", width = 6 },
        { title = "Thing", width = "auto" },
        { title = "Kind", width = 24 },
        { title = "State", width = 12 },
      },
      selected = block.cache.list_sel or 1,
    }
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  hints_row:hints{
    { key = "↵", label = "inspect/edit" },
    { key = "a", label = "add thing" },
    { key = "H", label = "disable/enable" },
    { key = "r", label = "rename" },
    { key = "d", label = "delete" },
  }
end

local function draw_inbox(block, frame)
  local st = ui.styles
  local reqs = (hub.rail_data and hub.rail_data.inbox) or bridge.inbox or {}
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  top:row(1):print(2, 1, st.bold("📥 Inbox · Waiting for me (" .. tostring(#reqs) .. ")"))
  ui.hline(top:row(2), 1, st.divider)

  local mid, hints_row = body:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  if #reqs == 0 then
    local col = ui.center_column(mid, 60)
    col:print(2, 3, st.ok_bold("All caught up"))
    col:print(2, 4, st.dim("No agent requests are waiting for your response."))
  else
    local items = {}
    for _, req in ipairs(reqs) do
      local title = type(req.title) == "string" and req.title or req.type or req.request
      items[#items + 1] = { st.warn_bold("▲"), title, st.dim(req.place or ""), st.dim(req.asker or "") }
    end
    block.cache.main_list = mid:list{
      items = items,
      columns = {
        { width = 2 },
        { title = "Request", width = "auto" },
        { title = "Place", width = 18 },
        { title = "From", width = 14 },
      },
      selected = block.cache.list_sel or 1,
    }
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  hints_row:hints{
    { key = "a", label = "approve" },
    { key = "x", label = "decline" },
    { key = "r", label = "reply" },
    { key = "j/k", label = "move" },
  }
end

local function draw_search(block, frame)
  local st = ui.styles
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  top:row(1):print(2, 1, st.bold("⌕ Search Pi Roam"))
  ui.hline(top:row(2), 1, st.divider)

  local srow, rest = body:cut_top(2)
  srow:row(1):print(2, 1, st.accent("⌕ "))
  local _, sfield = srow:row(1):cut_left(3)
  sfield:field(block.cache.search_field, { focused = block.cache.composing, placeholder = "Search sessions, transcripts, and things… (Enter to search)" })
  block.cache.hit.search_input = { y = 3, x1 = 1, x2 = frame.width }
  ui.hline(srow:row(2), 1, st.divider)

  local mid, hints_row = rest:cut_bottom(1)
  local hits = block.cache.search_hits or {}
  if #hits == 0 then
    mid:print(2, 2, st.dim("Type a query and press Enter to search across all Pi Roam transcripts."))
  else
    local items = {}
    for _, h in ipairs(hits) do
      local title = (h.place and h.place.title) or h.session or "Session"
      local snip = (h.snippet or ""):gsub("%s+", " ")
      items[#items + 1] = { st.bold(title), snip, st.dim(ui.time_ago(h.messageAt)) }
    end
    block.cache.main_list = mid:list{
      items = items,
      columns = {
        { title = "Session", width = 22 },
        { title = "Match", width = "auto" },
        { title = "When", width = 6 },
      },
      selected = block.cache.list_sel or 1,
    }
  end

  hints_row:hints{
    { key = "↵", label = block.cache.composing and "search" or "open" },
    { key = "Esc/i", label = "toggle list/input" },
    { key = "j/k", label = "move" },
  }
end

local function draw_thing(block, frame)
  local st = ui.styles
  local data = block.cache.thing_data or {}
  local row = data.row or {}
  local kind = data.kind or block.state.kind or ""
  local title = row.name or block.state.title or "Thing"
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  top:row(1):print(2, 1, st.bold("π " .. title))
  top:row(1):print_right(1, st.thing(ui.kind_badge(kind) .. " · " .. ui.short_kind(kind) .. " "))
  ui.hline(top:row(2), 1, st.divider)

  local mid, hints_row = body:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  if is_switch_kind(kind) and #(block.cache.switch_rows or {}) > 0 then
    local items = {}
    for _, r in ipairs(block.cache.switch_rows) do
      local check = r.mode == "readonly" and st.dim("  ·  ") or (r.enabled and st.ok_bold("[ ✓ ]") or st.err("[   ]"))
      items[#items + 1] = { check, r.label, st.dim(r.desc) }
    end
    block.cache.main_list = mid:list{
      items = items,
      columns = { { title = "State", width = 6 }, { title = "Setting", width = "auto" }, { title = "Value", width = 14 } },
      selected = block.cache.list_sel or 1,
    }
  else
    mid:text_view(block.cache.tv)
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  if is_switch_kind(kind) then
    hints_row:hints{ { key = "Space/↵", label = "toggle" }, { key = "j/k", label = "move" }, { key = "H", label = "hide" }, { key = "y", label = "copy" } }
  elseif kind == "pi.markdown-documents.document" or kind == "pi.prompt.instructions" then
    hints_row:hints{ { key = "a", label = "append" }, { key = "e", label = "edit" }, { key = "j/k", label = "scroll" }, { key = "y", label = "copy" } }
  else
    hints_row:hints{ { key = "j/k", label = "scroll" }, { key = "H", label = "hide" }, { key = "y", label = "copy" } }
  end
end

local function toggle_thing_switch_at(block, idx)
  local data = block.cache.thing_data or {}
  local kind = data.kind or block.state.kind or ""
  local ws = (data.row and data.row.from) or block.state.workspace or ""
  local item = (block.cache.switch_rows or {})[idx]
  if not item then return end
  if item.mode == "bool_switch" then
    bridge.request("thing_set", { workspace = ws, thing = block.state.thing, kind = kind, patch = { [item.key] = not item.enabled } }, function(ok, err)
      set_toast(block, ok and (item.key .. " toggled") or tostring(err), not ok)
    end)
  elseif item.mode == "coding_tool" then
    local stt = data.content and data.content.state or {}
    local dis = {}
    for _, t in ipairs(stt.disabled or {}) do dis[t] = true end
    if item.enabled then dis[item.key] = true else dis[item.key] = nil end
    local arr = rex.json.array()
    for _, t in ipairs(CODING_TOOLS) do if dis[t] then arr[#arr + 1] = t end end
    bridge.request("thing_set", { workspace = ws, thing = block.state.thing, kind = kind, patch = { disabled = arr } }, function(ok, err)
      set_toast(block, ok and (item.key .. " updated") or tostring(err), not ok)
    end)
  end
end

local function in_rect(x, y, r)
  if not r then return false end
  if r.y then return y == r.y and x >= r.x1 and x <= r.x2 end
  return y >= r.y1 and y <= r.y2 and x >= r.x1 and x <= r.x2
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.main",
    title = "Pi Roam Workspace",
    description = "1:1 Pi Roam main workspace (Chat, Start, Home, Settings, Inbox, Search, and Thing Editor).",
    options = {
      type = "object",
      properties = {
        mode = { type = "string", description = "start, chat, home, settings, inbox, search, or thing." },
        session = { type = "string" },
        conversation = { type = "string" },
        workspace = { type = "string" },
        thing = { type = "string" },
        kind = { type = "string" },
        title = { type = "string" },
      },
    },
    create = function(block)
      block.state.detail_level = block.state.detail_level or 2
      block.state.when_busy = block.state.when_busy or "steer"
      block.cache.composer = rex.tui.field()
      block.cache.search_field = rex.tui.field()
      block.cache.model_search_field = rex.tui.field()
      block.cache.tv = rex.tui.text_view()
      block.cache.tv.wrap = true

      hub.register_main(block, function(target)
        navigate_to(block, target)
      end)

      bridge.on_status("main:" .. block.id, function() block:redraw() end)

      local initial = {
        mode = block.state.mode or (block.options and block.options.mode) or "start",
        session = block.state.session or (block.options and block.options.session) or "",
        conversation = block.state.conversation or (block.options and block.options.conversation) or "1",
        workspace = block.state.workspace or (block.options and block.options.workspace) or "",
        thing = block.state.thing or (block.options and block.options.thing) or "",
        kind = block.state.kind or (block.options and block.options.kind) or "",
        title = block.state.title or (block.options and block.options.title) or "",
      }
      navigate_to(block, initial)
    end,
    close = function(block)
      clear_active_sub(block)
      hub.unregister_main(block.id)
      bridge.off_status("main:" .. block.id)
    end,
    on = {
      paste = function(block, ev)
        local txt = type(ev) == "table" and (ev.text or ev.data) or (type(ev) == "string" and ev or "")
        if txt == "" then return end
        local mode = block.state.mode or "start"
        if block.cache.modal == "model" then
          local clean = txt:gsub("[\r\n]+", " ")
          pcall(function() block.cache.model_search_field:insert(clean) end)
          block.cache.modal_sel = 1
          block:redraw()
          return
        end
        if mode == "search" then
          local clean = txt:gsub("[\r\n]+", " ")
          block.cache.composing = true
          pcall(function() block.cache.search_field:insert(clean) end)
          block:redraw()
          return
        end
        if mode == "chat" or mode == "start" then
          block.cache.composing = true
          pcall(function() block.cache.composer:insert(txt) end)
          block:redraw()
        end
      end,
      mouse = function(block, ev)
        if not ev then return end
        local kind = ev.kind or ev.action or ev.type or ""
        local btn = ev.button
        if kind ~= "press" or (btn ~= nil and btn ~= "left") then return end

        local x = tonumber(ev.x) or 0
        local y = tonumber(ev.y) or 0
        local mode = block.state.mode or "start"
        local hit = block.cache.hit or {}

        -- Active modals take click priority
        if block.cache.modal then
          if block.cache.modal == "figures" then
            block.cache.modal = nil
            block:redraw()
            return
          end
          if block.cache.modal == "model" and in_rect(x, y, block.cache.modal_thinking_hit) then
            local cur = block.cache.modal_thinking or "medium"
            local idx = 4
            for i, lvl in ipairs(THINKING_LEVELS) do
              if lvl == cur then idx = (i % #THINKING_LEVELS) + 1 break end
            end
            block.cache.modal_thinking = THINKING_LEVELS[idx]
            block:redraw()
            return
          end
          if block.cache.modal_list then
            local ok, idx = pcall(function() return block.cache.modal_list:at(x, y) end)
            if ok and type(idx) == "number" and idx >= 1 then
              block.cache.modal_sel = idx
              if block.cache.modal == "add_pane" then
                execute_add_pane(block, (block.cache.modal_items or {})[idx])
              elseif block.cache.modal == "model" then
                apply_model_choice(block, (block.cache.modal_filtered_models or {})[idx])
              elseif block.cache.modal == "subagents" then
                local it = (block.cache.modal_subagents or {})[idx]
                if it then
                  block.cache.modal = nil
                  navigate_to(block, {
                    mode = "chat",
                    session = block.state.session,
                    conversation = it.conversation,
                    title = block.state.title,
                  })
                end
              end
              return
            end
          end
          return
        end

        -- Chat top tab bar '+' button
        if mode == "chat" and in_rect(x, y, hit.tab_plus) then
          block.cache.modal = "add_pane"
          block.cache.modal_sel = 1
          block:redraw()
          return
        end

        -- Chat & Start interactive dock / warning / composer / footer regions
        if mode == "chat" or mode == "start" then
          if in_rect(x, y, hit.stop_btn) and mode == "chat" then
            bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
              set_toast(block, ok and "Stopped" or tostring(err), not ok)
            end)
            return
          end
          if in_rect(x, y, hit.warn_model) or in_rect(x, y, hit.model_footer) then
            open_model_picker(block)
            return
          end
          if in_rect(x, y, hit.figures_footer) and mode == "chat" then
            block.cache.modal = "figures"
            block:redraw()
            return
          end
          if in_rect(x, y, hit.follow) and mode == "chat" then
            block.cache.follow_tail = true
            block.cache.need_scroll_bottom = true
            pcall(function() block.cache.tv:scroll(999999) end)
            block:redraw()
            return
          end
          if in_rect(x, y, hit.subagents) and mode == "chat" then
            block.cache.modal = "subagents"
            block.cache.modal_sel = 1
            block:redraw()
            return
          end
          if in_rect(x, y, hit.detail) and mode == "chat" then
            block.state.detail_level = ((block.state.detail_level or 2) % 4) + 1
            refresh_transcript(block, false)
            set_toast(block, "Detail level: " .. DETAIL_NAMES[block.state.detail_level])
            return
          end
          if in_rect(x, y, hit.composer) then
            block.cache.composing = true
            block:redraw()
            return
          end
        end

        -- Home view chip clicks
        if mode == "home" then
          for _, c in ipairs(hit.home_chips or {}) do
            if in_rect(x, y, c) then
              if c.id == "start" then navigate_to(block, { mode = "start" })
              elseif c.id == "inbox" then navigate_to(block, { mode = "inbox" })
              elseif c.id == "settings" then navigate_to(block, { mode = "settings", workspace = "", title = "Global Settings" })
              elseif c.id == "search" then navigate_to(block, { mode = "search" }) end
              return
            end
          end
          return
        end

        -- Search input click
        if mode == "search" and in_rect(x, y, hit.search_input) then
          block.cache.composing = true
          block:redraw()
          return
        end

        -- List-backed views (Settings, Inbox, Search, Switch Thing)
        if block.cache.main_list then
          local ok, idx = pcall(function() return block.cache.main_list:at(x, y) end)
          if ok and type(idx) == "number" and idx >= 1 then
            block.cache.list_sel = idx
            if mode == "settings" then
              local th = (block.cache.settings_things or {})[idx]
              if th then
                navigate_to(block, { mode = "thing", workspace = block.state.workspace or "", thing = th.thing, kind = th.kind, title = th.name })
              end
            elseif mode == "search" then
              local h = (block.cache.search_hits or {})[idx]
              if h then
                navigate_to(block, { mode = "chat", session = h.session, conversation = tostring(h.conversation or "1"), title = h.place and h.place.title or "Session" })
              end
            elseif mode == "thing" then
              toggle_thing_switch_at(block, idx)
            else
              block:redraw()
            end
          end
        end
      end,
    },
    keys = {
      ["ctrl+p"] = function(block)
        local m = block.state.mode or "start"
        if m == "chat" or m == "start" then open_model_picker(block) end
      end,
      ["ctrl+n"] = function(block)
        if block.state.mode == "chat" then
          block.cache.modal = "add_pane"
          block.cache.modal_sel = 1
          block:redraw()
        end
      end,
      ["ctrl+t"] = function(block)
        if block.state.mode == "chat" then
          execute_add_pane(block, { id = "pi_term" })
        end
      end,
      ["ctrl+c"] = function(block)
        if block.state.mode == "chat" then
          bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
            set_toast(block, ok and "Stopped" or tostring(err), not ok)
          end)
        end
      end,
      ["ctrl+f"] = function(block)
        if block.state.mode == "chat" then
          block.state.when_busy = block.state.when_busy == "steer" and "followUp" or "steer"
          set_toast(block, "When busy: " .. block.state.when_busy)
        end
      end,
      ["ctrl+w"] = function(block)
        if block.state.mode == "start" then
          local rec = hub.rail_data and hub.rail_data.recentFolders or {}
          local def = block.cache.start_folder or (rec[1] and rec[1].folder) or os.getenv("HOME") or "/"
          local folder = block:input{ title = "Working folder", value = def }
          if folder and folder ~= "" then
            block.cache.start_folder = folder
            local machines = hub.rail_data and hub.rail_data.machines or {}
            block.cache.start_machine = (rec[1] and rec[1].machine) or (machines[1] and machines[1].machine) or nil
            block:redraw()
          end
        end
      end,
      ["ctrl+k"] = function(block)
        if block.cache.modal == "model" then
          handle_modal_key(block, { key = "k", ctrl = true })
          return
        end
        if block.state.mode == "start" then
          local root = hub.rail_data and hub.rail_data.workspaces and hub.rail_data.workspaces[""]
          local projs = {}
          for _, c in ipairs(root and root.children or {}) do
            if not c.leaf and c.kind ~= "pi.sessions.session" then projs[#projs + 1] = c end
          end
          if #projs == 0 then
            set_toast(block, "No projects yet (press P in Rail to create one)")
          else
            local cur = block.cache.start_project
            local idx = 1
            if cur then
              for i, p in ipairs(projs) do
                if p.workspace == cur.workspace then idx = i + 1 break end
              end
            end
            block.cache.start_project = projs[idx]
            block:redraw()
          end
        end
      end,
      ["ctrl+j"] = function(block)
        if block.cache.modal == "model" then
          handle_modal_key(block, { key = "j", ctrl = true })
        end
      end,
    },
    key = function(block, ev)
      local k, ch = ui.key_match(ev)
      if block.cache.modal then
        handle_modal_key(block, ev)
        return
      end

      local mode = block.state.mode or "start"

      -- Global ctrl shortcuts inside Chat & Start (handles both ev.key == "ctrl+x" and ev.ctrl)
      if mode == "chat" or mode == "start" then
        if k == "ctrl+p" or (ev and ev.ctrl and k == "p") then open_model_picker(block) return end
        if (k == "ctrl+n" or (ev and ev.ctrl and k == "n")) and mode == "chat" then
          block.cache.modal = "add_pane"
          block.cache.modal_sel = 1
          block:redraw()
          return
        end
        if (k == "ctrl+t" or (ev and ev.ctrl and k == "t")) and mode == "chat" then
          execute_add_pane(block, { id = "pi_term" })
          return
        end
        if (k == "ctrl+c" or (ev and ev.ctrl and k == "c")) and mode == "chat" then
          bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
            set_toast(block, ok and "Stopped" or tostring(err), not ok)
          end)
          return
        end
        if (k == "ctrl+f" or (ev and ev.ctrl and k == "f")) and mode == "chat" then
          block.state.when_busy = block.state.when_busy == "steer" and "followUp" or "steer"
          set_toast(block, "When busy: " .. block.state.when_busy)
          return
        end
        if (k == "ctrl+w" or (ev and ev.ctrl and k == "w")) and mode == "start" then
          local rec = hub.rail_data and hub.rail_data.recentFolders or {}
          local def = block.cache.start_folder or (rec[1] and rec[1].folder) or os.getenv("HOME") or "/"
          local folder = block:input{ title = "Working folder", value = def }
          if folder and folder ~= "" then
            block.cache.start_folder = folder
            local machines = hub.rail_data and hub.rail_data.machines or {}
            block.cache.start_machine = (rec[1] and rec[1].machine) or (machines[1] and machines[1].machine) or nil
            block:redraw()
          end
          return
        end
        if (k == "ctrl+k" or (ev and ev.ctrl and k == "k")) and mode == "start" then
          local root = hub.rail_data and hub.rail_data.workspaces and hub.rail_data.workspaces[""]
          local projs = {}
          for _, c in ipairs(root and root.children or {}) do
            if not c.leaf and c.kind ~= "pi.sessions.session" then projs[#projs + 1] = c end
          end
          if #projs == 0 then
            set_toast(block, "No projects yet (press P in Rail to create one)")
          else
            local cur = block.cache.start_project
            local idx = 1
            if cur then
              for i, p in ipairs(projs) do
                if p.workspace == cur.workspace then idx = i + 1 break end
              end
            end
            block.cache.start_project = projs[idx]
            block:redraw()
          end
          return
        end
      end

      -- Compose input routing for Chat & Start
      if (mode == "chat" or mode == "start") and block.cache.composing then
        if ui.is_esc(ev) then
          if mode == "chat" and (block.cache.composer.text or "") == "" and block.cache.session_data and block.cache.session_data.live and block.cache.session_data.live.busy then
            bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") })
            set_toast(block, "Stopped")
            return
          end
          block.cache.composing = false
          block:redraw()
          return
        elseif k == "tab" then
          local txt = block.cache.composer.text or ""
          local matches = match_slash_commands(txt)
          if matches and #matches > 0 then
            local top_cmd = matches[1].cmd
            block.cache.composer.text = top_cmd .. (top_cmd == "/compact" and " " or "")
            block:redraw()
            return
          end
        elseif k == "enter" then
          submit_chat_or_start(block)
          return
        else
          block.cache.composer:key(ev)
          block:redraw()
          return
        end
      end

      -- Normal mode per face
      if mode == "chat" then
        if ch == "i" or k == "enter" then
          block.cache.composing = true
          block:redraw()
        elseif ch == "+" then
          block.cache.modal = "add_pane"
          block.cache.modal_sel = 1
          block:redraw()
        elseif ch == "m" then
          open_model_picker(block)
        elseif ch == "$" then
          block.cache.modal = "figures"
          block:redraw()
        elseif ch == "B" then
          local items = build_subagent_items(block)
          if #items <= 1 then
            set_toast(block, "No subagents in this session yet")
          else
            block.cache.modal = "subagents"
            block.cache.modal_sel = 1
            block:redraw()
          end
        elseif ch == "Q" then
          local entries = combined_entries(block, block.cache.session_data)
          local last_txt = nil
          for idx = #entries, 1, -1 do
            local e = entries[idx]
            if e and e.role == "assistant" and e.text and e.text ~= "" then
              last_txt = e.text
              break
            end
          end
          if not last_txt then
            set_toast(block, "No assistant answer to quote")
          else
            local excerpt = last_txt:gsub("%s+", " "):sub(1, 220)
            if #last_txt > 220 then excerpt = excerpt .. "…" end
            block.cache.composing = true
            pcall(function() block.cache.composer:insert("> " .. excerpt .. " ") end)
            block:redraw()
          end
        elseif ch == "W" then
          local queued = block.cache.session_data and block.cache.session_data.live and block.cache.session_data.live.queued or {}
          local newest = queued[#queued]
          if not newest then
            set_toast(block, "No queued message to withdraw")
          else
            bridge.request("chat_withdraw", {
              session = block.state.session,
              conversation = tostring(block.state.conversation or "1"),
              item = newest.id,
            }, function(ok, res)
              if ok and res == "withdrawn" then
                block.cache.composing = true
                if newest.text and newest.text ~= "" then
                  pcall(function() block.cache.composer:insert(newest.text) end)
                end
                set_toast(block, "Withdrew queued message into composer")
              else
                set_toast(block, ok and "Message already sent" or ("Withdraw failed: " .. tostring(res)), not ok)
              end
            end)
          end
        elseif ch == "E" then
          load_earlier_messages(block)
        elseif ch == "w" then
          local loc = block.cache.session_data and block.cache.session_data.location or {}
          local machines = block.cache.session_data and block.cache.session_data.machines or {}
          local rec = (block.cache.session_data and block.cache.session_data.recentFolders)
            or (hub.rail_data and hub.rail_data.recentFolders) or {}
          local m_id = loc.machine or (rec[1] and rec[1].machine) or (machines[1] and machines[1].machine)
          if not m_id then set_toast(block, "No machine available", true) return end
          local folder = block:input{
            title = "Move session working folder",
            value = loc.folder or (rec[1] and rec[1].folder) or os.getenv("HOME") or "/",
          }
          if folder and folder ~= "" then
            bridge.request("set_location", {
              session = block.state.session,
              conversation = tostring(block.state.conversation or "1"),
              location = { machine = m_id, folder = folder },
            }, function(ok, err)
              set_toast(block, ok and ("Folder → " .. ui.short_path(folder)) or tostring(err), not ok)
            end)
          end
        elseif ch == "v" then
          block.state.detail_level = ((block.state.detail_level or 2) % 4) + 1
          refresh_transcript(block, false)
          set_toast(block, "Detail level: " .. DETAIL_NAMES[block.state.detail_level])
        elseif ch == "x" then
          bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
            set_toast(block, ok and "Stopped" or tostring(err), not ok)
          end)
        elseif ch == "c" then
          bridge.request("chat_compact", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
            set_toast(block, ok and "Compacting…" or tostring(err), not ok)
          end)
        elseif k == "tab" then
          local convs = block.cache.session_data and block.cache.session_data.conversations or {}
          if #convs > 1 then
            local idx = 1
            for i, c in ipairs(convs) do
              if tostring(c.conversation) == tostring(block.state.conversation) then idx = i break end
            end
            local nxt = convs[(idx % #convs) + 1]
            navigate_to(block, { mode = "chat", session = block.state.session, conversation = tostring(nxt.conversation), title = block.state.title })
          end
        elseif ch == "y" then
          block:copy(block.cache.tv.text or "")
          set_toast(block, "Copied transcript")
        elseif ch == "G" or k == "end" then
          block.cache.follow_tail = true
          block.cache.need_scroll_bottom = true
          pcall(function() block.cache.tv:scroll(999999) end)
          block:redraw()
        else
          if ch == "k" or k == "up" or k == "pageup" or ch == "g" or k == "home"
            or k == "ctrl+u" or k == "ctrl+b"
            or (ev and ev.ctrl and (k == "u" or k == "b"))
          then
            block.cache.follow_tail = false
          end
          block.cache.tv:key(ev)
          block:redraw()
        end
        return
      end

      if mode == "start" then
        if ch == "i" or k == "enter" then
          block.cache.composing = true
          block:redraw()
        elseif ch == "m" then
          open_model_picker(block)
        end
        return
      end

      if mode == "home" then
        if ch == "1" then navigate_to(block, { mode = "start" })
        elseif ch == "2" then navigate_to(block, { mode = "inbox" })
        elseif ch == "3" then navigate_to(block, { mode = "settings", workspace = "", title = "Global Settings" })
        elseif ch == "4" then navigate_to(block, { mode = "search" }) end
        return
      end

      if mode == "settings" then
        local things = block.cache.settings_things or {}
        if ch == "j" or k == "down" then
          block.cache.list_sel = math.min(#things, (block.cache.list_sel or 1) + 1)
          block:redraw()
        elseif ch == "k" or k == "up" then
          block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1)
          block:redraw()
        elseif k == "enter" and things[block.cache.list_sel or 1] then
          local th = things[block.cache.list_sel or 1]
          navigate_to(block, { mode = "thing", workspace = block.state.workspace or "", thing = th.thing, kind = th.kind, title = th.name })
        elseif ch == "H" and things[block.cache.list_sel or 1] then
          local th = things[block.cache.list_sel or 1]
          bridge.request("hide_thing", { workspace = block.state.workspace or "", thing = th.thing, hidden = not th.hidden }, function(ok, err)
            set_toast(block, ok and (th.hidden and "Enabled here" or "Disabled here") or tostring(err), not ok)
          end)
        elseif ch == "a" then
          local kind_in = block:input{ title = "New Thing kind (doc | instructions | full kind)", value = "doc" }
          if kind_in and kind_in ~= "" then
            local kind, input = kind_in, {}
            if kind_in == "doc" then kind, input = "pi.markdown-documents.document", { markdown = "# New Document\n\n" }
            elseif kind_in == "instructions" then kind, input = "pi.prompt.instructions", { text = "" } end
            local name = block:input{ title = "Name" }
            if name and name ~= "" then
              bridge.request("make_thing", { workspace = block.state.workspace or "", kind = kind, name = name, input = input }, function(ok, res)
                set_toast(block, ok and ("Created " .. name) or tostring(res), not ok)
              end)
            end
          end
        end
        return
      end

      if mode == "inbox" then
        local reqs = (hub.rail_data and hub.rail_data.inbox) or bridge.inbox or {}
        local req = reqs[block.cache.list_sel or 1]
        if ch == "j" or k == "down" then block.cache.list_sel = math.min(#reqs, (block.cache.list_sel or 1) + 1); block:redraw()
        elseif ch == "k" or k == "up" then block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1); block:redraw()
        elseif req and ch == "a" then
          bridge.request("request_answer", { request = req.request, answer = true }, function(ok, err) set_toast(block, ok and "Approved" or tostring(err), not ok) end)
        elseif req and ch == "x" then
          bridge.request("request_answer", { request = req.request, answer = false }, function(ok, err) set_toast(block, ok and "Declined" or tostring(err), not ok) end)
        elseif req and ch == "r" then
          local txt = block:input{ title = "Reply to request" }
          if txt ~= nil then
            bridge.request("request_answer", { request = req.request, answer = txt }, function(ok, err) set_toast(block, ok and "Replied" or tostring(err), not ok) end)
          end
        end
        return
      end

      if mode == "search" then
        if block.cache.composing then
          if ui.is_esc(ev) then
            block.cache.composing = false
            block:redraw()
          elseif k == "enter" then
            local q = block.cache.search_field.text or ""
            if q ~= "" then
              bridge.request("search_sessions", { query = q, limit = 30 }, function(ok, res)
                if ok and res and res.hits then
                  block.cache.search_hits = res.hits
                  block.cache.list_sel = 1
                  block.cache.composing = false
                else
                  set_toast(block, "Search failed: " .. tostring(res), true)
                end
                block:redraw()
              end)
            end
          else
            block.cache.search_field:key(ev)
            block:redraw()
          end
        else
          local hits = block.cache.search_hits or {}
          if ch == "i" or ch == "/" then block.cache.composing = true; block:redraw()
          elseif ch == "j" or k == "down" then block.cache.list_sel = math.min(#hits, (block.cache.list_sel or 1) + 1); block:redraw()
          elseif ch == "k" or k == "up" then block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1); block:redraw()
          elseif k == "enter" and hits[block.cache.list_sel or 1] then
            local h = hits[block.cache.list_sel or 1]
            navigate_to(block, { mode = "chat", session = h.session, conversation = tostring(h.conversation or "1"), title = h.place and h.place.title or "Session" })
          end
        end
        return
      end

      if mode == "thing" then
        local data = block.cache.thing_data or {}
        local kind = data.kind or block.state.kind or ""
        local ws = (data.row and data.row.from) or block.state.workspace or ""
        if is_switch_kind(kind) then
          local rows = block.cache.switch_rows or {}
          if ch == "j" or k == "down" then block.cache.list_sel = math.min(#rows, (block.cache.list_sel or 1) + 1); block:redraw(); return
          elseif ch == "k" or k == "up" then block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1); block:redraw(); return
          elseif k == "space" or ch == " " or k == "enter" then
            toggle_thing_switch_at(block, block.cache.list_sel or 1)
            return
          end
        end
        if (kind == "pi.markdown-documents.document" or kind == "pi.prompt.instructions") and (ch == "a" or ch == "e") then
          local append = (ch == "a")
          local cur = kind == "pi.markdown-documents.document"
            and (data.content and data.content.markdown or "")
            or (data.content and data.content.state and data.content.state.text or "")
          local txt = block:input{ title = append and "Append text" or "Replace text", value = append and "" or cur }
          if txt ~= nil then
            local nxt = append and (cur ~= "" and (cur .. "\n" .. txt) or txt) or txt
            if kind == "pi.markdown-documents.document" then
              bridge.request("doc_write", { workspace = ws, thing = block.state.thing, markdown = nxt }, function(ok, err) set_toast(block, ok and "Saved" or tostring(err), not ok) end)
            else
              bridge.request("instructions_set", { workspace = ws, thing = block.state.thing, text = nxt }, function(ok, err) set_toast(block, ok and "Saved" or tostring(err), not ok) end)
            end
          end
          return
        end
        if ch == "y" then block:copy(block.cache.tv.text or ""); set_toast(block, "Copied")
        elseif ch == "H" then
          local hid = data.row and data.row.hidden == true
          bridge.request("hide_thing", { workspace = block.state.workspace or "", thing = block.state.thing, hidden = not hid }, function(ok, err)
            set_toast(block, ok and (hid and "Enabled" or "Disabled") or tostring(err), not ok)
          end)
        else
          block.cache.tv:key(ev)
          block:redraw()
        end
      end
    end,
    draw = function(block, frame)
      local mode = block.state.mode or "start"
      if mode == "chat" then draw_chat(block, frame)
      elseif mode == "start" then draw_start(block, frame)
      elseif mode == "home" then draw_home(block, frame)
      elseif mode == "settings" then draw_settings(block, frame)
      elseif mode == "inbox" then draw_inbox(block, frame)
      elseif mode == "search" then draw_search(block, frame)
      elseif mode == "thing" then draw_thing(block, frame)
      else draw_start(block, frame) end
    end,
  }
end

return M
