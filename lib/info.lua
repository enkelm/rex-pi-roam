-- Pi Roam Session Info / Debug custom Lua block (com.enkelm.piroam.info)
-- Renders Overview (with worker process metrics), Trace, Usage, Data,
-- Prompt (system sections + offered/callable tools), Context (head, last request, messages),
-- and Tasks (live Durable task tree) for any Pi Roam session.

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local TABS = { "overview", "trace", "usage", "data", "prompt", "context", "tasks" }
local TAB_LABELS = {
  overview = "1:Overview",
  trace    = "2:Trace",
  usage    = "3:Usage",
  data     = "4:Data",
  prompt   = "5:Prompt",
  context  = "6:Context",
  tasks    = "7:Tasks",
}

local function format_bytes(b)
  b = tonumber(b) or 0
  if b <= 0 then return "0 B" end
  if b < 1024 then return tostring(math.floor(b)) .. " B" end
  if b < 1024 * 1024 then return string.format("%.1f KB", b / 1024) end
  if b < 1024 * 1024 * 1024 then return string.format("%.1f MB", b / (1024 * 1024)) end
  return string.format("%.2f GB", b / (1024 * 1024 * 1024))
end

local function format_task_state(node)
  if type(node) ~= "table" then return "unknown" end
  if node.blocked ~= nil and node.blocked ~= "" then
    return "blocked: " .. tostring(node.blocked)
  end
  local st = node.state
  if type(st) ~= "table" then return tostring(st or "unknown") end
  local status = tostring(st.status or "unknown")
  if status == "pending" or status == "running" then
    return status .. (st.phase and (" · " .. tostring(st.phase)) or "")
  elseif status == "waiting" then
    local on = {}
    for _, id in ipairs(st.on or {}) do on[#on + 1] = "#" .. tostring(id) end
    local wait_str = #on > 0 and ("waiting on " .. table.concat(on, ", ")) or "waiting"
    return wait_str .. (st.phase and (" · " .. tostring(st.phase)) or "")
  elseif status == "sleeping" then
    local until_s = st.until_ms or st["until"]
    local base = until_s and ("sleeping until " .. ui.format_clock(until_s)) or "sleeping"
    return base .. (st.phase and (" · " .. tostring(st.phase)) or "")
  elseif status == "completing" then
    return "completing" .. (st.outcome and (" · " .. tostring(st.outcome)) or "")
  end
  return status
end

local function build_task_tree_rows(tasks_graph)
  if type(tasks_graph) ~= "table" then return {} end
  local raw_map = tasks_graph.tasks
  if type(raw_map) ~= "table" then return {} end

  local nodes = {}
  local ids = {}
  for _, n in pairs(raw_map) do
    if type(n) == "table" and n.id ~= nil then
      nodes[#nodes + 1] = n
      ids[n.id] = true
    end
  end
  table.sort(nodes, function(a, b) return (tonumber(a.id) or 0) < (tonumber(b.id) or 0) end)

  local owned = {}
  local roots = {}
  for _, n in ipairs(nodes) do
    if n.owner == nil or not ids[n.owner] then
      roots[#roots + 1] = n
    else
      owned[n.owner] = owned[n.owner] or {}
      local list = owned[n.owner]
      list[#list + 1] = n
    end
  end

  local rows = {}
  local function visit(n, depth)
    rows[#rows + 1] = { node = n, depth = depth }
    for _, child in ipairs(owned[n.id] or {}) do
      visit(child, depth + 1)
    end
  end
  for _, r in ipairs(roots) do visit(r, 0) end
  return rows
end

local function debug_unavailable_text(dbg, loading, section_name)
  if loading then
    return "Loading " .. section_name .. " from session worker…"
  end
  local err = dbg and dbg.error
  local lines = {
    section_name .. " is not available right now.",
    "",
  }
  if err and err ~= "" then
    lines[#lines + 1] = "Details: " .. tostring(err)
    lines[#lines + 1] = ""
  end
  lines[#lines + 1] = "Tip: Enable the 'Session info' (pi.debug) plugin in /plugins and press r to refresh."
  return table.concat(lines, "\n")
end

local function render_tab_text(tab, data, dbg, dbg_loading)
  if not data and (tab == "overview" or tab == "trace" or tab == "usage" or tab == "data") then
    return "Loading session info…"
  end
  data = data or {}
  local f = data.figures or {}
  local m = data.model or {}
  local loc = data.location or {}

  if tab == "overview" then
    local lines = {
      "Session",
      "  Name:          " .. tostring(data.info and data.info.name or ""),
      "  Session ID:    " .. tostring(data.session or ""),
      "  Conversation:  #" .. tostring(data.conversation or "1"),
      "  Model:         " .. tostring(m.model or "(none)") .. (m.thinking and (" · " .. m.thinking) or ""),
      "  Provider:      " .. tostring(m.provider or "(none)"),
      "  Location:      " .. tostring(loc.folder or "(none)"),
    }
    local ov = dbg and dbg.overview
    if type(ov) == "table" and type(ov.process) == "table" then
      local p = ov.process
      local d = type(ov.durable) == "table" and ov.durable or {}
      lines[#lines + 1] = ""
      lines[#lines + 1] = "Worker Process"
      lines[#lines + 1] = "  PID:           " .. tostring(p.pid or "—") .. "  (" .. tostring(p.node or "") .. " " .. tostring(p.platform or "") .. "/" .. tostring(p.arch or "") .. ")"
      lines[#lines + 1] = "  RSS:           " .. format_bytes(p.rss)
      lines[#lines + 1] = "  Heap:          " .. format_bytes(p.heapUsed) .. " / " .. format_bytes(p.heapTotal)
      lines[#lines + 1] = "  Uptime:        " .. ui.format_elapsed(math.floor((tonumber(p.uptimeMs) or 0) / 1000))
      if d.scheduling then
        lines[#lines + 1] = "  Durable:       " .. tostring(d.scheduling)
          .. " · tasks=" .. tostring(d.tasks or 0)
          .. " · submissions=" .. tostring(d.submissions or 0)
          .. (d.active and " · active" or " · idle")
      end
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Conversations (" .. tostring(#(data.conversations or {})) .. ")"
    for _, c in ipairs(data.conversations or {}) do
      local rk = c.run and c.run.kind or "idle"
      lines[#lines + 1] = "  #" .. tostring(c.conversation) .. "  " .. tostring(c.name or "Main") .. "  [" .. rk .. "]  " .. tostring(c.model and c.model.model or "no model")
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Session Things (" .. tostring(#(data.things or {})) .. ")"
    for _, th in ipairs(data.things or {}) do
      lines[#lines + 1] = "  " .. ui.kind_badge(th.kind) .. "  " .. tostring(th.name) .. "  (" .. ui.short_kind(th.kind) .. ")"
    end
    return table.concat(lines, "\n")
  end

  if tab == "trace" then
    local entries = data.entries or {}
    local model_calls, tool_calls, errors = 0, 0, 0
    local lines = {}
    for _, e in ipairs(entries) do
      if e.role == "assistant" then
        model_calls = model_calls + 1
        if e.errorMessage and e.errorMessage ~= "" then errors = errors + 1 end
        local tc = #(e.toolCalls or {})
        tool_calls = tool_calls + tc
        lines[#lines + 1] = string.format("#%-4s  MODEL  %-20s  stop=%-8s  tools=%d  %dms",
          tostring(e.id or ""), tostring(e.model or ""), tostring(e.stopReason or ""), tc, tonumber(e.durationMs or 0))
      elseif e.role == "tool" then
        if e.isError then errors = errors + 1 end
        lines[#lines + 1] = string.format("#%-4s  TOOL   %-20s  %s  %dms",
          tostring(e.id or ""), tostring(e.toolName or ""), e.isError and "ERROR" or "OK", tonumber(e.durationMs or 0))
      elseif e.role == "marker" then
        lines[#lines + 1] = string.format("#%-4s  MARK   %s", tostring(e.id or ""), tostring(e.label or ""))
      end
    end
    local hdr = string.format("Model calls: %d   Tool calls: %d   Errors: %d   Cache hit: %s",
      model_calls, tool_calls, errors, f.cacheHitPct ~= nil and (tostring(f.cacheHitPct) .. "%") or "—")
    table.insert(lines, 1, "")
    table.insert(lines, 1, hdr)
    return table.concat(lines, "\n")
  end

  if tab == "usage" then
    local pct = (f.contextWindow and f.contextWindow > 0)
      and string.format("%.1f%%", ((f.contextUsed or 0) / f.contextWindow) * 100)
      or "—"
    return table.concat({
      "Context",
      "  Used:          " .. ui.format_tokens(f.contextUsed) .. " / " .. (f.contextWindow and f.contextWindow > 0 and ui.format_tokens(f.contextWindow) or "—") .. " (" .. pct .. ")",
      "  Cache hit:     " .. (f.cacheHitPct ~= nil and (tostring(f.cacheHitPct) .. "%") or "—"),
      "",
      "Totals (this conversation)",
      "  Input tokens:  " .. ui.format_tokens(f.totalInput),
      "  Output tokens: " .. ui.format_tokens(f.totalOutput),
      "  Cache read:    " .. ui.format_tokens(f.totalCacheRead),
      "  Cache write:   " .. ui.format_tokens(f.totalCacheWrite),
      "  Total cost:    " .. ui.format_cost(f.totalCost),
    }, "\n")
  end

  if tab == "data" then
    local docs = (dbg and dbg.conversation and dbg.conversation.docs) or data.rawDocs or {}
    return ui.pretty_json(docs)
  end

  if tab == "prompt" then
    local conv = dbg and dbg.conversation
    if type(conv) ~= "table" then
      return debug_unavailable_text(dbg, dbg_loading, "Prompt inspection")
    end
    local agent = type(conv.agent) == "table" and conv.agent or {}
    local pr = type(conv.prompt) == "table" and conv.prompt or {}
    local lines = {}

    local offered = agent.tools or {}
    local callable = agent.callable or {}
    lines[#lines + 1] = "Offered Tools (" .. tostring(#offered) .. ")"
    if #offered == 0 then
      lines[#lines + 1] = "  (none)"
    else
      lines[#lines + 1] = "  " .. table.concat(offered, ", ")
    end
    lines[#lines + 1] = ""

    lines[#lines + 1] = "Callable Tools (" .. tostring(#callable) .. ")"
    if #callable == 0 then
      lines[#lines + 1] = "  (none)"
    else
      lines[#lines + 1] = "  " .. table.concat(callable, ", ")
    end
    lines[#lines + 1] = ""

    local sections = pr.sections or {}
    lines[#lines + 1] = "Active System Prompt Sections (" .. tostring(#sections) .. ")"
    if pr.content and pr.content ~= "" then
      lines[#lines + 1] = "  [base] (" .. tostring(#pr.content) .. " chars)"
      lines[#lines + 1] = "    " .. tostring(pr.content):gsub("\n", "\n    ")
      lines[#lines + 1] = ""
    end
    if #sections == 0 then
      lines[#lines + 1] = "  (no system prompt sections recorded yet)"
    else
      for idx, sec in ipairs(sections) do
        local skey = tostring(sec.key or ("section_" .. tostring(idx)))
        local stxt = tostring(sec.text or "")
        lines[#lines + 1] = string.format("── %d. %s (%d chars) ──", idx, skey, #stxt)
        if stxt ~= "" then
          lines[#lines + 1] = stxt
        else
          lines[#lines + 1] = "  (empty)"
        end
        lines[#lines + 1] = ""
      end
    end
    return table.concat(lines, "\n")
  end

  if tab == "context" then
    local conv = dbg and dbg.conversation
    if type(conv) ~= "table" or type(conv.context) ~= "table" then
      return debug_unavailable_text(dbg, dbg_loading, "Context inspection")
    end
    local ctx = conv.context
    local msgs = ctx.messages or {}
    local lines = {
      "Active Context",
      "  Head marker:   " .. (ctx.head ~= nil and ("#" .. tostring(ctx.head)) or "(none — from start)"),
      "  Entries:       " .. tostring(#(ctx.entries or {})),
      "  Messages:      " .. tostring(#msgs),
    }

    local lr = ctx.lastRequest
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Last Request Tokens"
    if type(lr) == "table" then
      lines[#lines + 1] = "  Model:         " .. tostring(lr.model or "—") .. (lr.at and ("  at " .. ui.format_clock(lr.at)) or "")
      lines[#lines + 1] = "  Input:         " .. ui.format_tokens(lr.input)
      lines[#lines + 1] = "  Cache read:    " .. ui.format_tokens(lr.cacheRead)
      lines[#lines + 1] = "  Cache write:   " .. ui.format_tokens(lr.cacheWrite)
      lines[#lines + 1] = "  Output:        " .. ui.format_tokens(lr.output)
    else
      lines[#lines + 1] = "  (no model request recorded yet)"
    end

    -- Role breakdown summary
    local role_order = { "system", "user", "assistant", "toolResult" }
    local role_counts = {}
    local role_chars = {}
    local total_chars = 0
    for _, msg in ipairs(msgs) do
      local r = tostring(msg.role or "other")
      local c = tonumber(msg.chars) or 0
      role_counts[r] = (role_counts[r] or 0) + 1
      role_chars[r] = (role_chars[r] or 0) + c
      total_chars = total_chars + c
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Role Breakdown (total " .. tostring(total_chars) .. " chars)"
    for _, r in ipairs(role_order) do
      if role_counts[r] then
        local pct = total_chars > 0 and string.format("%.1f%%", (role_chars[r] / total_chars) * 100) or "0.0%"
        lines[#lines + 1] = string.format("  %-12s  %3d msg%s   %8d chars  (%s)",
          r, role_counts[r], role_counts[r] == 1 and " " or "s", role_chars[r], pct)
      end
    end

    lines[#lines + 1] = ""
    lines[#lines + 1] = "Messages (" .. tostring(#msgs) .. ")"
    for idx, msg in ipairs(msgs) do
      local tool_part = msg.tool and ("  [" .. tostring(msg.tool) .. "]") or ""
      local img_part = (tonumber(msg.images) or 0) > 0 and ("  " .. tostring(msg.images) .. " img") or ""
      lines[#lines + 1] = string.format("  %3d.  %-11s  %7d chars%s%s",
        idx, tostring(msg.role or ""), tonumber(msg.chars) or 0, tool_part, img_part)
    end
    return table.concat(lines, "\n")
  end

  if tab == "tasks" then
    if not dbg or (dbg.tasks == nil and dbg.overview == nil) then
      return debug_unavailable_text(dbg, dbg_loading, "Live Durable tasks")
    end
    local rows = build_task_tree_rows(dbg.tasks)
    local lines = {
      "Live Durable Tasks (" .. tostring(#rows) .. ")",
      "",
    }
    if #rows == 0 then
      lines[#lines + 1] = "  (no live tasks running or queued)"
    else
      for _, r in ipairs(rows) do
        local n = r.node
        local indent = string.rep("  ", r.depth)
        local flags = {}
        if n.background then flags[#flags + 1] = "background" end
        if n.abortRequested then flags[#flags + 1] = "aborting" end
        if n.blocked ~= nil and n.blocked ~= "" then flags[#flags + 1] = "BLOCKED" end
        local flag_str = #flags > 0 and ("  [" .. table.concat(flags, ", ") .. "]") or ""
        local conv_str = n.conversationId ~= nil and ("  conv=#" .. tostring(n.conversationId)) or ""
        lines[#lines + 1] = string.format("  %s#%-3s %-22s  %s%s%s",
          indent, tostring(n.id), tostring(n.kind or "task"), format_task_state(n), flag_str, conv_str)
      end
    end
    return table.concat(lines, "\n")
  end

  return ui.pretty_json(data.rawDocs or {})
end

local function refresh_debug(block)
  if not block.state.session or block.state.session == "" then return end
  if block.cache.dbg_loading then return end
  block.cache.dbg_loading = true
  block.cache.tv.text = render_tab_text(block.state.tab, block.cache.data, block.cache.debug_data, true)
  block:redraw()
  bridge.request("session_debug", {
    session = block.state.session,
    conversation = tostring(block.state.conversation or "1"),
  }, function(ok, res)
    block.cache.dbg_loading = false
    if ok and type(res) == "table" then
      block.cache.debug_data = res
    else
      block.cache.debug_data = { error = tostring(res) }
    end
    block.cache.tv.text = render_tab_text(block.state.tab, block.cache.data, block.cache.debug_data, false)
    block:redraw()
  end)
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.info",
    title = "Pi Roam Session Info",
    description = "Inspect session overview, model/tool trace, token & cost usage, Durable documents, prompt, context, and live tasks.",
    options = {
      type = "object",
      properties = {
        session = { type = "string" },
        conversation = { type = "string" },
      },
    },
    create = function(block)
      block.state.session = block.state.session or (block.options and block.options.session) or ""
      block.state.conversation = block.state.conversation or (block.options and block.options.conversation) or "1"
      block.state.tab = block.state.tab or "overview"
      block.cache.focused = true
      block.cache.tv = rex.tui.text_view()
      block.cache.tv.wrap = true
      block.cache.tv.text = "Loading session info…"
      block:set_title("Session Info")

      if block.state.session ~= "" then
        bridge.subscribe("info:" .. block.id, "session", {
          session = block.state.session,
          conversation = tostring(block.state.conversation),
        }, function(_, data)
          block.cache.data = data
          block.cache.tv.text = render_tab_text(block.state.tab, data, block.cache.debug_data, block.cache.dbg_loading)
          block:redraw()
        end)
        refresh_debug(block)
      end
    end,
    close = function(block)
      bridge.unsubscribe("info:" .. block.id)
    end,
    on = {
      focus = ui.handle_focus,
    },
    keys = {
      ["ctrl+b"] = function() hub.focus_rail() end,
    },
    key = function(block, ev)
      local k, ch = ui.key_match(ev)
      if k == "ctrl+b" or (ev and ev.ctrl and k == "b") then
        hub.focus_rail()
        return
      end
      local num = tonumber(ch)
      if num and num >= 1 and num <= #TABS then
        block.state.tab = TABS[num] or "overview"
        block.cache.tv.text = render_tab_text(block.state.tab, block.cache.data, block.cache.debug_data, block.cache.dbg_loading)
        block:redraw()
      elseif k == "tab" then
        local idx = 1
        for i, t in ipairs(TABS) do if t == block.state.tab then idx = i break end end
        block.state.tab = TABS[(idx % #TABS) + 1]
        block.cache.tv.text = render_tab_text(block.state.tab, block.cache.data, block.cache.debug_data, block.cache.dbg_loading)
        block:redraw()
      elseif ch == "r" then
        refresh_debug(block)
      elseif ch == "y" then
        block:copy(block.cache.tv.text or "")
      elseif ch == "q" or ui.is_esc(ev) then
        block:close()
      else
        block.cache.tv:key(ev)
        block:redraw()
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local is_focused = (block.cache.focused ~= false)
      local top, body = frame:cut_top(2)
      local spans = {}
      for i, t in ipairs(TABS) do
        if i > 1 then spans[#spans + 1] = { text = "  ", style = st.plain } end
        local lbl = TAB_LABELS[t]
        spans[#spans + 1] = {
          text = lbl,
          style = (block.state.tab == t) and st.tab_active or st.tab_dim,
        }
      end
      ui.print_spans(top:row(1), 2, 1, spans, frame.width - 1)
      ui.hline(top:row(2), 1, is_focused and st.border_focus or st.divider)

      local mid, hints_row = body:cut_bottom(1)
      mid:text_view(block.cache.tv)
      hints_row:hints{
        { key = "1-7/Tab", label = "section" },
        { key = "r", label = "refresh" },
        { key = "j/k", label = "scroll" },
        { key = "y", label = "copy" },
        { key = "q", label = "close" },
      }
    end,
  }
end

return M
