-- Native Rex floating window block (`com.enkelm.piroam.modal`).
-- Renders Pi Roam pickers & popups cleanly in native Rex floating layers (`rex.session.new_layer`)
-- over Chat & Rail instead of overtaking the entire pane:
--   model | add_pane | search | figures | subagents | inbox

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local THINKING_LEVELS = { "off", "minimal", "low", "medium", "high", "xhigh", "max" }

M.BOUNDS = {
  model     = { 0.20, 0.14, 0.60, 0.68 },
  add_pane  = { 0.25, 0.20, 0.50, 0.54 },
  search    = { 0.17, 0.12, 0.66, 0.70 },
  figures   = { 0.26, 0.22, 0.48, 0.50 },
  subagents = { 0.24, 0.22, 0.52, 0.50 },
  inbox     = { 0.19, 0.14, 0.62, 0.66 },
}

M.LABELS = {
  model     = "Choose Model",
  add_pane  = "+ Add Pane",
  search    = "Search Pi Roam",
  figures   = "Context & Cost",
  subagents = "Subagents",
  inbox     = "Inbox",
}

local function set_toast(block, msg, is_err)
  block.cache.toast = msg
  block.cache.toast_err = is_err == true
  block.cache.toast_gen = (block.cache.toast_gen or 0) + 1
  local gen = block.cache.toast_gen
  block:redraw()
  block:after(3.5, function()
    if block.cache.toast_gen == gen then
      block.cache.toast = nil
      block:redraw()
    end
  end)
end

local function close_self(block)
  hub.close_float(block.id)
end

local function source_main(block)
  return hub.get_main(block.cache.source_block_id)
end

local function source_session_data(block)
  local m = source_main(block)
  if m and m.actions and m.actions.get_session_data then
    return m.actions.get_session_data()
  end
  return nil
end

