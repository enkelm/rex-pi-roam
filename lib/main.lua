-- 1:1 Pi Roam Main Workspace custom Lua block (com.enkelm.piroam.main)
-- Hosts Chat (exact 1:1 layout from screenshot), Start Screen, Home, Settings, Inbox, Search, and Thing Editor.
-- Integrates natively with Rex Terminals (com.superlogical.terminal.shell) and Rex File Browser (com.superlogical.fs.browser).

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local THINKING_LEVELS = { "off", "minimal", "low", "medium", "high", "xhigh", "max" }
local CODING_TOOLS = { "read", "write", "edit", "bash" }
local DETAIL_NAMES = { "Answers", "Standard", "Thinking", "Every step" }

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

local function format_chat_transcript(data, detail_level, col_width)
  if not data then return "" end
  local entries = data.entries or {}
  local live = data.live or {}
  local lines = {}
  local w = math.max(40, math.min(92, col_width or 76))
  detail_level = detail_level or 2

  -- Top edge row ("Start of conversation" centered, matching screenshot)
  local edge = data.hasEarlier and "↑ Earlier messages" or "Start of conversation"
  local pad = math.max(0, math.floor((w - #edge) / 2))
  lines[#lines + 1] = string.rep(" ", pad) .. edge
  lines[#lines + 1] = ""

  -- Group consecutive tool calls/results nicely at detail <= 2
  local i = 1
  while i <= #entries do
    local e = entries[i]
    if e.role == "user" or e.role == "chat" or e.role == "subagent" then
      local tag = (e.role == "chat") and ("Chat · " .. (e.authorName or "")) or (e.role == "subagent" and ("Subagent · " .. (e.authorName or "")) or "You")
      local ts = ui.format_clock(e.timestamp)
      lines[#lines + 1] = "╭─ " .. tag .. (ts ~= "" and (" · " .. ts) or "")
      for line in (e.text or ""):gmatch("[^\n]+") do
        lines[#lines + 1] = "│ " .. line
      end
      if e.mentions and #e.mentions > 0 then
        lines[#lines + 1] = "│ @" .. table.concat(e.mentions, " @")
      end
      lines[#lines + 1] = "╰─"
      lines[#lines + 1] = ""
    elseif e.role == "assistant" then
      if detail_level >= 3 and e.thinking and e.thinking ~= "" then
        lines[#lines + 1] = "  ┄ Thought ┄"
        for line in e.thinking:gmatch("[^\n]+") do
          lines[#lines + 1] = "  " .. line
        end
        lines[#lines + 1] = ""
      end
      if e.toolCalls and #e.toolCalls > 0 and detail_level >= 2 then
        local names = {}
        for _, tc in ipairs(e.toolCalls) do names[#names + 1] = tc.name or "tool" end
        lines[#lines + 1] = "  ▸ Tool call: " .. table.concat(names, ", ")
        if detail_level >= 4 then
          for _, tc in ipairs(e.toolCalls) do
            if tc.arguments then
              lines[#lines + 1] = "    " .. tostring(rex.json.encode(tc.arguments)):sub(1, 140)
            end
          end
        end
      end
      if e.text and e.text ~= "" then
        lines[#lines + 1] = e.text
        local ts = ui.format_clock(e.timestamp)
        if ts ~= "" then
          lines[#lines + 1] = "  " .. ts
        end
        lines[#lines + 1] = ""
      end
      if e.errorMessage and e.errorMessage ~= "" then
        lines[#lines + 1] = "⚠ Error: " .. e.errorMessage
        lines[#lines + 1] = ""
      end
    elseif e.role == "tool" then
      if detail_level >= 4 then
        local icon = e.isError and "✕" or "✓"
        lines[#lines + 1] = "  " .. icon .. " " .. (e.toolName or "tool") .. (e.durationMs and e.durationMs > 0 and (" (" .. tostring(e.durationMs) .. "ms)") or "")
        if e.text and e.text ~= "" then
          local shown = 0
          for line in e.text:gmatch("[^\n]+") do
            shown = shown + 1
            if shown <= 8 then lines[#lines + 1] = "    " .. line end
          end
          if shown > 8 then lines[#lines + 1] = "    … (" .. tostring(shown - 8) .. " more lines)" end
        end
        lines[#lines + 1] = ""
      elseif detail_level >= 2 and e.isError then
        lines[#lines + 1] = "  ✕ " .. (e.toolName or "tool") .. " failed: " .. (e.text or ""):sub(1, 120)
      end
    elseif e.role == "marker" then
      local lbl = "── " .. (e.label or "Marker") .. " ──"
      local mpad = math.max(0, math.floor((w - #lbl) / 2))
      lines[#lines + 1] = string.rep(" ", mpad) .. lbl
      lines[#lines + 1] = ""
    end
    i = i + 1
  end

  -- Live streaming state
  if live.compacting then
    lines[#lines + 1] = "── Compacting context… ──"
  end
  if live.busy then
    if live.activeTools and #live.activeTools > 0 then
      local tnames = {}
      for _, t in ipairs(live.activeTools) do
        tnames[#tnames + 1] = (t.name or "tool") .. "(" .. (t.status or "running") .. ")"
      end
      lines[#lines + 1] = "● Working: " .. table.concat(tnames, ", ")
    else
      lines[#lines + 1] = "● Working…"
    end
    if live.streamingThinking and live.streamingThinking ~= "" and detail_level >= 2 then
      local tlines = {}
      for l in live.streamingThinking:gmatch("[^\n]+") do tlines[#tlines + 1] = l end
      local start_i = math.max(1, #tlines - 4)
      for j = start_i, #tlines do
        lines[#lines + 1] = "  " .. tlines[j]
      end
    end
    if live.streamingText and live.streamingText ~= "" then
      lines[#lines + 1] = live.streamingText
    end
    lines[#lines + 1] = ""
  end

  if live.runFailure then
    lines[#lines + 1] = "⚠ Run ended: " .. tostring(live.runFailure.reason or "failed") .. (live.runFailure.detail and (" — " .. tostring(live.runFailure.detail)) or "")
    lines[#lines + 1] = ""
  end

  if live.queued and #live.queued > 0 then
    for _, q in ipairs(live.queued) do
      lines[#lines + 1] = "╭─ Queued (" .. tostring(q.mode) .. ")"
      lines[#lines + 1] = "│ " .. tostring(q.text or "")
      lines[#lines + 1] = "╰─"
    end
  end

  return table.concat(lines, "\n")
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
  block.cache.list_sel = 1
  block.cache.session_data = nil
  block.cache.thing_data = nil
  block.cache.request_data = nil
  block.cache.search_hits = {}
  block.cache.switch_rows = {}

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
      local nm = (data and data.info and data.info.name) or block.state.title or "Chat"
      block:set_title("Chat · " .. nm)
      block.cache.tv.text = format_chat_transcript(data, block.state.detail_level or 2, block.cache.last_width)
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

local function open_model_picker(block)
  local provider_models = (block.cache.session_data and block.cache.session_data.models)
    or (hub.rail_data and hub.rail_data.models)
    or {}
  local flat = flatten_models(provider_models)
  if #flat == 0 then
    -- Fetch on demand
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

local function submit_chat_or_start(block)
  local text = block.cache.composer.text or ""
  if text:match("^%s*$") then return end

  -- Slash command /compact in Chat mode
  if block.state.mode == "chat" and text:match("^/compact") then
    local instr = text:gsub("^/compact%s*", "")
    block.cache.composer.text = ""
    bridge.request("chat_compact", {
      session = block.state.session,
      conversation = tostring(block.state.conversation or "1"),
      instructions = instr ~= "" and instr or nil,
    }, function(ok, err)
      set_toast(block, ok and "Compacting context…" or ("Compact failed: " .. tostring(err)), not ok)
    end)
    block:redraw()
    return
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
      bridge.request("chat_submit", {
        session = sid,
        conversation = "1",
        text = text,
        whenBusy = "steer",
        to = "agent",
      }, function(ok2, err2)
        if not ok2 then set_toast(block, "Send failed: " .. tostring(err2), true) end
      end)
    end)
    block:redraw()
    return
  end

  -- Chat mode submit
  block.cache.composer.text = ""
  bridge.request("chat_submit", {
    session = block.state.session,
    conversation = tostring(block.state.conversation or "1"),
    text = text,
    whenBusy = block.state.when_busy or "steer",
    to = "agent",
  }, function(ok, err)
    if not ok then set_toast(block, "Send failed: " .. tostring(err), true) end
  end)
  block:redraw()
end

local function handle_modal_key(block, ev)
  local k = ev and ev.key or ""
  if k == "escape" or k == "q" then
    block.cache.modal = nil
    block:redraw()
    return true
  end

  if block.cache.modal == "add_pane" then
    local items = build_add_pane_items(block)
    local num = tonumber(k)
    if num and num >= 1 and num <= #items then
      execute_add_pane(block, items[num])
      return true
    elseif k == "j" or k == "down" then
      block.cache.modal_sel = math.min(#items, (block.cache.modal_sel or 1) + 1)
      block:redraw()
      return true
    elseif k == "k" or k == "up" then
      block.cache.modal_sel = math.max(1, (block.cache.modal_sel or 1) - 1)
      block:redraw()
      return true
    elseif k == "enter" then
      execute_add_pane(block, items[block.cache.modal_sel or 1])
      return true
    end
    return true
  end

  if block.cache.modal == "model" then
    local models = block.cache.modal_models or {}
    if k == "j" or k == "down" then
      block.cache.modal_sel = math.min(#models, (block.cache.modal_sel or 1) + 1)
      block:redraw()
    elseif k == "k" or k == "up" then
      block.cache.modal_sel = math.max(1, (block.cache.modal_sel or 1) - 1)
      block:redraw()
    elseif k == "t" or k == "tab" then
      local cur = block.cache.modal_thinking or "medium"
      local idx = 4
      for i, lvl in ipairs(THINKING_LEVELS) do
        if lvl == cur then idx = (i % #THINKING_LEVELS) + 1 break end
      end
      block.cache.modal_thinking = THINKING_LEVELS[idx]
      block:redraw()
    elseif k == "enter" then
      local m = models[block.cache.modal_sel or 1]
      if m then
        local choice = {
          provider = m.provider,
          model = m.model,
          thinking = m.reasoning and (block.cache.modal_thinking or "medium") or "off",
        }
        block.cache.modal = nil
        if block.state.mode == "start" then
          block.cache.start_model = choice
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
    end
    return true
  end

  return false
end

local function draw_modal(block, frame)
  local st = ui.styles
  local col = ui.center_column(frame, 72)

  if block.cache.modal == "add_pane" then
    local top, rest = col:cut_top(2)
    top:row(1):print(1, 1, st.bold("+ Add Pane to Session"))
    top:row(1):print_right(1, st.dim("Esc to close"))
    ui.hline(top:row(2), 1, st.divider)
    local items = build_add_pane_items(block)
    local litems = {}
    for _, it in ipairs(items) do
      litems[#litems + 1] = { st.bold(it.label), st.dim(it.desc) }
    end
    rest:list{
      items = litems,
      columns = { { width = 30 }, { width = "auto" } },
      selected = block.cache.modal_sel or 1,
    }
    return
  end

  if block.cache.modal == "model" then
    local top, rest = col:cut_top(2)
    top:row(1):print(1, 1, st.bold("Choose a model"))
    top:row(1):print_right(1, st.accent("Thinking: " .. tostring(block.cache.modal_thinking or "medium") .. " (Tab)"))
    ui.hline(top:row(2), 1, st.divider)
    local mid, foot = rest:cut_bottom(1)
    local models = block.cache.modal_models or {}
    local litems = {}
    for _, m in ipairs(models) do
      local ctx_str = m.contextWindow > 0 and ui.format_tokens(m.contextWindow) or "—"
      litems[#litems + 1] = {
        m.name,
        st.dim(m.provider_name),
        st.dim(ctx_str),
        m.reasoning and st.accent("think") or st.dim(""),
      }
    end
    mid:list{
      items = litems,
      columns = {
        { title = "Model", width = "auto" },
        { title = "Provider", width = 18 },
        { title = "Ctx", width = 7 },
        { title = "Mode", width = 6 },
      },
      selected = block.cache.modal_sel or 1,
    }
    foot:hints{
      { key = "↵", label = "select" },
      { key = "Tab", label = "thinking" },
      { key = "j/k", label = "move" },
      { key = "Esc", label = "cancel" },
    }
  end
end

local function draw_composer_dock(block, area, opts)
  local st = ui.styles
  local col = ui.center_column(area, 76)
  local has_warning = opts.no_model == true
  local has_dock = true
  local y_area = col

  -- Dock row above composer (Chat only: Subagents left, Detail/Bell right)
  if opts.show_dock ~= false then
    local dock_row
    dock_row, y_area = y_area:cut_top(1)
    if opts.subagent_count and opts.subagent_count > 0 then
      dock_row:print(1, 1, st.accent("▸ Subagents · " .. tostring(opts.subagent_count) .. " (Tab)"))
    end
    local detail_lbl = "Detail:" .. (DETAIL_NAMES[block.state.detail_level or 2] or "Standard")
    dock_row:print_right(1, st.dim(detail_lbl .. " · 🔔"))
  end

  -- Warning banner (1:1 from screenshot: "⚠ No model is chosen      Choose model")
  if has_warning then
    local wrow
    wrow, y_area = y_area:cut_top(1)
    wrow:apply(st.warn_bar)
    wrow:print(2, 1, st.warn_bold("⚠ No model is chosen"))
    wrow:print_right(1, st.warn_bold("Choose model (^P) "))
  end

  -- Composer Box: top border + input row + bottom action row + bottom border
  local box_top, after_top = y_area:cut_top(1)
  local w = box_top.width
  if w >= 4 then
    box_top:print(1, 1, st.dim("╭" .. string.rep("─", w - 2) .. "╮"))
  end

  local in_row, after_in = after_top:cut_top(1)
  in_row:print(1, 1, st.dim("│ "))
  local _, inner = in_row:cut_left(2)
  local field_area, right_border = inner:cut_right(2)
  right_border:print(1, 1, st.dim(" │"))
  field_area:field(block.cache.composer, {
    focused = block.cache.composing,
    placeholder = opts.placeholder or "Message Pi…",
  })

  local act_row, after_act = after_in:cut_top(1)
  act_row:print(1, 1, st.dim("│ "))
  act_row:print(3, 1, st.bold("+"))
  local send_str = opts.busy and "■ Stop (^C)" or "↑"
  local send_st = opts.busy and st.err_bold or (block.cache.composing and st.bold or st.dim)
  local sx = math.max(5, act_row.width - rex.text.width(send_str) - 2)
  act_row:print(sx, 1, send_st(send_str))
  act_row:print_right(1, st.dim(" │"))

  local box_bot, meta_area = after_act:cut_top(1)
  if w >= 4 then
    box_bot:print(1, 1, st.dim("╰" .. string.rep("─", w - 2) .. "╯"))
  end

  -- Meta footer directly beneath box (1:1 from screenshot!)
  if meta_area.height >= 1 then
    local mrow = meta_area:row(1)
    local model_lbl = opts.model_label or "Choose a model"
    mrow:print(1, 1, opts.no_model and st.dim(model_lbl) or st.plain(model_lbl))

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
    mrow:print_right(1, st.dim(table.concat(right_meta, "  ")))
  end
end

local function draw_chat(block, frame)
  local st = ui.styles
  local data = block.cache.session_data or {}
  local me_name = (hub.rail_data and hub.rail_data.me and hub.rail_data.me.name) or ""

  -- Top tab strip matching screenshot: [Chat]  [+]                           [Enkelm]
  local top, body = frame:cut_top(2)
  local tbar = top:row(1)
  tbar:print(2, 1, st.tab_active("Chat"))
  local term_n = #(data.terminals or {})
  local plus_lbl = term_n > 0 and ("  +  (Term:" .. tostring(term_n) .. ")") or "  +"
  tbar:print(7, 1, st.dim(plus_lbl))
  if me_name ~= "" then
    tbar:print_right(1, st.dim(me_name .. " "))
  end
  ui.hline(top:row(2), 1, st.divider)

  if block.cache.modal then
    draw_modal(block, body)
    return
  end

  local no_model = (data.model == nil)
  local composer_h = no_model and 7 or 6
  local mid, hints_row = body:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end
  local comp_area
  mid, comp_area = mid:cut_bottom(composer_h)

  -- Centered transcript column
  local tcol = ui.center_column(mid, 92)
  if block.cache.last_width ~= tcol.width then
    block.cache.last_width = tcol.width
    if data.entries then
      block.cache.tv.text = format_chat_transcript(data, block.state.detail_level or 2, tcol.width)
    end
  end
  tcol:text_view(block.cache.tv)

  -- Composer Dock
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
    busy = data.live and data.live.busy == true,
    model_label = model_lbl,
    location_label = loc_lbl,
    figures = data.figures,
    subagent_count = #(data.subagents or {}),
    placeholder = block.cache.composing and "Message Pi…" or "Press i to message Pi…",
  })

  if toast_row then
    toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast))
  end

  if block.cache.composing then
    hints_row:hints{
      { key = "↵", label = "send" },
      { key = "^P", label = "model" },
      { key = "^N", label = "+ pane/term" },
      { key = "^T", label = "terminal" },
      { key = "Esc", label = "normal" },
    }
  else
    hints_row:hints{
      { key = "i", label = "compose" },
      { key = "+", label = "add pane" },
      { key = "m", label = "model" },
      { key = "w", label = "folder" },
      { key = "v", label = "detail" },
      { key = "j/k", label = "scroll" },
      { key = "x", label = "stop" },
    }
  end
end

local function draw_start(block, frame)
  local st = ui.styles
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
  local pad_top = math.max(1, math.floor((col.height - 12) / 2))
  local _, center = col:cut_top(pad_top)

  local heading = "What do you want to do?"
  local hpad = math.max(1, math.floor((center.width - #heading) / 2))
  center:print(math.max(1, math.floor(center.width / 2)), 1, st.bold("π"))
  center:print(hpad, 3, st.bold(heading))

  -- Interactive "Where" sentence matching Pi Roam StartWhere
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
  local wpad = math.max(1, math.floor((center.width - #where_str) / 2))
  center:print(wpad, 5, st.dim(where_str))

  local _, comp_area = center:cut_top(6)
  local sm = block.cache.start_model
  local model_lbl = sm and (sm.model .. (sm.thinking ~= "off" and (" · " .. sm.thinking) or "")) or "Choose a model (^P)"
  draw_composer_dock(block, comp_area, {
    show_dock = false,
    no_model = false,
    model_label = model_lbl,
    location_label = block.cache.start_folder and ui.short_path(block.cache.start_folder) or "This device",
    placeholder = "Message Pi…",
  })

  if toast_row then
    toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast))
  end

  hints_row:hints{
    { key = "↵", label = "start session" },
    { key = "^P", label = "model" },
    { key = "^W", label = "folder" },
    { key = "^K", label = "project" },
  }
end

local function draw_home(block, frame)
  local st = ui.styles
  local data = hub.rail_data or {}
  local me_name = (data.me and data.me.name) or "there"
  local top, body = frame:cut_top(2)
  top:row(1):print(2, 1, st.bold("π Pi Roam  Home"))
  top:row(1):print_right(1, st.dim(me_name .. " "))
  ui.hline(top:row(2), 1, st.divider)

  local mid, hints_row = body:cut_bottom(1)
  local col = ui.center_column(mid, 84)
  col:print(2, 2, st.bold("Welcome, " .. me_name))
  col:print(2, 3, st.dim("Craft anything, with anyone, anywhere — natively inside Rex."))

  col:print(2, 5, st.bold("Apps"))
  local x = 4
  for _, chip in ipairs({
    "[1] New Session",
    "[2] Inbox (" .. tostring(#(data.inbox or {})) .. ")",
    "[3] Settings",
    "[4] Search",
  }) do
    col:print(x, 6, st.accent(chip))
    x = x + rex.text.width(chip) + 3
  end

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
    mid:list{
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
    mid:list{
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
  local top, body = frame:cut_top(2)
  top:row(1):print(2, 1, st.bold("⌕ Search Pi Roam"))
  ui.hline(top:row(2), 1, st.divider)

  local srow, rest = body:cut_top(2)
  srow:row(1):print(2, 1, st.accent("⌕ "))
  local _, sfield = srow:row(1):cut_left(3)
  sfield:field(block.cache.search_field, { focused = block.cache.composing, placeholder = "Search sessions, transcripts, and things… (Enter to search)" })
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
    mid:list{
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
    mid:list{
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
          local folder = block:input{ title = "Working folder", value = block.cache.start_folder or os.getenv("HOME") or "/" }
          if folder and folder ~= "" then
            block.cache.start_folder = folder
            local machines = hub.rail_data and hub.rail_data.machines or {}
            block.cache.start_machine = machines[1] and machines[1].machine or nil
            block:redraw()
          end
        end
      end,
      ["ctrl+k"] = function(block)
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
    },
    key = function(block, ev)
      local k = ev and ev.key or ""
      if block.cache.modal then
        handle_modal_key(block, ev)
        return
      end

      local mode = block.state.mode or "start"

      -- Global shortcuts inside Chat & Start
      if (mode == "chat" or mode == "start") and ev and ev.ctrl then
        if k == "p" then open_model_picker(block) return end
        if k == "n" and mode == "chat" then
          block.cache.modal = "add_pane"
          block.cache.modal_sel = 1
          block:redraw()
          return
        end
        if k == "t" and mode == "chat" then
          execute_add_pane(block, { id = "pi_term" })
          return
        end
        if k == "c" and mode == "chat" then
          bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
            set_toast(block, ok and "Stopped" or tostring(err), not ok)
          end)
          return
        end
        if k == "f" and mode == "chat" then
          block.state.when_busy = block.state.when_busy == "steer" and "followUp" or "steer"
          set_toast(block, "When busy: " .. block.state.when_busy)
          return
        end
        if k == "w" and mode == "start" then
          local folder = block:input{ title = "Working folder", value = block.cache.start_folder or os.getenv("HOME") or "/" }
          if folder and folder ~= "" then
            block.cache.start_folder = folder
            local machines = hub.rail_data and hub.rail_data.machines or {}
            block.cache.start_machine = machines[1] and machines[1].machine or nil
            block:redraw()
          end
          return
        end
        if k == "k" and mode == "start" then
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
            block.cache.start_project = projs[idx] -- nil wraps back to "without a project"
            block:redraw()
          end
          return
        end
      end

      -- Compose input routing for Chat & Start
      if (mode == "chat" or mode == "start") and block.cache.composing then
        if k == "escape" then
          if mode == "chat" and (block.cache.composer.text or "") == "" and block.cache.session_data and block.cache.session_data.live and block.cache.session_data.live.busy then
            bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") })
            set_toast(block, "Stopped")
            return
          end
          block.cache.composing = false
          block:redraw()
          return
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
        if k == "i" or k == "enter" then
          block.cache.composing = true
          block:redraw()
        elseif k == "+" then
          block.cache.modal = "add_pane"
          block.cache.modal_sel = 1
          block:redraw()
        elseif k == "m" then
          open_model_picker(block)
        elseif k == "w" then
          local loc = block.cache.session_data and block.cache.session_data.location or {}
          local machines = block.cache.session_data and block.cache.session_data.machines or {}
          local m_id = loc.machine or (machines[1] and machines[1].machine)
          if not m_id then set_toast(block, "No machine available", true) return end
          local folder = block:input{ title = "Move session working folder", value = loc.folder or os.getenv("HOME") or "/" }
          if folder and folder ~= "" then
            bridge.request("set_location", {
              session = block.state.session,
              conversation = tostring(block.state.conversation or "1"),
              location = { machine = m_id, folder = folder },
            }, function(ok, err)
              set_toast(block, ok and ("Folder → " .. ui.short_path(folder)) or tostring(err), not ok)
            end)
          end
        elseif k == "v" then
          block.state.detail_level = ((block.state.detail_level or 2) % 4) + 1
          block.cache.tv.text = format_chat_transcript(block.cache.session_data, block.state.detail_level, block.cache.last_width)
          set_toast(block, "Detail level: " .. DETAIL_NAMES[block.state.detail_level])
        elseif k == "x" then
          bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
            set_toast(block, ok and "Stopped" or tostring(err), not ok)
          end)
        elseif k == "c" then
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
        elseif k == "y" then
          block:copy(block.cache.tv.text or "")
          set_toast(block, "Copied transcript")
        else
          block.cache.tv:key(ev)
          block:redraw()
        end
        return
      end

      if mode == "start" then
        if k == "i" or k == "enter" then
          block.cache.composing = true
          block:redraw()
        elseif k == "m" then
          open_model_picker(block)
        end
        return
      end

      if mode == "home" then
        if k == "1" then navigate_to(block, { mode = "start" })
        elseif k == "2" then navigate_to(block, { mode = "inbox" })
        elseif k == "3" then navigate_to(block, { mode = "settings", workspace = "", title = "Global Settings" })
        elseif k == "4" then navigate_to(block, { mode = "search" }) end
        return
      end

      if mode == "settings" then
        local things = block.cache.settings_things or {}
        if k == "j" or k == "down" then
          block.cache.list_sel = math.min(#things, (block.cache.list_sel or 1) + 1)
          block:redraw()
        elseif k == "k" or k == "up" then
          block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1)
          block:redraw()
        elseif k == "enter" and things[block.cache.list_sel or 1] then
          local th = things[block.cache.list_sel or 1]
          navigate_to(block, { mode = "thing", workspace = block.state.workspace or "", thing = th.thing, kind = th.kind, title = th.name })
        elseif k == "H" and things[block.cache.list_sel or 1] then
          local th = things[block.cache.list_sel or 1]
          bridge.request("hide_thing", { workspace = block.state.workspace or "", thing = th.thing, hidden = not th.hidden }, function(ok, err)
            set_toast(block, ok and (th.hidden and "Enabled here" or "Disabled here") or tostring(err), not ok)
          end)
        elseif k == "a" then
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
        if k == "j" or k == "down" then block.cache.list_sel = math.min(#reqs, (block.cache.list_sel or 1) + 1); block:redraw()
        elseif k == "k" or k == "up" then block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1); block:redraw()
        elseif req and k == "a" then
          bridge.request("request_answer", { request = req.request, answer = true }, function(ok, err) set_toast(block, ok and "Approved" or tostring(err), not ok) end)
        elseif req and k == "x" then
          bridge.request("request_answer", { request = req.request, answer = false }, function(ok, err) set_toast(block, ok and "Declined" or tostring(err), not ok) end)
        elseif req and k == "r" then
          local txt = block:input{ title = "Reply to request" }
          if txt ~= nil then
            bridge.request("request_answer", { request = req.request, answer = txt }, function(ok, err) set_toast(block, ok and "Replied" or tostring(err), not ok) end)
          end
        end
        return
      end

      if mode == "search" then
        if block.cache.composing then
          if k == "escape" then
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
          if k == "i" or k == "/" then block.cache.composing = true; block:redraw()
          elseif k == "j" or k == "down" then block.cache.list_sel = math.min(#hits, (block.cache.list_sel or 1) + 1); block:redraw()
          elseif k == "k" or k == "up" then block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1); block:redraw()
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
          if k == "j" or k == "down" then block.cache.list_sel = math.min(#rows, (block.cache.list_sel or 1) + 1); block:redraw(); return
          elseif k == "k" or k == "up" then block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1); block:redraw(); return
          elseif k == "space" or k == " " or k == "enter" then
            local item = rows[block.cache.list_sel or 1]
            if item and item.mode == "bool_switch" then
              bridge.request("thing_set", { workspace = ws, thing = block.state.thing, kind = kind, patch = { [item.key] = not item.enabled } }, function(ok, err)
                set_toast(block, ok and (item.key .. " toggled") or tostring(err), not ok)
              end)
            elseif item and item.mode == "coding_tool" then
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
            return
          end
        end
        if (kind == "pi.markdown-documents.document" or kind == "pi.prompt.instructions") and (k == "a" or k == "e") then
          local append = (k == "a")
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
        if k == "y" then block:copy(block.cache.tv.text or ""); set_toast(block, "Copied")
        elseif k == "H" then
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