local function source_state(block)
  local m = source_main(block)
  if m and m.actions and m.actions.get_state then
    return m.actions.get_state()
  end
  return {}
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
      if not hay:find(tok, 1, true) then ok = false break end
    end
    if ok then out[#out + 1] = m end
  end
  return out
end

local function build_add_pane_items(block)
  local data = source_session_data(block) or {}
  local st = ui.styles
  local items = {
    { id = "files",       num = "1", num_st = st.ok_bold,     label = "Files",                   desc = "Native Rex File Browser at session folder" },
    { id = "pi_term",     num = "2", num_st = st.accent,      label = "Terminal (Pi Roam PTY)",  desc = "Real Rex terminal attached to Pi Roam session" },
    { id = "local_shell", num = "3", num_st = st.project,     label = "Local Shell",             desc = "Real Rex shell in session working folder" },
    { id = "changes",     num = "4", num_st = st.warn_bold,   label = "Changes (Git)",           desc = "VCS diffs & review comments" },
    { id = "info",        num = "5", num_st = st.thing,       label = "Session Info",            desc = "Overview, trace, usage & Durable docs" },
    { id = "new_doc",     num = "6", num_st = st.cyan,        label = "New Markdown Document",   desc = "Create a document Thing in this session" },
  }
  for _, t in ipairs(data.terminals or {}) do
    items[#items + 1] = {
      id = "attach_term",
      terminal = t.terminal,
      num = "›",
      num_st = st.cyan,
      label = "Attach Terminal #" .. tostring(t.number or "?") .. (t.name ~= "" and (" · " .. t.name) or ""),
      desc = t.location and ui.short_path(t.location.folder) or "",
    }
  end
  for _, th in ipairs(data.things or {}) do
    if ui.is_content_kind(th.kind) and not th.hidden then
      items[#items + 1] = {
        id = "open_thing",
        thing = th,
        num = "≡",
        num_st = ui.kind_style(th.kind),
        label = "Thing: " .. (th.name or "(doc)"),
        desc = ui.short_kind(th.kind),
      }
    end
  end
  return items
end

local function build_subagent_items(block)
  local data = source_session_data(block) or {}
  local sstate = source_state(block)
  local cur_conv = tostring(sstate.conversation or "1")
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
      current = cur_conv == key,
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

-- Build combined ⌘K search hits: instant local Workspaces/Sessions/Things + remote transcript hits.
local function build_search_items(block)
  local q = (block.cache.search_field and block.cache.search_field.text or ""):lower():match("^%s*(.-)%s*$")
  local tokens = {}
  for tok in q:gmatch("%S+") do tokens[#tokens + 1] = tok end

  local function matches(text)
    if #tokens == 0 then return true end
    local hay = (text or ""):lower()
    for _, tok in ipairs(tokens) do
      if not hay:find(tok, 1, true) then return false end
    end
    return true
  end

  local items = {}
  local seen_sess = {}
  local data = hub.rail_data or {}

  -- 1. Pinned sessions
  for _, p in ipairs(data.pinned or {}) do
    local sid = p.row or p.workspace
    if sid and not seen_sess[sid] and matches(p.name) then
      seen_sess[sid] = true
      items[#items + 1] = {
        kind = "session",
        badge = "★CHAT",
        badge_st = ui.styles.warn,
        title = p.name or "(unnamed)",
        detail = "Pinned session",
        when = ui.time_ago((p.presence and p.presence.touchedAt) or p.touchedAt),
        session = sid,
      }
    end
  end

  -- 2. All loaded workspaces/sessions/things
  local workspaces = data.workspaces or {}
  local sessions = {}
  local projects = {}
  local things = {}

  for ws_key, ws in pairs(workspaces) do
    local concrete = (ws.info and ws.info.workspace) or ws_key
    for _, ch in ipairs(ws.children or {}) do
      if ch.leaf == true or ch.kind == "pi.sessions.session" then
        if ch.workspace and not seen_sess[ch.workspace] and matches(ch.name) then
          seen_sess[ch.workspace] = true
          sessions[#sessions + 1] = ch
        end
      else
        if matches(ch.name) then
          projects[#projects + 1] = ch
        end
      end
    end
    if #tokens > 0 then
      for _, th in ipairs(ws.things or {}) do
        if matches((th.name or "") .. " " .. ui.short_kind(th.kind)) then
          things[#things + 1] = { th = th, ws = concrete }
        end
      end
    end
  end

  table.sort(sessions, function(a, b)
    local ta = (a.presence and a.presence.touchedAt) or 0
    local tb = (b.presence and b.presence.touchedAt) or 0
    return ta > tb
  end)

  local max_local_sess = (#tokens == 0) and 12 or 20
  for idx, s in ipairs(sessions) do
    if idx > max_local_sess then break end
    items[#items + 1] = {
      kind = "session",
      badge = "CHAT",
      badge_st = ui.styles.cyan,
      title = s.name or "(unnamed)",
      detail = "Session",
      when = ui.time_ago(s.presence and s.presence.touchedAt),
      session = s.workspace,
    }
  end

  for _, pr in ipairs(projects) do
    items[#items + 1] = {
      kind = "project",
      badge = "PROJ",
      badge_st = ui.styles.project,
      title = pr.name or "(project)",
      detail = "Project settings",
      when = "",
      workspace = pr.workspace,
    }
  end

  for idx, entry in ipairs(things) do
    if idx > 15 then break end
    local th = entry.th
    items[#items + 1] = {
      kind = "thing",
      badge = ui.kind_badge(th.kind),
      badge_st = ui.kind_style(th.kind),
      title = th.name or "(thing)",
      detail = ui.short_kind(th.kind),
      when = "",
      workspace = entry.ws,
      thing = th.thing,
      thing_kind = th.kind,
    }
  end

  -- 3. Remote transcript hits (SessionSearch)
  if q ~= "" then
    for _, h in ipairs(block.cache.remote_hits or {}) do
      local title = (h.place and h.place.title) or h.session or "Session"
      local snip = (h.snippet or ""):gsub("%s+", " ")
      items[#items + 1] = {
        kind = "transcript",
        badge = "MSG",
        badge_st = ui.styles.warn_bold,
        title = title,
        detail = snip,
        when = ui.time_ago(h.messageAt),
        session = h.session,
        conversation = tostring(h.conversation or "1"),
      }
    end
  end

  return items
end

local function trigger_remote_search(block, immediate)
  local q = (block.cache.search_field and block.cache.search_field.text or ""):match("^%s*(.-)%s*$")
  block.cache.search_gen = (block.cache.search_gen or 0) + 1
  local gen = block.cache.search_gen
  if q == "" then
    block.cache.remote_hits = {}
    block.cache.searching_remote = false
    block:redraw()
    return
  end

  local function run()
    if block.cache.search_gen ~= gen then return end
    block.cache.searching_remote = true
    block:redraw()
    bridge.request("search_sessions", { query = q, limit = 25 }, function(ok, res)
      if block.cache.search_gen ~= gen then return end
      block.cache.searching_remote = false
      if ok and res and type(res.hits) == "table" then
        block.cache.remote_hits = res.hits
      end
      block:redraw()
    end)
  end

  if immediate then
    run()
  else
    block:after(0.25, run)
  end
end

local function execute_search_item(block, it)
  if not it then return end
  local anchor = block.cache.source_block_id or block.id
  close_self(block)
  hub.defer_on_workspace(function()
    if it.kind == "session" or it.kind == "transcript" then
      hub.navigate(anchor, {
        mode = "chat",
        session = it.session,
        conversation = it.conversation or "1",
        title = it.title,
      })
    elseif it.kind == "project" then
      hub.navigate(anchor, {
        mode = "settings",
        workspace = it.workspace,
        title = (it.title or "Project") .. " Settings",
      })
    elseif it.kind == "thing" then
      hub.navigate(anchor, {
        mode = "thing",
        workspace = it.workspace or "",
        thing = it.thing,
        kind = it.thing_kind,
        title = it.title,
      })
    end
  end)
end

local function execute_model_choice(block, m)
  if not m then return end
  local choice = {
    provider = m.provider,
    model = m.model,
    name = m.name,
    thinking = m.reasoning and (block.cache.thinking or "medium") or "off",
  }
  local main_entry = source_main(block)
  close_self(block)
  if main_entry and main_entry.actions and main_entry.actions.apply_model then
    hub.defer_on_workspace(function()
      main_entry.actions.apply_model(choice)
    end)
  end
end

local function execute_add_pane_choice(block, item)
  if not item then return end
  local main_entry = source_main(block)
  close_self(block)
  if main_entry and main_entry.actions and main_entry.actions.execute_add_pane then
    hub.defer_on_workspace(function()
      main_entry.actions.execute_add_pane(item)
    end)
  end
end

local function execute_subagent_choice(block, item, open_split)
  if not item then return end
  local main_entry = source_main(block)
  close_self(block)
  if main_entry and main_entry.actions and main_entry.actions.switch_conversation then
    hub.defer_on_workspace(function()
      main_entry.actions.switch_conversation(item.conversation, item.name, open_split == true)
    end)
  end
end

local function init_model_modal(block)
  local sdata = source_session_data(block)
  local sstate = source_state(block)
  local provider_models = (sdata and sdata.models) or (hub.rail_data and hub.rail_data.models) or {}
  local flat = flatten_models(provider_models)
  block.cache.models = flat
  block.cache.sel = 1
  local cur_m = (sdata and sdata.model) or sstate.start_model
  block.cache.thinking = (cur_m and cur_m.thinking) or sstate.start_thinking or "medium"

  local function select_current(list)
    if not cur_m then return end
    for i, m in ipairs(list) do
      if m.provider == cur_m.provider and m.model == cur_m.model then
        block.cache.sel = i
        return
      end
    end
  end

  if #flat > 0 then
    select_current(flat)
  else
    block.cache.loading = true
    local ws = (sstate.session and sstate.session ~= "" and sstate.session)
      or (hub.rail_data and hub.rail_data.workspaces and hub.rail_data.workspaces[""] and hub.rail_data.workspaces[""].info and hub.rail_data.workspaces[""].info.workspace)
      or ""
    bridge.request("list_models", { workspace = ws, agents = (sstate.session and sstate.session ~= "") and "own" or "new" }, function(ok, res)
      block.cache.loading = false
      if ok and res and res.models then
        block.cache.models = flatten_models(res.models)
        select_current(block.cache.models)
      else
        set_toast(block, "No models available — add a provider in Settings", true)
      end
      block:redraw()
    end)
  end
end

local function cycle_thinking(block)
  local cur = block.cache.thinking or "medium"
  local idx = 4
  for i, lvl in ipairs(THINKING_LEVELS) do
    if lvl == cur then idx = (i % #THINKING_LEVELS) + 1 break end
  end
  block.cache.thinking = THINKING_LEVELS[idx]
  block:redraw()
end

local function move_sel(block, delta)
  local kind = block.cache.kind
  local count = 0
  if kind == "model" then
    count = #filter_models(block.cache.models, block.cache.search_field.text)
  elseif kind == "add_pane" then
    count = #build_add_pane_items(block)
  elseif kind == "search" then
    count = #build_search_items(block)
  elseif kind == "subagents" then
    count = #build_subagent_items(block)
  elseif kind == "inbox" then
    local reqs = (hub.rail_data and hub.rail_data.inbox) or bridge.inbox or {}
    count = #reqs
  end
  if count <= 0 then return end
  block.cache.sel = math.max(1, math.min(count, (block.cache.sel or 1) + delta))
  block:redraw()
end

local function draw_model(block, frame)
  local st = ui.styles
  local sdata = source_session_data(block)
  local cur_m = (sdata and sdata.model) or source_state(block).start_model

  local top, rest = frame:cut_top(2)
  top:row(1):print(2, 1, st.accent("◈ Choose Model"))
  local think_lbl = "Thinking: " .. tostring(block.cache.thinking or "medium") .. " (Tab) "
  top:row(1):print_right(1, st.model_think(think_lbl))
  local tw = rex.text.width(think_lbl)
  block.cache.thinking_hit = { y = 1, x1 = math.max(1, frame.width - tw + 1), x2 = frame.width }
  ui.hline(top:row(2), 1, st.border_focus)

  local srow, after_s = rest:cut_top(2)
  srow:row(1):print(2, 1, st.accent("⌕ "))
  local _, sfield = srow:row(1):cut_left(3)
  sfield:field(block.cache.search_field, {
    focused = true,
    placeholder = "Filter models (sonnet, opus, gpt, gemini…)",
  })
  ui.hline(srow:row(2), 1, st.divider)

  local mid, foot = after_s:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  local filtered = filter_models(block.cache.models, block.cache.search_field.text)
  block.cache.filtered_models = filtered
  if (block.cache.sel or 1) > #filtered then
    block.cache.sel = math.max(1, #filtered)
  end

  if block.cache.loading then
    mid:print(2, 2, st.warn("⠋ Loading models…"))
    block.cache.list = nil
  elseif #filtered == 0 then
    mid:print(2, 2, st.dim("No matching models."))
    block.cache.list = nil
  else
    local litems = {}
    for _, m in ipairs(filtered) do
      local is_cur = cur_m and cur_m.provider == m.provider and cur_m.model == m.model
      local ctx_str = m.contextWindow > 0 and ui.format_tokens(m.contextWindow) or "—"
      local name_txt = (is_cur and "● " or "  ") .. m.name
      litems[#litems + 1] = {
        is_cur and st.session_active(name_txt) or st.plain(name_txt),
        st.dim(m.provider_name),
        st.link(ctx_str),
        m.reasoning and st.model_think("think") or st.dim("—"),
      }
    end
    block.cache.list = mid:list{
      items = litems,
      columns = {
        { title = "Model", width = "auto" },
        { title = "Provider", width = 18 },
        { title = "Ctx", width = 7 },
        { title = "Mode", width = 6 },
      },
      selected = block.cache.sel or 1,
    }
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  foot:hints{
    { key = "Type", label = "filter" },
    { key = "↑↓/^J^K", label = "move" },
    { key = "Tab", label = "thinking" },
    { key = "↵", label = "apply" },
    { key = "Esc", label = "close" },
  }
end

local function draw_add_pane(block, frame)
  local st = ui.styles
  local top, rest = frame:cut_top(2)
  top:row(1):print(2, 1, st.plus_action("+ Add Pane to Session"))
  top:row(1):print_right(1, st.dim("1-6 or ↵ · Esc "))
  ui.hline(top:row(2), 1, st.border_focus)

  local mid, foot = rest:cut_bottom(1)
  local items = build_add_pane_items(block)
  block.cache.items = items
  if (block.cache.sel or 1) > #items then
    block.cache.sel = math.max(1, #items)
  end

  local litems = {}
  for _, it in ipairs(items) do
    litems[#litems + 1] = {
      (it.num_st or st.bold)(" " .. tostring(it.num or "·")),
      st.bold(it.label),
      st.dim(it.desc),
    }
  end
  block.cache.list = mid:list{
    items = litems,
    columns = {
      { width = 3 },
      { width = 26 },
      { width = "auto" },
    },
    selected = block.cache.sel or 1,
  }
  foot:hints{
    { key = "1-6", label = "quick open" },
    { key = "j/k", label = "move" },
    { key = "↵", label = "open split" },
    { key = "Esc", label = "close" },
  }
end

local function draw_search(block, frame)
  local st = ui.styles
  local top, rest = frame:cut_top(2)
  top:row(1):print(2, 1, st.search_action("⌕ Global Search"))
  if block.cache.searching_remote then
    top:row(1):print_right(1, st.warn("Searching transcripts… "))
  else
    top:row(1):print_right(1, st.dim("Sessions · Things · Transcripts "))
  end
  ui.hline(top:row(2), 1, st.border_focus)

  local srow, after_s = rest:cut_top(2)
  srow:row(1):print(2, 1, st.accent("⌕ "))
  local _, sfield = srow:row(1):cut_left(3)
  sfield:field(block.cache.search_field, {
    focused = true,
    placeholder = "Jump to session, project, thing, or message…",
  })
  ui.hline(srow:row(2), 1, st.divider)

  local mid, foot = after_s:cut_bottom(1)
  local items = build_search_items(block)
  block.cache.items = items
  if (block.cache.sel or 1) > #items then
    block.cache.sel = math.max(1, #items)
  end

  if #items == 0 then
    mid:print(2, 2, st.dim("No matches yet — press Enter to search transcripts."))
    block.cache.list = nil
  else
    local litems = {}
    for _, it in ipairs(items) do
      litems[#litems + 1] = {
        (it.badge_st or st.cyan)(it.badge),
        st.bold(it.title),
        st.dim(it.detail or ""),
        st.dim(it.when or ""),
      }
    end
    block.cache.list = mid:list{
      items = litems,
      columns = {
        { width = 6 },
        { title = "Name", width = 24 },
        { title = "Detail / Match", width = "auto" },
        { width = 6 },
      },
      selected = block.cache.sel or 1,
    }
  end

  foot:hints{
    { key = "Type", label = "filter" },
    { key = "↑↓/^J^K", label = "move" },
    { key = "↵", label = "jump" },
    { key = "Esc", label = "close" },
  }
end

local function draw_figures(block, frame)
  local st = ui.styles
  local data = source_session_data(block) or {}
  local f = data.figures or {}
  local m = data.model or {}
  local used = tonumber(f.contextUsed) or 0
  local win = tonumber(f.contextWindow) or 0
  local free = win > 0 and math.max(0, win - used) or 0
  local pct = win > 0 and math.floor(((used / win) * 100) + 0.5) or 0
  local bar_w = math.max(12, math.min(28, frame.width - 20))
  local bar, bar_st = ui.meter(used, win, bar_w)

  local top, rest = frame:cut_top(2)
  top:row(1):print(2, 1, st.ok_bold("$ Context, Cache & Cost"))
  top:row(1):print_right(1, st.dim("Esc to close "))
  ui.hline(top:row(2), 1, st.border_focus)

  local mid, foot = rest:cut_bottom(1)
  local function print_pairs(y_row, pairs_list)
    local x = 4
    for _, p in ipairs(pairs_list) do
      local lbl, val, vst = p[1], tostring(p[2] or ""), p[3] or st.plain
      mid:print(x, y_row, st.dim(lbl))
      x = x + rex.text.width(lbl)
      mid:print(x, y_row, vst(val))
      x = x + rex.text.width(val) + 3
    end
  end

  local y = 2
  mid:print(2, y, st.h3("Context Window"))
  y = y + 1
  mid:print(4, y, bar_st(bar))
  mid:print(4 + bar_w + 2, y, bar_st(win > 0 and (tostring(pct) .. "% used") or "—"))
  y = y + 1
  print_pairs(y, {
    { "Used: ", ui.format_tokens(used), st.plain },
    { "Free: ", win > 0 and ui.format_tokens(free) or "—", st.ok },
    { "Window: ", win > 0 and ui.format_tokens(win) or "—", st.link },
  })
  y = y + 2

  mid:print(2, y, st.h3("Prompt Cache"))
  y = y + 1
  local ch_pct = tonumber(f.cacheHitPct)
  local ch_str = ch_pct ~= nil and (tostring(ch_pct) .. "%") or "—"
  if ch_pct ~= nil then
    local ch_filled = math.floor(math.max(0, math.min(1, ch_pct / 100)) * bar_w + 0.5)
    local ch_bar = string.rep("━", ch_filled) .. string.rep("─", bar_w - ch_filled)
    mid:print(4, y, st.cache_hit(ch_bar))
    mid:print(4 + bar_w + 2, y, st.cache_hit(ch_str .. " hit"))
    y = y + 1
  else
    print_pairs(y, { { "Cache hit: ", "—", st.dim } })
    y = y + 1
  end
  print_pairs(y, {
    { "Read: ", ui.format_tokens(f.totalCacheRead), st.cache_hit },
    { "Write: ", ui.format_tokens(f.totalCacheWrite), st.plain },
  })
  y = y + 2

  mid:print(2, y, st.h3("Tokens (Session Total)"))
  y = y + 1
  local tot_tok = (tonumber(f.totalInput) or 0) + (tonumber(f.totalOutput) or 0)
    + (tonumber(f.totalCacheRead) or 0) + (tonumber(f.totalCacheWrite) or 0)
  print_pairs(y, {
    { "In: ", ui.format_tokens(f.totalInput), st.plain },
    { "Out: ", ui.format_tokens(f.totalOutput), st.plain },
    { "Total: ", ui.format_tokens(tot_tok), st.bold },
  })
  y = y + 2

  mid:print(2, y, st.h3("Cost & Model"))
  y = y + 1
  print_pairs(y, {
    { "Cost: ", ui.format_cost(f.totalCost), st.ok_bold },
  })
  y = y + 1
  local spans = {
    { text = "Model: ", style = st.dim },
    { text = tostring(m.model or "(none)"), style = m.model and st.model_name or st.dim },
  }
  if m.thinking and m.thinking ~= "off" then
    spans[#spans + 1] = { text = " · ", style = st.dim }
    spans[#spans + 1] = { text = tostring(m.thinking), style = st.model_think }
  end
  ui.print_spans(mid, 4, y, spans)

  foot:hints{
    { key = "Esc/q/$", label = "close" },
  }
end

local function draw_subagents(block, frame)
  local st = ui.styles
  local top, rest = frame:cut_top(2)
  top:row(1):print(2, 1, st.accent("▸ Conversations & Subagents"))
  top:row(1):print_right(1, st.dim("Esc to close "))
  ui.hline(top:row(2), 1, st.border_focus)

  local mid, foot = rest:cut_bottom(1)
  local items = build_subagent_items(block)
  block.cache.items = items
  if (block.cache.sel or 1) > #items then
    block.cache.sel = math.max(1, #items)
  end

  if #items == 0 then
    mid:print(2, 2, st.dim("No subagents in this session."))
    block.cache.list = nil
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
        it.current and st.session_active(nm) or st.plain(nm),
        bst(badge),
        st.model_name(it.model),
        st.dim("#" .. it.conversation),
      }
    end
    block.cache.list = mid:list{
      items = litems,
      columns = {
        { title = "Conversation", width = "auto" },
        { title = "Status", width = 11 },
        { title = "Model", width = 20 },
        { title = "Key", width = 5 },
      },
      selected = block.cache.sel or 1,
    }
  end

  foot:hints{
    { key = "↵", label = "switch" },
    { key = "o", label = "open split" },
    { key = "j/k", label = "move" },
    { key = "Esc", label = "close" },
  }
end

local function draw_inbox(block, frame)
  local st = ui.styles
  local reqs = (hub.rail_data and hub.rail_data.inbox) or bridge.inbox or {}

  local top, rest = frame:cut_top(2)
  local hdr_st = #reqs > 0 and st.warn_bold or st.ok_bold
  top:row(1):print(2, 1, hdr_st("📥 Inbox · " .. tostring(#reqs) .. " waiting"))
  top:row(1):print_right(1, st.dim("Esc to close "))
  ui.hline(top:row(2), 1, st.border_focus)

  local mid, foot = rest:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  block.cache.items = reqs
  if (block.cache.sel or 1) > #reqs then
    block.cache.sel = math.max(1, #reqs)
  end

  if #reqs == 0 then
    mid:print(3, 3, st.ok_bold("✓ All caught up"))
    mid:print(3, 4, st.dim("No agent requests are waiting for your response."))
    block.cache.list = nil
  else
    local detail_h = mid.height >= 10 and 4 or 0
    local list_area, preview_area = mid, nil
    if detail_h > 0 then
      list_area, preview_area = mid:cut_bottom(detail_h)
    end
    local litems = {}
    for _, req in ipairs(reqs) do
      local title = type(req.title) == "string" and req.title or req.type or req.request
      litems[#litems + 1] = {
        st.warn_bold("▲"),
        st.bold(title),
        st.link(req.place or ""),
        st.dim(req.asker or ""),
      }
    end
    block.cache.list = list_area:list{
      items = litems,
      columns = {
        { width = 2 },
        { title = "Request", width = "auto" },
        { title = "Place", width = 18 },
        { title = "From", width = 12 },
      },
      selected = block.cache.sel or 1,
    }
    if preview_area then
      ui.hline(preview_area:row(1), 1, st.divider)
      local cur = reqs[block.cache.sel or 1]
      if cur then
        local desc = tostring(cur.why or cur.description or "(no extra details)")
        local wrapped = ui.wrap_lines(desc, math.max(20, preview_area.width - 4))
        for i = 1, math.min(3, #wrapped) do
          preview_area:print(2, i + 1, st.dim(wrapped[i]))
        end
      end
    end
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  foot:hints{
    { key = "a", label = "approve" },
    { key = "x", label = "decline" },
    { key = "r", label = "reply" },
    { key = "o", label = "open session" },
    { key = "Esc", label = "close" },
  }
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.modal",
    title = "Pi Roam Floating Modal",
    description = "Native Rex floating window for Pi Roam Model Picker, + Add Pane, Global Search, Context/Cost Figures, Subagents, and Inbox.",
    options = {
      type = "object",
      properties = {
        kind = { type = "string", description = "model, add_pane, search, figures, subagents, or inbox." },
        source_block_id = { type = "string" },
      },
    },
    create = function(block)
      local spec = hub.take_pending_spec() or {}
      local opts = block.options or {}
      block.cache.kind = opts.kind or spec.kind or "search"
      block.cache.source_block_id = opts.source_block_id or spec.source_block_id
      block.cache.sel = 1
      block.cache.search_field = rex.tui.field()
      block.cache.remote_hits = {}
      block.cache.items = {}

      local lbl = spec.label or M.LABELS[block.cache.kind] or "Pi Roam"
      block:set_title(lbl)
      hub.register_modal(block)

      if block.cache.kind == "model" then
        init_model_modal(block)
      elseif block.cache.kind == "inbox" then
        bridge.on_inbox("modal:" .. block.id, function()
          block:redraw()
        end)
      end
      block:redraw()
    end,
    close = function(block)
      bridge.off_inbox("modal:" .. block.id)
      hub.unregister_modal(block.id)
    end,
    on = {
      paste = function(block, ev)
        local txt = type(ev) == "table" and (ev.text or ev.data) or (type(ev) == "string" and ev or "")
        if txt == "" then return end
        local clean = txt:gsub("[\r\n]+", " ")
        if block.cache.kind == "model" then
          pcall(function() block.cache.search_field:insert(clean) end)
          block.cache.sel = 1
          block:redraw()
        elseif block.cache.kind == "search" then
          pcall(function() block.cache.search_field:insert(clean) end)
          block.cache.sel = 1
          trigger_remote_search(block, false)
        end
      end,
      mouse = function(block, ev)
        if not ev then return end
        local kind = ev.kind or ev.action or ev.type or ""
        if kind ~= "press" or (ev.button ~= nil and ev.button ~= "left") then return end
        local x, y = tonumber(ev.x) or 0, tonumber(ev.y) or 0
        local mkind = block.cache.kind

        if mkind == "figures" then
          close_self(block)
          return
        end

        if mkind == "model" and block.cache.thinking_hit then
          local h = block.cache.thinking_hit
          if y == h.y and x >= h.x1 and x <= h.x2 then
            cycle_thinking(block)
            return
          end
        end

        if block.cache.list then
          local ok, idx = pcall(function() return block.cache.list:at(x, y) end)
          if ok and type(idx) == "number" and idx >= 1 then
            block.cache.sel = idx
            if mkind == "model" then
              execute_model_choice(block, (block.cache.filtered_models or {})[idx])
            elseif mkind == "add_pane" then
              execute_add_pane_choice(block, (block.cache.items or {})[idx])
            elseif mkind == "search" then
              execute_search_item(block, (block.cache.items or {})[idx])
            elseif mkind == "subagents" then
              execute_subagent_choice(block, (block.cache.items or {})[idx], false)
            else
              block:redraw()
            end
          end
        end
      end,
    },
    keys = {
      ["ctrl+j"] = function(block) move_sel(block, 1) end,
      ["ctrl+k"] = function(block) move_sel(block, -1) end,
    },
    key = function(block, ev)
      local k, ch = ui.key_match(ev)
      local mkind = block.cache.kind

      if ui.is_esc(ev) then
        close_self(block)
        return
      end

      if mkind == "figures" then
        if ch == "q" or ch == "$" or k == "enter" then
          close_self(block)
        end
        return
      end

      if mkind == "model" then
        if k == "down" or k == "ctrl+j" or (ev and ev.ctrl and k == "j") then
          move_sel(block, 1)
        elseif k == "up" or k == "ctrl+k" or (ev and ev.ctrl and k == "k") then
          move_sel(block, -1)
        elseif k == "tab" then
          cycle_thinking(block)
        elseif k == "enter" then
          local filtered = filter_models(block.cache.models, block.cache.search_field.text)
          execute_model_choice(block, filtered[block.cache.sel or 1])
        else
          local prev = block.cache.search_field.text or ""
          block.cache.search_field:key(ev)
          if (block.cache.search_field.text or "") ~= prev then
            block.cache.sel = 1
          end
          block:redraw()
        end
        return
      end

      if mkind == "search" then
        if k == "down" or k == "ctrl+j" or (ev and ev.ctrl and k == "j") then
          move_sel(block, 1)
        elseif k == "up" or k == "ctrl+k" or (ev and ev.ctrl and k == "k") then
          move_sel(block, -1)
        elseif k == "enter" then
          local items = build_search_items(block)
          local sel_it = items[block.cache.sel or 1]
          if sel_it then
            execute_search_item(block, sel_it)
          else
            trigger_remote_search(block, true)
          end
        else
          local prev = block.cache.search_field.text or ""
          block.cache.search_field:key(ev)
          if (block.cache.search_field.text or "") ~= prev then
            block.cache.sel = 1
            trigger_remote_search(block, false)
          else
            block:redraw()
          end
        end
        return
      end

      if ch == "q" then
        close_self(block)
        return
      end

      if mkind == "add_pane" then
        local items = build_add_pane_items(block)
        local num = tonumber(ch)
        if num and num >= 1 and num <= #items then
          execute_add_pane_choice(block, items[num])
        elseif ch == "j" or k == "down" then
          move_sel(block, 1)
        elseif ch == "k" or k == "up" then
          move_sel(block, -1)
        elseif k == "enter" then
          execute_add_pane_choice(block, items[block.cache.sel or 1])
        end
        return
      end

      if mkind == "subagents" then
        local items = build_subagent_items(block)
        if ch == "j" or k == "down" then
          move_sel(block, 1)
        elseif ch == "k" or k == "up" then
          move_sel(block, -1)
        elseif k == "enter" then
          execute_subagent_choice(block, items[block.cache.sel or 1], false)
        elseif ch == "o" then
          execute_subagent_choice(block, items[block.cache.sel or 1], true)
        end
        return
      end

      if mkind == "inbox" then
        local reqs = (hub.rail_data and hub.rail_data.inbox) or bridge.inbox or {}
        local req = reqs[block.cache.sel or 1]
        if ch == "j" or k == "down" then
          move_sel(block, 1)
        elseif ch == "k" or k == "up" then
          move_sel(block, -1)
        elseif req and ch == "a" then
          bridge.request("request_answer", { request = req.request, answer = true }, function(ok, err)
            set_toast(block, ok and "Approved" or tostring(err), not ok)
          end)
        elseif req and ch == "x" then
          bridge.request("request_answer", { request = req.request, answer = false }, function(ok, err)
            set_toast(block, ok and "Declined" or tostring(err), not ok)
          end)
        elseif req and ch == "r" then
          local txt = block:input{ title = "Reply to request" }
          if txt ~= nil then
            bridge.request("request_answer", { request = req.request, answer = txt }, function(ok, err)
              set_toast(block, ok and "Replied" or tostring(err), not ok)
            end)
          end
        elseif req and (ch == "o" or k == "enter") then
          local ws = req.workspace or req.session
          if ws and ws ~= "" then
            local anchor = block.cache.source_block_id or block.id
            close_self(block)
            hub.defer_on_workspace(function()
              hub.navigate(anchor, { mode = "chat", session = ws, title = req.place or "Session" })
            end)
          end
        end
      end
    end,
    draw = function(block, frame)
      local mkind = block.cache.kind
      if mkind == "model" then draw_model(block, frame)
      elseif mkind == "add_pane" then draw_add_pane(block, frame)
      elseif mkind == "search" then draw_search(block, frame)
      elseif mkind == "figures" then draw_figures(block, frame)
      elseif mkind == "subagents" then draw_subagents(block, frame)
      elseif mkind == "inbox" then draw_inbox(block, frame)
      else draw_search(block, frame) end
    end,
  }
end

return M
