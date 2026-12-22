-- Native Rex floating window block (`com.enkelm.piroam.modal`).
-- Renders Pi Roam pickers & popups cleanly in native Rex floating layers (`rex.session.new_layer`)
-- over Chat & Rail instead of overtaking the entire pane:
--   model | add_pane | search | figures | subagents | inbox | steps | location | rail_menu | plugins

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local transcript = require("rex-pi-roam.lib.transcript")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local THINKING_LEVELS = { "off", "minimal", "low", "medium", "high", "xhigh", "max" }

M.BOUNDS = {
  model      = { 0.20, 0.14, 0.60, 0.68 },
  add_pane   = { 0.25, 0.20, 0.50, 0.54 },
  search     = { 0.17, 0.12, 0.66, 0.70 },
  figures    = { 0.26, 0.22, 0.48, 0.50 },
  subagents  = { 0.24, 0.22, 0.52, 0.50 },
  inbox      = { 0.19, 0.14, 0.62, 0.66 },
  steps      = { 0.14, 0.10, 0.72, 0.78 },
  location   = { 0.22, 0.18, 0.56, 0.58 },
  rail_menu  = { 0.28, 0.22, 0.44, 0.48 },
  plugins    = { 0.16, 0.12, 0.68, 0.72 },
  text_popup = { 0.18, 0.14, 0.64, 0.70 },
  share      = { 0.22, 0.16, 0.56, 0.60 },
}

M.LABELS = {
  model      = "Choose Model",
  add_pane   = "+ Add Pane",
  search     = "Search Pi Roam",
  figures    = "Context & Cost",
  subagents  = "Subagents",
  inbox      = "Inbox",
  steps      = "Steps Inspector",
  location   = "Working Folder & Machine",
  rail_menu  = "Actions",
  plugins    = "Plugins",
  text_popup = "Summary",
  share      = "Share & Presence",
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

local function source_entries(block)
  local m = source_main(block)
  if m and m.actions and m.actions.get_entries then
    return m.actions.get_entries()
  end
  local data = source_session_data(block)
  return (data and data.entries) or {}
end

local function toast_workspace(block, msg, is_err)
  local m = source_main(block)
  if m and m.actions and m.actions.set_toast then
    m.actions.set_toast(msg, is_err)
    return
  end
  local r = hub.get_rail(block.cache.source_block_id)
  if r and r.actions and r.actions.set_toast then
    r.actions.set_toast(msg, is_err)
  end
end

local function build_steps_list(block)
  local data = source_session_data(block) or {}
  local entries = source_entries(block)
  local live = data.live or {}
  local steps = {}
  local by_id = {}

  for _, e in ipairs(entries) do
    if e and e.role == "assistant" and type(e.toolCalls) == "table" then
      for _, tc in ipairs(e.toolCalls) do
        local cid = tostring(tc.id or "")
        local step = {
          callId = cid,
          name = tc.name or "tool",
          arguments = tc.arguments,
          status = "pending",
          durationMs = 0,
          output = "",
          diagnostics = {},
          nestedCalls = {},
          settled = false,
        }
        steps[#steps + 1] = step
        if cid ~= "" then by_id[cid] = step end
      end
    elseif e and e.role == "tool" then
      local cid = tostring(e.toolCallId or "")
      local step = (cid ~= "" and by_id[cid]) or nil
      if not step then
        step = {
          callId = cid,
          name = e.toolName or "tool",
          arguments = nil,
          nestedCalls = {},
        }
        steps[#steps + 1] = step
        if cid ~= "" then by_id[cid] = step end
      end
      step.name = step.name or e.toolName or "tool"
      step.status = e.status or (e.isError and "error" or "done")
      step.durationMs = tonumber(e.durationMs) or 0
      step.output = e.text or ""
      step.diagnostics = type(e.diagnostics) == "table" and e.diagnostics or {}
      step.nestedCalls = type(e.nestedCalls) == "table" and e.nestedCalls or {}
      step.settled = true
    end
  end

  local live_nested_by_parent = {}
  for _, nt in ipairs(live.nestedTools or {}) do
    local pid = tostring(nt.parentCallId or "")
    if pid ~= "" then
      live_nested_by_parent[pid] = live_nested_by_parent[pid] or {}
      local arr = live_nested_by_parent[pid]
      arr[#arr + 1] = {
        name = nt.name or "tool",
        args = nt.arguments,
        status = nt.status or "running",
        durationMs = nt.summary and nt.summary.durationMs or 0,
        error = nt.summary and nt.summary.error or "",
        output = nt.output or "",
      }
    end
  end

  for _, at in ipairs(live.activeTools or {}) do
    local cid = tostring(at.callId or "")
    local step = (cid ~= "" and by_id[cid]) or nil
    if not step then
      step = {
        callId = cid,
        name = at.name or "tool",
        arguments = at.arguments,
        durationMs = 0,
        output = "",
        diagnostics = {},
        nestedCalls = {},
        settled = false,
      }
      steps[#steps + 1] = step
      if cid ~= "" then by_id[cid] = step end
    end
    if not step.settled then
      step.name = step.name or at.name or "tool"
      if step.arguments == nil and at.arguments ~= nil then step.arguments = at.arguments end
      step.status = (at.status == "sleeping" or at.status == "waiting") and "parked" or "running"
      if at.output and at.output ~= "" then step.output = at.output end
      if cid ~= "" and live_nested_by_parent[cid] then
        step.nestedCalls = live_nested_by_parent[cid]
      end
    end
  end

  local busy = live.busy == true
  for _, s in ipairs(steps) do
    if s.status == "pending" then
      s.status = busy and "running" or "done"
    end
  end

  return steps
end

local function build_location_items(block)
  local st = ui.styles
  local sdata = source_session_data(block) or {}
  local rdata = hub.rail_data or {}
  local machines = block.cache.machines or sdata.machines or rdata.machines or {}
  local recent = block.cache.recent_folders or sdata.recentFolders or rdata.recentFolders or {}
  local cur_loc = (block.cache.extra and block.cache.extra.current_location) or (sdata and sdata.location) or nil
  local cur_folder, cur_machine = nil, nil
  if type(cur_loc) == "table" then
    if cur_loc.kind == "folder" and cur_loc.location then
      cur_machine = cur_loc.location.machine
      cur_folder = cur_loc.location.folder
    elseif cur_loc.kind == "scratch" then
      cur_machine = cur_loc.machine
    else
      cur_machine = cur_loc.machine
      cur_folder = cur_loc.folder
    end
  end

  local items = {}
  local seen_folders = {}

  if #recent > 0 then
    items[#items + 1] = { header = true, label = "Recent Folders" }
    for _, rf in ipairs(recent) do
      if rf.folder and rf.machine then
        local key = tostring(rf.machine) .. ":" .. tostring(rf.folder)
        if not seen_folders[key] then
          seen_folders[key] = true
          local is_cur = cur_folder == rf.folder and (not cur_machine or cur_machine == rf.machine)
          items[#items + 1] = {
            kind = "folder",
            machine = rf.machine,
            machineName = rf.machineName or rf.machine,
            folder = rf.folder,
            badge = "DIR",
            badge_st = st.cyan,
            label = (is_cur and "● " or "  ") .. ui.short_path(rf.folder),
            detail = rf.machineName or rf.machine,
            current = is_cur,
          }
        end
      end
    end
  end

  if #machines > 0 then
    items[#items + 1] = { header = true, label = "Machines" }
    for _, m in ipairs(machines) do
      local mid = m.machine or m.id
      if mid then
        local mname = m.name or mid
        local home_dir = m.home or os.getenv("HOME") or "/"
        local is_scratch_cur = type(cur_loc) == "table" and cur_loc.kind == "scratch" and cur_machine == mid
        items[#items + 1] = {
          kind = "machine",
          machine = mid,
          machineName = mname,
          folder = home_dir,
          badge = "HOST",
          badge_st = st.link,
          label = (is_scratch_cur and "● " or "  ") .. mname,
          detail = (block.cache.extra and block.cache.extra.target == "defaults")
            and "Scratch folder on this machine"
            or ("Home: " .. ui.short_path(home_dir)),
          current = is_scratch_cur,
        }
      end
    end
  end

  items[#items + 1] = {
    kind = "custom",
    machine = cur_machine or (machines[1] and (machines[1].machine or machines[1].id)) or (recent[1] and recent[1].machine) or nil,
    default_folder = cur_folder or (recent[1] and recent[1].folder) or os.getenv("HOME") or "/",
    badge = "+",
    badge_st = st.ok_bold,
    label = "  Custom folder path…",
    detail = "Enter any folder path",
  }

  return items
end

local function build_rail_menu_actions(row)
  local st = ui.styles
  if not row then return {} end
  local out = {}
  if row.kind == "session" then
    out[#out + 1] = { id = "open",       icon = "▸", icon_st = st.accent,     label = "Open in Main",       desc = "Switch workspace to session" }
    out[#out + 1] = { id = "open_split", icon = "⊞", icon_st = st.cyan,       label = "Open in Split",      desc = "Open beside current pane" }
    out[#out + 1] = { id = "pin",        icon = "★", icon_st = st.pin_star,   label = row.pinned and "Unpin Session" or "Pin Session", desc = "Toggle Pinned section" }
    out[#out + 1] = { id = "rename",     icon = "✎", icon_st = st.plain,      label = "Rename…",            desc = "Change session title" }
    out[#out + 1] = { id = "move",       icon = "↪", icon_st = st.project,    label = "Move to project…",   desc = "Move under Root or another Project" }
    out[#out + 1] = { id = "settings",   icon = "⚙", icon_st = st.thing,      label = "Session Settings",   desc = "Inspect Things & defaults" }
    out[#out + 1] = { id = "archive",    icon = "▤", icon_st = st.warn,       label = "Archive",            desc = "Move to Archive fold" }
    out[#out + 1] = { id = "delete",     icon = "✕", icon_st = st.err_bold,   label = "Delete…",            desc = "Permanently remove session" }
  elseif row.kind == "project" then
    out[#out + 1] = { id = "toggle_exp", icon = row.expanded and "▾" or "▸", icon_st = st.project, label = row.expanded and "Collapse Project" or "Expand Project", desc = "Toggle children in Rail" }
    out[#out + 1] = { id = "new_sess",   icon = "+", icon_st = st.new_action, label = "New Session here",   desc = "Start a session in this project" }
    out[#out + 1] = { id = "settings",   icon = "⚙", icon_st = st.thing,      label = "Project Settings",   desc = "Inspect project Things" }
    out[#out + 1] = { id = "rename",     icon = "✎", icon_st = st.plain,      label = "Rename…",            desc = "Change project name" }
    out[#out + 1] = { id = "move",       icon = "↪", icon_st = st.project,    label = "Move to project…",   desc = "Move under Root or another Project" }
    out[#out + 1] = { id = "archive",    icon = "▤", icon_st = st.warn,       label = "Archive",            desc = "Archive project & sessions" }
    out[#out + 1] = { id = "delete",     icon = "✕", icon_st = st.err_bold,   label = "Delete…",            desc = "Permanently remove project" }
  elseif row.kind == "thing" then
    out[#out + 1] = { id = "open",       icon = "▸", icon_st = st.accent,     label = "Inspect / Edit",     desc = "Open Thing in Main" }
    out[#out + 1] = { id = "open_split", icon = "⊞", icon_st = st.cyan,       label = "Open in Split",      desc = "Open Thing in new split" }
    out[#out + 1] = { id = "rename",     icon = "✎", icon_st = st.plain,      label = "Rename…",            desc = "Change Thing name" }
    out[#out + 1] = { id = "hide",       icon = "⊘", icon_st = st.warn,       label = (row.raw and row.raw.hidden) and "Enable here" or "Disable here", desc = "Toggle visibility in workspace" }
    if not (row.raw and row.raw.fixed) then
      out[#out + 1] = { id = "move",     icon = "↪", icon_st = st.project,    label = "Move to workspace…", desc = "Move Thing to another workspace" }
      out[#out + 1] = { id = "delete",   icon = "✕", icon_st = st.err_bold,   label = "Delete…",            desc = "Permanently delete Thing" }
    end
  elseif row.kind == "archived" then
    out[#out + 1] = { id = "restore",    icon = "↺", icon_st = st.ok_bold,    label = "Restore",            desc = "Unarchive workspace" }
    out[#out + 1] = { id = "delete",     icon = "✕", icon_st = st.err_bold,   label = "Delete permanently…", desc = "Cannot be undone" }
  end
  return out
end

local function build_move_destinations(row)
  local st = ui.styles
  local data = hub.rail_data or {}
  local workspaces = data.workspaces or {}
  local root_ws = workspaces[""]
  local root_concrete = (root_ws and root_ws.info and root_ws.info.workspace) or ""
  local cur_ws = (row.kind == "thing") and (row.workspace or "") or (row.parent or "")
  local self_ws = row.session or row.workspace or ""

  local dests = {}
  local seen = {}

  local function add_dest(ws_id, label, badge, badge_st, detail)
    if not ws_id then return end
    local norm = (ws_id == "" and root_concrete ~= "") and root_concrete or ws_id
    if seen[norm] then return end
    if row.kind ~= "thing" and (ws_id == self_ws or norm == self_ws) then return end
    if ws_id == cur_ws or norm == cur_ws then return end
    seen[norm] = true
    dests[#dests + 1] = {
      workspace = ws_id,
      label = label,
      badge = badge,
      badge_st = badge_st,
      detail = detail or "",
    }
  end

  add_dest("", "Root (top level)", "ROOT", st.pi_brand, "Global workspace")

  for _, ws in pairs(workspaces) do
    for _, ch in ipairs(ws.children or {}) do
      local is_sess = (ch.leaf == true or ch.kind == "pi.sessions.session")
      if not is_sess then
        add_dest(ch.workspace, ch.name or "(project)", "PROJ", st.project, "Project")
      elseif row.kind == "thing" then
        add_dest(ch.workspace, ch.name or "(session)", "CHAT", st.cyan, "Session")
      end
    end
  end

  return dests
end

local function plugin_state_pill(entry)
  local st = ui.styles
  local sk = entry and entry.state and entry.state.kind or "off"
  if sk == "loaded" then return "loaded", st.ok
  elseif sk == "off" then return "off", st.dim
  elseif sk == "failed" then return "failed", st.err_bold
  elseif sk == "refused" then return "refused", st.err_bold
  elseif sk == "refused_running" then return "refused*", st.err_bold
  elseif sk == "changed" then return "changed", st.warn_bold
  elseif sk == "needs_install" then return "install", st.warn_bold
  elseif sk == "on_pending" then return "on…", st.warn_bold
  elseif sk == "off_pending" then return "off…", st.warn_bold
  elseif sk == "shadowed" then return "shadowed", st.dim
  end
  return tostring(sk), st.dim
end

local function build_plugins_rows(block)
  local data = block.cache.plugins_data or {}
  local raw = data.plugins or {}
  local q = (block.cache.search_field and block.cache.search_field.text or ""):lower():match("^%s*(.-)%s*$")

  local function matches(entry)
    if q == "" then return true end
    local m = entry.manifest or {}
    local hay = (tostring(m.title or "") .. " " .. tostring(m.name or "") .. " " .. tostring(entry.plugin or "") .. " " .. tostring(m.description or "") .. " " .. tostring(entry.origin or "")):lower()
    for tok in q:gmatch("%S+") do
      if not hay:find(tok, 1, true) then return false end
    end
    return true
  end

  local yours, earendil = {}, {}
  for _, p in ipairs(raw) do
    if matches(p) then
      if p.origin == "earendil" then earendil[#earendil + 1] = p
      else yours[#yours + 1] = p end
    end
  end

  local function sort_plugins(list)
    table.sort(list, function(a, b)
      local na = ((a.manifest and (a.manifest.title or a.manifest.name)) or a.plugin or ""):lower()
      local nb = ((b.manifest and (b.manifest.title or b.manifest.name)) or b.plugin or ""):lower()
      return na < nb
    end)
  end
  sort_plugins(yours)
  sort_plugins(earendil)

  local rows = {}
  if #yours > 0 then
    rows[#rows + 1] = { header = true, label = "Yours (" .. tostring(#yours) .. ")" }
    for _, p in ipairs(yours) do rows[#rows + 1] = { plugin = p } end
  end
  if #earendil > 0 then
    rows[#rows + 1] = { header = true, label = "Earendil (" .. tostring(#earendil) .. ")" }
    for _, p in ipairs(earendil) do rows[#rows + 1] = { plugin = p } end
  end
  return rows
end

local function skip_headers(items, cur, delta)
  if #items == 0 then return 1 end
  local idx = cur
  local tries = 0
  repeat
    idx = idx + delta
    if idx < 1 then idx = 1 break end
    if idx > #items then idx = #items break end
    tries = tries + 1
  until not items[idx].header or tries > #items
  if items[idx] and items[idx].header then
    for i = 1, #items do
      if not items[i].header then return i end
    end
  end
  return idx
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
  local extra = block.cache.extra or {}
  if extra.target == "defaults" and extra.thing then
    local payload = {
      provider = choice.provider,
      model = choice.model,
      thinking = choice.thinking,
    }
    local ws = extra.workspace or ""
    local thing_id = extra.thing
    local display = choice.name or choice.model
    close_self(block)
    hub.defer_on_workspace(function()
      bridge.request("set_defaults", {
        workspace = ws,
        thing = thing_id,
        fields = { model = payload },
      }, function(ok, err)
        toast_workspace(block, ok and ("Default model → " .. display .. " · " .. payload.thinking) or ("Defaults update failed: " .. tostring(err)), not ok)
      end)
    end)
    return
  end

  local main_entry = source_main(block)
  close_self(block)
  if main_entry and main_entry.actions and main_entry.actions.apply_model then
    hub.defer_on_workspace(function()
      main_entry.actions.apply_model(choice)
    end)
  end
end

local function execute_location_choice(block, item)
  if not item or item.header then return end
  local extra = block.cache.extra or {}
  local machine = item.machine
  local folder = item.folder
  local is_scratch = (item.kind == "machine")

  if item.kind == "custom" then
    local path = block:input{
      title = "Custom folder path",
      value = item.default_folder or os.getenv("HOME") or "/",
    }
    if not path or path == "" then return end
    folder = path
    is_scratch = false
  end

  if not machine then
    set_toast(block, "No machine available", true)
    return
  end

  if extra.target == "defaults" and extra.thing then
    local loc_field
    if is_scratch then
      loc_field = { kind = "scratch", machine = machine }
    else
      loc_field = { kind = "folder", location = { machine = machine, folder = folder } }
    end
    local ws = extra.workspace or ""
    local thing_id = extra.thing
    local label = is_scratch and ("Scratch (" .. (item.machineName or machine) .. ")") or ui.short_path(folder)
    close_self(block)
    hub.defer_on_workspace(function()
      bridge.request("set_defaults", {
        workspace = ws,
        thing = thing_id,
        fields = { location = loc_field },
      }, function(ok, err)
        toast_workspace(block, ok and ("Default folder → " .. label) or ("Defaults update failed: " .. tostring(err)), not ok)
      end)
    end)
    return
  end

  local main_entry = source_main(block)
  local chosen_loc = { machine = machine, folder = folder }
  close_self(block)
  if main_entry and main_entry.actions and main_entry.actions.apply_location then
    hub.defer_on_workspace(function()
      main_entry.actions.apply_location(chosen_loc)
    end)
  end
end

local function execute_rail_menu_action(block, action)
  if not action then return end
  local extra = block.cache.extra or {}
  local row = extra.row
  if not row then return end
  local anchor = block.cache.source_block_id or block.id

  if block.cache.move_mode then
    local dest = action
    close_self(block)
    hub.defer_on_workspace(function()
      if row.kind == "thing" then
        bridge.request("move_thing", {
          from = row.workspace or "",
          thing = row.thing,
          to = dest.workspace or "",
        }, function(ok, err)
          toast_workspace(block, ok and ("Moved " .. (row.name or "thing") .. " → " .. dest.label) or ("Move failed: " .. tostring(err)), not ok)
        end)
      else
        bridge.request("move_workspace", {
          parent = row.parent or "",
          workspace = row.session or row.workspace,
          to = dest.workspace or "",
        }, function(ok, err)
          toast_workspace(block, ok and ("Moved " .. (row.name or "workspace") .. " → " .. dest.label) or ("Move failed: " .. tostring(err)), not ok)
        end)
      end
    end)
    return
  end

  local id = action.id
  if id == "move" then
    local dests = build_move_destinations(row)
    if #dests == 0 then
      set_toast(block, "No other destination workspaces available", true)
      return
    end
    block.cache.move_mode = true
    block.cache.move_dests = dests
    block.cache.sel = 1
    block:redraw()
    return
  elseif id == "rename" then
    local next_name = block:input{ title = "Rename", value = row.name or "" }
    if not next_name or next_name == "" or next_name == row.name then return end
    close_self(block)
    hub.defer_on_workspace(function()
      if row.kind == "thing" then
        bridge.request("rename_thing", { workspace = row.workspace, thing = row.thing, name = next_name }, function(ok, err)
          toast_workspace(block, ok and ("Renamed → " .. next_name) or tostring(err), not ok)
        end)
      else
        bridge.request("rename_workspace", { workspace = row.session or row.workspace, name = next_name }, function(ok, err)
          toast_workspace(block, ok and ("Renamed → " .. next_name) or tostring(err), not ok)
        end)
      end
    end)
    return
  elseif id == "delete" then
    local c = block:input{ title = "Type yes to delete " .. tostring(row.name or "") }
    if c ~= "yes" then return end
    close_self(block)
    hub.defer_on_workspace(function()
      if row.kind == "thing" then
        bridge.request("remove_thing", { workspace = row.workspace, thing = row.thing }, function(ok, err)
          toast_workspace(block, ok and "Deleted" or tostring(err), not ok)
        end)
      else
        bridge.request("remove_workspace", { parent = row.parent or "", workspace = row.session or row.workspace }, function(ok, err)
          toast_workspace(block, ok and "Deleted" or tostring(err), not ok)
        end)
      end
    end)
    return
  end

  close_self(block)
  hub.defer_on_workspace(function()
    if id == "open" or id == "open_split" then
      local new_split = (id == "open_split")
      if row.kind == "session" then
        hub.navigate(anchor, { mode = "chat", session = row.session, title = row.name }, { new_split = new_split })
        bridge.request("mark_read", { session = row.session })
      elseif row.kind == "thing" then
        hub.navigate(anchor, { mode = "thing", workspace = row.workspace, thing = row.thing, kind = row.thing_kind, title = row.name }, { new_split = new_split })
      end
    elseif id == "pin" and row.kind == "session" then
      local next_pin = not row.pinned
      bridge.request("pin_session", { session = row.session, pinned = next_pin }, function(ok, err)
        toast_workspace(block, ok and (next_pin and "Pinned" or "Unpinned") or tostring(err), not ok)
      end)
    elseif id == "archive" then
      bridge.request("archive_workspace", { parent = row.parent or "", workspace = row.session or row.workspace, archived = true }, function(ok, err)
        toast_workspace(block, ok and ("Archived " .. (row.name or "")) or tostring(err), not ok)
      end)
    elseif id == "restore" then
      bridge.request("archive_workspace", { parent = row.parent or "", workspace = row.workspace, archived = false }, function(ok, err)
        toast_workspace(block, ok and ("Restored " .. (row.name or "")) or tostring(err), not ok)
      end)
    elseif id == "hide" and row.kind == "thing" then
      local next_h = not (row.raw and row.raw.hidden == true)
      bridge.request("hide_thing", { workspace = row.workspace, thing = row.thing, hidden = next_h }, function(ok, err)
        toast_workspace(block, ok and (next_h and "Disabled here" or "Enabled here") or tostring(err), not ok)
      end)
    elseif id == "settings" then
      local ws = row.session or row.workspace or ""
      hub.navigate(anchor, { mode = "settings", workspace = ws, title = (row.name or "Workspace") .. " Settings" })
    elseif id == "new_sess" and row.kind == "project" then
      local m = source_main(block)
      hub.navigate(anchor, { mode = "start", title = "New Session" })
      if m and m.actions and m.actions.set_start_project then
        m.actions.set_start_project({ workspace = row.workspace, name = row.name })
      end
    elseif id == "toggle_exp" and row.kind == "project" then
      local r = hub.get_rail(anchor)
      if r and r.actions and r.actions.toggle_project then
        r.actions.toggle_project(row.workspace)
      end
    end
  end)
end

local function toggle_selected_plugin(block)
  local rows = build_plugins_rows(block)
  local row = rows[block.cache.sel or 1]
  if not row or row.header or not row.plugin then return end
  local p = row.plugin
  local sw = p.switch
  local name = (p.manifest and p.manifest.name) or p.plugin
  if not sw then
    set_toast(block, tostring(name) .. " cannot be switched (" .. tostring(p.state and p.state.kind or "unavailable") .. ")", true)
    return
  end
  if sw.kind == "required" then
    set_toast(block, tostring(name) .. " is required and cannot be turned off", true)
    return
  end
  if sw.kind == "locked" then
    set_toast(block, tostring(name) .. " is locked by policy", true)
    return
  end
  local target_on = not (sw.on == true)
  set_toast(block, (target_on and "Enabling " or "Disabling ") .. tostring(name) .. "…")
  bridge.request("plugin_switch", {
    plugin = name,
    on = target_on,
    others = "ask",
  }, function(ok, res)
    if not ok then
      set_toast(block, "Switch failed: " .. tostring(res), true)
    elseif type(res) == "table" and res.kind == "refused" then
      local first = res.refusals and res.refusals[1]
      local reason = first and (first.why or first.kind) or "refused"
      set_toast(block, "Refused: " .. tostring(reason), true)
    elseif type(res) == "table" and res.kind == "owed" then
      set_toast(block, tostring(name) .. " queued — press A to apply")
    else
      set_toast(block, tostring(name) .. (target_on and " enabled" or " disabled"))
    end
  end)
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
  local extra = block.cache.extra or {}
  local sdata = source_session_data(block)
  local sstate = source_state(block)
  local provider_models = extra.models or (sdata and sdata.models) or (hub.rail_data and hub.rail_data.models) or {}
  local flat = flatten_models(provider_models)
  block.cache.models = flat
  block.cache.sel = 1
  local cur_m = (extra.target == "defaults" and extra.current_model) or (sdata and sdata.model) or sstate.start_model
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
    local ws = (extra.target == "defaults" and (extra.workspace or ""))
      or (sstate.session and sstate.session ~= "" and sstate.session)
      or (hub.rail_data and hub.rail_data.workspaces and hub.rail_data.workspaces[""] and hub.rail_data.workspaces[""].info and hub.rail_data.workspaces[""].info.workspace)
      or ""
    local agents_mode = (extra.target ~= "defaults" and sstate.session and sstate.session ~= "") and "own" or "new"
    bridge.request("list_models", { workspace = ws, agents = agents_mode }, function(ok, res)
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

local function init_location_modal(block)
  local sdata = source_session_data(block) or {}
  local rdata = hub.rail_data or {}
  local machines = sdata.machines or rdata.machines or {}
  local recent = sdata.recentFolders or rdata.recentFolders or {}
  if #machines > 0 or #recent > 0 then
    block.cache.machines = machines
    block.cache.recent_folders = recent
    local items = build_location_items(block)
    block.cache.sel = skip_headers(items, 0, 1)
    return
  end
  block.cache.loading = true
  local sstate = source_state(block)
  local ws = (sstate.session and sstate.session ~= "" and sstate.session) or ""
  bridge.request("list_machines", { workspace = ws }, function(ok, res)
    block.cache.loading = false
    if ok and type(res) == "table" then
      block.cache.machines = res.machines or {}
      block.cache.recent_folders = res.recentFolders or {}
      local items = build_location_items(block)
      block.cache.sel = skip_headers(items, 0, 1)
    else
      set_toast(block, "Could not load machines: " .. tostring(res), true)
    end
    block:redraw()
  end)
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
  if kind == "location" then
    local items = build_location_items(block)
    block.cache.sel = skip_headers(items, block.cache.sel or 1, delta)
    block:redraw()
    return
  elseif kind == "plugins" then
    local items = build_plugins_rows(block)
    block.cache.sel = skip_headers(items, block.cache.sel or 1, delta)
    block:redraw()
    return
  elseif kind == "steps" then
    if block.cache.steps_focus == "detail" then
      if block.cache.steps_view then
        block.cache.steps_view:scroll_by(delta)
      end
      block:redraw()
      return
    end
    local steps = build_steps_list(block)
    if #steps > 0 then
      block.cache.sel = math.max(1, math.min(#steps, (block.cache.sel or 1) + delta))
      block.cache.steps_last_key = nil
      block:redraw()
    end
    return
  elseif kind == "rail_menu" then
    local items = block.cache.move_mode and (block.cache.move_dests or {}) or build_rail_menu_actions(block.cache.extra and block.cache.extra.row)
    if #items > 0 then
      block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) + delta))
      block:redraw()
    end
    return
  end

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
  elseif kind == "share" then
    local sdata = source_session_data(block) or {}
    count = #(sdata.elevations or {})
  elseif kind == "text_popup" then
    if block.cache.popup_view then
      block.cache.popup_view:scroll_by(delta)
      block:redraw()
    end
    return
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

local function draw_steps(block, frame)
  local st = ui.styles
  local steps = build_steps_list(block)
  block.cache.items = steps
  if (block.cache.sel or 1) > #steps then
    block.cache.sel = math.max(1, #steps)
  end

  local top, rest = frame:cut_top(2)
  local focus_lbl = (block.cache.steps_focus == "detail") and "Detail focused" or "List focused"
  top:row(1):print(2, 1, st.accent("⚙ Steps Inspector · " .. tostring(#steps) .. " step" .. (#steps == 1 and "" or "s")))
  top:row(1):print_right(1, st.dim(focus_lbl .. " · Tab "))
  ui.hline(top:row(2), 1, st.border_focus)

  local mid, foot = rest:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  if #steps == 0 then
    mid:print(3, 3, st.dim("No tool steps in this conversation yet."))
    block.cache.list = nil
    block.cache.steps_detail_y = nil
  else
    local list_h = math.max(4, math.min(11, math.floor(mid.height * 0.38)))
    local list_area, after_list = mid:cut_top(list_h)
    local div_row, detail_area = after_list:cut_top(1)
    block.cache.steps_detail_y = 2 + list_h + 1

    local litems = {}
    for idx, s in ipairs(steps) do
      local status = s.status or "done"
      local ic, ic_st
      if status == "done" then ic, ic_st = "✓", st.tool_ok
      elseif status == "error" then ic, ic_st = "✕", st.tool_err
      elseif status == "interrupted" or status == "cancelled" or status == "parked" then ic, ic_st = "◌", st.warn_bold
      else ic, ic_st = "⠋", st.spinner end
      local ncalls = type(s.nestedCalls) == "table" and #s.nestedCalls or 0
      local nc_str = ncalls > 0 and (tostring(ncalls) .. " call" .. (ncalls == 1 and "" or "s")) or ""
      local dur_str = ui.format_duration(s.durationMs)
      litems[#litems + 1] = {
        ic_st(" " .. ic),
        st.tool_name(tostring(s.name or "tool")),
        st.dim(dur_str),
        ncalls > 0 and st.cyan(nc_str) or st.dim(""),
        st.dim("#" .. tostring(idx)),
      }
    end
    block.cache.list = list_area:list{
      items = litems,
      columns = {
        { width = 3 },
        { title = "Tool", width = "auto" },
        { title = "Time", width = 9 },
        { title = "Nested", width = 10 },
        { width = 4 },
      },
      selected = block.cache.sel or 1,
    }

    local detail_focused = (block.cache.steps_focus == "detail")
    local d_st = detail_focused and st.border_focus or st.divider
    local d_lbl = detail_focused and " Detail (j/k scroll) " or " Detail (Tab to focus) "
    local rem = math.max(2, div_row.width - 2 - rex.text.width(d_lbl))
    ui.print_spans(div_row, 1, 1, {
      { text = "──", style = d_st },
      { text = d_lbl, style = detail_focused and st.accent or st.dim },
      { text = string.rep("─", rem), style = d_st },
    })

    local sel_step = steps[block.cache.sel or 1]
    local step_key = tostring(block.cache.sel or 1)
      .. ":" .. tostring(sel_step and sel_step.status or "")
      .. ":" .. tostring(sel_step and #(sel_step.output or "") or 0)
      .. ":" .. tostring(sel_step and #(sel_step.nestedCalls or {}) or 0)
      .. ":" .. tostring(detail_area.width)
    if block.cache.steps_last_key ~= step_key then
      local changed_sel = block.cache.steps_last_sel ~= (block.cache.sel or 1)
      block.cache.steps_last_key = step_key
      block.cache.steps_last_sel = block.cache.sel or 1
      local dlines = transcript.build_step_detail_lines(sel_step, detail_area.width)
      block.cache.steps_view:set_lines(dlines, false)
      if changed_sel then
        block.cache.steps_view:scroll_top()
      end
    end
    block.cache.steps_view:draw(detail_area)
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  foot:hints{
    { key = "j/k", label = (block.cache.steps_focus == "detail") and "scroll" or "select" },
    { key = "Tab", label = "switch pane" },
    { key = "y", label = "copy detail" },
    { key = "Esc/q", label = "close" },
  }
end

local function draw_location(block, frame)
  local st = ui.styles
  local top, rest = frame:cut_top(2)
  local ttl = (block.cache.extra and block.cache.extra.target == "defaults")
    and "🖥 Default Working Folder & Machine"
    or "🖥 Working Folder & Machine"
  top:row(1):print(2, 1, st.location(ttl))
  top:row(1):print_right(1, st.dim("Esc to close "))
  ui.hline(top:row(2), 1, st.border_focus)

  local mid, foot = rest:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  local items = build_location_items(block)
  block.cache.items = items
  if (block.cache.sel or 1) > #items then
    block.cache.sel = math.max(1, #items)
  end
  if items[block.cache.sel or 1] and items[block.cache.sel or 1].header then
    block.cache.sel = skip_headers(items, block.cache.sel or 1, 1)
  end

  if block.cache.loading then
    mid:print(2, 2, st.warn("⠋ Loading machines & recent folders…"))
    block.cache.list = nil
  else
    local litems = {}
    for _, it in ipairs(items) do
      if it.header then
        litems[#litems + 1] = {
          st.dim("──"),
          st.dim(it.label),
          st.dim(""),
        }
      else
        litems[#litems + 1] = {
          (it.badge_st or st.cyan)(it.badge or ""),
          it.current and st.session_active(it.label) or st.plain(it.label),
          st.dim(it.detail or ""),
        }
      end
    end
    block.cache.list = mid:list{
      items = litems,
      columns = {
        { width = 5 },
        { title = "Location", width = "auto" },
        { title = "Machine / Info", width = 22 },
      },
      selected = block.cache.sel or 1,
    }
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  foot:hints{
    { key = "j/k", label = "move" },
    { key = "↵", label = "select" },
    { key = "c", label = "custom path" },
    { key = "Esc", label = "close" },
  }
end

local function draw_rail_menu(block, frame)
  local st = ui.styles
  local extra = block.cache.extra or {}
  local row = extra.row or {}
  local top, rest = frame:cut_top(2)

  if block.cache.move_mode then
    top:row(1):print(2, 1, st.project("↪ Move " .. tostring(row.name or "item") .. " to…"))
    top:row(1):print_right(1, st.dim("Esc back "))
  else
    top:row(1):print(2, 1, st.accent("⋯ " .. tostring(row.name or "Actions")))
    top:row(1):print_right(1, st.dim(tostring(row.kind or "") .. " "))
  end
  ui.hline(top:row(2), 1, st.border_focus)

  local mid, foot = rest:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  if block.cache.move_mode then
    local dests = block.cache.move_dests or {}
    block.cache.items = dests
    if (block.cache.sel or 1) > #dests then block.cache.sel = math.max(1, #dests) end
    local litems = {}
    for _, d in ipairs(dests) do
      litems[#litems + 1] = {
        (d.badge_st or st.project)(d.badge or ""),
        st.bold(d.label or ""),
        st.dim(d.detail or ""),
      }
    end
    block.cache.list = mid:list{
      items = litems,
      columns = {
        { width = 5 },
        { title = "Destination", width = "auto" },
        { width = 14 },
      },
      selected = block.cache.sel or 1,
    }
  else
    local actions = build_rail_menu_actions(row)
    block.cache.items = actions
    if (block.cache.sel or 1) > #actions then block.cache.sel = math.max(1, #actions) end
    if #actions == 0 then
      mid:print(2, 2, st.dim("No actions available for this item."))
      block.cache.list = nil
    else
      local litems = {}
      for _, a in ipairs(actions) do
        litems[#litems + 1] = {
          (a.icon_st or st.plain)(" " .. (a.icon or "·")),
          st.bold(a.label),
          st.dim(a.desc or ""),
        }
      end
      block.cache.list = mid:list{
        items = litems,
        columns = {
          { width = 3 },
          { width = 20 },
          { width = "auto" },
        },
        selected = block.cache.sel or 1,
      }
    end
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  foot:hints{
    { key = "j/k", label = "move" },
    { key = "↵", label = block.cache.move_mode and "move here" or "run" },
    { key = "Esc", label = block.cache.move_mode and "back" or "close" },
  }
end

local function draw_plugins(block, frame)
  local st = ui.styles
  local data = block.cache.plugins_data or {}
  local to_apply = tonumber(data.toApply) or 0
  local failing_n = type(data.failing) == "table" and #data.failing or 0

  local top, rest = frame:cut_top(2)
  top:row(1):print(2, 1, st.accent("🧩 Plugins"))
  local right_parts = {}
  if failing_n > 0 then
    right_parts[#right_parts + 1] = { text = tostring(failing_n) .. " failing  ", style = st.err_bold }
  end
  if to_apply > 0 then
    right_parts[#right_parts + 1] = { text = tostring(to_apply) .. " to apply (A) ", style = st.warn_bold }
  else
    right_parts[#right_parts + 1] = { text = "Up to date ", style = st.ok }
  end
  local rw = 0
  for _, rp in ipairs(right_parts) do rw = rw + rex.text.width(rp.text) end
  ui.print_spans(top:row(1), math.max(14, frame.width - rw + 1), 1, right_parts)
  ui.hline(top:row(2), 1, st.border_focus)

  if block.cache.filtering or (block.cache.search_field and block.cache.search_field.text ~= "") then
    local frow
    frow, rest = rest:cut_top(2)
    frow:row(1):print(2, 1, st.accent("/ "))
    local _, ffield = frow:row(1):cut_left(3)
    ffield:field(block.cache.search_field, {
      focused = block.cache.filtering == true,
      placeholder = "Filter plugins…",
    })
    ui.hline(frow:row(2), 1, st.divider)
  end

  local mid, foot = rest:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  local rows = build_plugins_rows(block)
  block.cache.items = rows
  if (block.cache.sel or 1) > #rows then block.cache.sel = math.max(1, #rows) end
  if rows[block.cache.sel or 1] and rows[block.cache.sel or 1].header then
    block.cache.sel = skip_headers(rows, block.cache.sel or 1, 1)
  end

  if not block.cache.plugins_data then
    mid:print(2, 2, st.warn("⠋ Loading plugins…"))
    block.cache.list = nil
  elseif #rows == 0 then
    mid:print(2, 2, st.dim("No matching plugins."))
    block.cache.list = nil
  else
    local litems = {}
    for _, r in ipairs(rows) do
      if r.header then
        litems[#litems + 1] = {
          st.dim("──"),
          st.h3(r.label),
          st.dim(""),
          st.dim(""),
        }
      else
        local p = r.plugin
        local m = p.manifest or {}
        local title = (m.title and m.title ~= "" and m.title) or m.name or p.plugin or "(plugin)"
        local pill, pill_st = plugin_state_pill(p)
        local sw = p.switch
        local sw_str, sw_st
        if not sw then sw_str, sw_st = " · ", st.dim
        elseif sw.kind == "required" then sw_str, sw_st = "REQ", st.dim
        elseif sw.kind == "locked" then sw_str, sw_st = sw.on and "LCK" or "OFF", st.dim
        elseif sw.on then sw_str, sw_st = "[✓]", st.ok_bold
        else sw_str, sw_st = "[ ]", st.dim end
        local desc = (m.description and m.description ~= "" and m.description) or (m.name or p.plugin or "")
        litems[#litems + 1] = {
          sw_st(sw_str),
          st.bold(title),
          pill_st(pill),
          st.dim(desc),
        }
      end
    end
    block.cache.list = mid:list{
      items = litems,
      columns = {
        { width = 4 },
        { title = "Plugin", width = 22 },
        { title = "Status", width = 10 },
        { title = "Description", width = "auto" },
      },
      selected = block.cache.sel or 1,
    }
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  foot:hints{
    { key = "Space/↵", label = "toggle" },
    { key = "A", label = "apply" },
    { key = "U", label = "updates" },
    { key = "/", label = "filter" },
    { key = "Esc/q", label = "close" },
  }
end

local function draw_text_popup(block, frame)
  local st = ui.styles
  local extra = block.cache.extra or {}
  local title = tostring(extra.title or "Summary")
  local body = tostring(extra.body or "")
  if body == "" then
    body = "(No summary text recorded.)"
  end

  local top, rest = frame:cut_top(2)
  top:row(1):print(2, 1, st.accent("≡ " .. title))
  top:row(1):print_right(1, st.dim("Esc to close "))
  ui.hline(top:row(2), 1, st.border_focus)

  local mid, foot = rest:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  local key = tostring(mid.width) .. ":" .. tostring(#body)
  if block.cache.popup_last_key ~= key then
    block.cache.popup_last_key = key
    local lines = transcript.render_markdown(body, math.max(24, mid.width - 2))
    block.cache.popup_view:set_lines(lines, false)
    block.cache.popup_view:scroll_top()
  end
  block.cache.popup_view:draw(mid)

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  foot:hints{
    { key = "j/k", label = "scroll" },
    { key = "y", label = "copy" },
    { key = "Esc/q", label = "close" },
  }
end

local function load_share_data(block)
  local sstate = source_state(block)
  local ws = (block.cache.extra and block.cache.extra.workspace) or sstate.session or ""
  block.cache.share_loading = true
  block:redraw()
  bridge.request("share_list", { workspace = ws, thing = "" }, function(ok, res)
    block.cache.share_loading = false
    if ok and type(res) == "table" then
      block.cache.share_rows = res.rows or {}
      block.cache.share_here = res.here
    else
      set_toast(block, "Could not load access list: " .. tostring(res), true)
    end
    block:redraw()
  end)
end

local function format_until_remaining(epoch_ms)
  if type(epoch_ms) ~= "number" or epoch_ms <= 0 then return "" end
  local rem = math.floor(epoch_ms / 1000) - os.time()
  if rem <= 0 then return "expiring" end
  if rem < 60 then return tostring(rem) .. "s left" end
  if rem < 3600 then return tostring(math.floor(rem / 60)) .. "m left" end
  return tostring(math.floor(rem / 3600)) .. "h left"
end

local function draw_share(block, frame)
  local st = ui.styles
  local sdata = source_session_data(block) or {}
  local presence = sdata.presence or {}
  local elevations = sdata.elevations or {}
  local share_rows = block.cache.share_rows or {}

  local top, rest = frame:cut_top(2)
  top:row(1):print(2, 1, st.accent("👥 Share, Presence & Elevations"))
  top:row(1):print_right(1, st.dim("Esc to close "))
  ui.hline(top:row(2), 1, st.border_focus)

  local mid, foot = rest:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  -- 1. Who is here
  local here_h = 3
  local here_area, after_here = mid:cut_top(here_h)
  local p_list = (type(block.cache.share_here) == "table" and #block.cache.share_here > 0)
    and block.cache.share_here
    or (presence.first or {})
  local p_count = math.max(tonumber(presence.count) or 0, #p_list)
  here_area:print(2, 1, st.h3("Who is here (" .. tostring(p_count) .. ")"))
  if #p_list == 0 then
    here_area:print(4, 2, st.dim(p_count > 0 and (tostring(p_count) .. " active") or "Just you"))
  else
    local names = {}
    for _, p in ipairs(p_list) do
      if p and p.name and p.name ~= "" then names[#names + 1] = p.name end
    end
    local more = p_count > #names and (" +" .. tostring(p_count - #names) .. " more") or ""
    ui.print_spans(here_area, 4, 2, {
      { text = "● ", style = st.ok },
      { text = table.concat(names, ", "), style = st.plain },
      { text = more, style = st.dim },
    }, here_area.width - 1)
  end

  -- 2. Active Admin Elevations
  local elev_h = (#elevations > 0) and math.min(6, #elevations + 3) or 3
  local elev_area, roles_area = after_here:cut_top(elev_h)
  elev_area:print(2, 1, (#elevations > 0 and st.warn_bold or st.h3)("⚡ Active Admin Elevations (" .. tostring(#elevations) .. ")"))
  block.cache.items = elevations
  if #elevations == 0 then
    elev_area:print(4, 2, st.dim("None — agent has standard workspace permissions."))
    block.cache.list = nil
  else
    if (block.cache.sel or 1) > #elevations then block.cache.sel = math.max(1, #elevations) end
    local _, elev_list_area = elev_area:cut_top(1)
    local eitems = {}
    for _, ev in ipairs(elevations) do
      local place = (ev.place and ev.place ~= "" and ev.place) or tostring(ev.at or "workspace")
      local rem = format_until_remaining(ev.until_ms or ev["until"])
      eitems[#eitems + 1] = {
        st.warn_bold("⚡"),
        st.bold(place),
        st.dim("by " .. tostring(ev.by or "—")),
        st.warn(rem),
        ev.takeBack and st.err("[t] revoke") or st.dim(""),
      }
    end
    block.cache.list = elev_list_area:list{
      items = eitems,
      columns = {
        { width = 3 },
        { width = "auto" },
        { width = 14 },
        { width = 10 },
        { width = 11 },
      },
      selected = block.cache.sel or 1,
    }
  end

  -- 3. Access / Roles
  if roles_area.height >= 2 then
    roles_area:print(2, 1, st.h3("Access & Roles (" .. tostring(#share_rows) .. ")"))
    local _, rbody = roles_area:cut_top(1)
    if block.cache.share_loading then
      rbody:print(4, 1, st.warn("⠋ Loading access list…"))
    elseif #share_rows == 0 then
      rbody:print(4, 1, st.dim("No shared roles listed."))
    else
      local ritems = {}
      for _, r in ipairs(share_rows) do
        local nm = (r.name and r.name ~= "" and r.name) or tostring(r.partyKey or "Party")
        local role = tostring(r.role or "—")
        local role_st = (role == "admin" and st.warn_bold) or (role == "editor" and st.ok) or st.cyan
        local origin = r.owner and "owner" or (r.rowHere and "here" or "inherited")
        ritems[#ritems + 1] = {
          st.plain("  " .. nm),
          role_st(role),
          st.dim(origin),
        }
      end
      rbody:list{
        items = ritems,
        columns = {
          { title = "Party", width = "auto" },
          { title = "Role", width = 12 },
          { title = "Scope", width = 12 },
        },
        selected = 0,
      }
    end
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  local h = {
    { key = "r", label = "refresh" },
    { key = "Esc/q", label = "close" },
  }
  if #elevations > 0 then
    table.insert(h, 1, { key = "t", label = "take back" })
    table.insert(h, 1, { key = "j/k", label = "select" })
  end
  foot:hints(h)
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.modal",
    title = "Pi Roam Floating Modal",
    description = "Native Rex floating window for Pi Roam Model Picker, + Add Pane, Global Search, Context/Cost Figures, Subagents, Inbox, Steps Inspector, Location Picker, Rail Actions, and Plugins Manager.",
    options = {
      type = "object",
      properties = {
        kind = { type = "string", description = "model, add_pane, search, figures, subagents, inbox, steps, location, rail_menu, or plugins." },
        source_block_id = { type = "string" },
      },
    },
    create = function(block)
      local spec = hub.take_pending_spec() or {}
      local opts = block.options or {}
      block.cache.kind = opts.kind or spec.kind or "search"
      block.cache.source_block_id = opts.source_block_id or spec.source_block_id
      block.cache.extra = spec.extra or {}
      block.cache.sel = 1
      block.cache.search_field = rex.tui.field()
      block.cache.remote_hits = {}
      block.cache.items = {}
      block.cache.filtering = false
      block.cache.move_mode = false
      block.cache.steps_focus = "list"
      block.cache.steps_view = transcript.new({ follow_tail = false })
      block.cache.popup_view = transcript.new({ follow_tail = false })

      local lbl = spec.label or M.LABELS[block.cache.kind] or "Pi Roam"
      block:set_title(lbl)
      hub.register_modal(block)

      if block.cache.kind == "model" then
        init_model_modal(block)
      elseif block.cache.kind == "location" then
        init_location_modal(block)
      elseif block.cache.kind == "steps" then
        local steps = build_steps_list(block)
        local init_sel = tonumber(block.cache.extra and block.cache.extra.initial_sel)
        if init_sel and #steps > 0 then
          block.cache.sel = math.max(1, math.min(#steps, init_sel))
        elseif #steps > 0 then
          block.cache.sel = #steps
        end
      elseif block.cache.kind == "share" then
        load_share_data(block)
      elseif block.cache.kind == "inbox" then
        bridge.on_inbox("modal:" .. block.id, function()
          block:redraw()
        end)
      elseif block.cache.kind == "plugins" then
        local sub_id = "modal-plugins:" .. block.id
        block.cache.plugins_sub = sub_id
        bridge.subscribe(sub_id, "plugins", {}, function(_, data)
          block.cache.plugins_data = data
          block:redraw()
        end)
      end
      block:redraw()
      block:after(0.05, function()
        block:redraw()
      end)
    end,
    close = function(block)
      if block.cache.plugins_sub then
        bridge.unsubscribe(block.cache.plugins_sub)
        block.cache.plugins_sub = nil
      end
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
        elseif block.cache.kind == "plugins" then
          block.cache.filtering = true
          pcall(function() block.cache.search_field:insert(clean) end)
          block.cache.sel = 1
          block:redraw()
        end
      end,
      mouse = function(block, ev)
        if not ev then return end
        local kind = ev.kind or ev.action or ev.type or ""
        local btn = ev.button
        local mkind = block.cache.kind

        if (mkind == "steps" or mkind == "text_popup") and (kind == "scroll" or btn == "wheel_up" or btn == "wheel_down") then
          local delta = tonumber(ev.delta) or (btn == "wheel_up" and -3 or (btn == "wheel_down" and 3 or 0))
          local target_view = (mkind == "text_popup") and block.cache.popup_view or block.cache.steps_view
          if delta ~= 0 and target_view then
            target_view:scroll_by(delta)
            block:redraw()
          end
          return
        end

        if kind ~= "press" or (btn ~= nil and btn ~= "left") then return end
        local x, y = tonumber(ev.x) or 0, tonumber(ev.y) or 0

        if mkind == "figures" then
          close_self(block)
          return
        end

        if mkind == "steps" and block.cache.steps_detail_y and y >= block.cache.steps_detail_y then
          block.cache.steps_focus = "detail"
          block:redraw()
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
            local it = (block.cache.items or {})[idx]
            if it and it.header then return end
            block.cache.sel = idx
            if mkind == "model" then
              execute_model_choice(block, (block.cache.filtered_models or {})[idx])
            elseif mkind == "add_pane" then
              execute_add_pane_choice(block, it)
            elseif mkind == "search" then
              execute_search_item(block, it)
            elseif mkind == "subagents" then
              execute_subagent_choice(block, it, false)
            elseif mkind == "location" then
              execute_location_choice(block, it)
            elseif mkind == "rail_menu" then
              execute_rail_menu_action(block, it)
            elseif mkind == "plugins" then
              toggle_selected_plugin(block)
            elseif mkind == "steps" then
              block.cache.steps_focus = "list"
              block.cache.steps_last_key = nil
              block:redraw()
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
        if mkind == "rail_menu" and block.cache.move_mode then
          block.cache.move_mode = false
          block.cache.sel = 1
          block:redraw()
          return
        end
        if mkind == "plugins" and block.cache.filtering then
          block.cache.filtering = false
          block.cache.search_field.text = ""
          block.cache.sel = 1
          block:redraw()
          return
        end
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

      if mkind == "plugins" and block.cache.filtering then
        if k == "down" or k == "ctrl+j" or (ev and ev.ctrl and k == "j") then
          move_sel(block, 1)
        elseif k == "up" or k == "ctrl+k" or (ev and ev.ctrl and k == "k") then
          move_sel(block, -1)
        elseif k == "enter" then
          block.cache.filtering = false
          block:redraw()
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

      if ch == "q" then
        close_self(block)
        return
      end

      if mkind == "text_popup" then
        if ch == "y" then
          if block.cache.popup_view then
            block:copy(block.cache.popup_view:plain_text())
            set_toast(block, "Copied text")
          end
        elseif block.cache.popup_view and block.cache.popup_view:handle_key(ev) then
          block:redraw()
        end
        return
      end

      if mkind == "share" then
        local sdata = source_session_data(block) or {}
        local elevs = sdata.elevations or {}
        if ch == "j" or k == "down" then
          move_sel(block, 1)
        elseif ch == "k" or k == "up" then
          move_sel(block, -1)
        elseif ch == "r" then
          load_share_data(block)
        elseif ch == "t" then
          local sel_ev = elevs[block.cache.sel or 1]
          if not sel_ev then
            set_toast(block, "No active elevation selected", true)
          elseif sel_ev.takeBack == false then
            set_toast(block, "You cannot revoke this elevation", true)
          else
            local sstate = source_state(block)
            bridge.request("take_back_elevation", {
              session = sstate.session,
              targetWorkspace = sel_ev.at,
            }, function(ok, err)
              set_toast(block, ok and ("Revoked elevation for " .. tostring(sel_ev.place or sel_ev.at)) or ("Revoke failed: " .. tostring(err)), not ok)
            end)
          end
        end
        return
      end

      if mkind == "steps" then
        if k == "tab" then
          block.cache.steps_focus = (block.cache.steps_focus == "detail") and "list" or "detail"
          block:redraw()
        elseif ch == "y" then
          if block.cache.steps_view then
            block:copy(block.cache.steps_view:plain_text())
            set_toast(block, "Copied step details")
          end
        elseif block.cache.steps_focus == "detail" then
          if block.cache.steps_view and block.cache.steps_view:handle_key(ev) then
            block:redraw()
          end
        else
          if ch == "j" or k == "down" then
            move_sel(block, 1)
          elseif ch == "k" or k == "up" then
            move_sel(block, -1)
          elseif k == "enter" then
            block.cache.steps_focus = "detail"
            block:redraw()
          elseif k == "ctrl+d" or (ev and ev.ctrl and k == "d")
            or k == "ctrl+u" or (ev and ev.ctrl and k == "u")
            or k == "pagedown" or k == "page_down"
            or k == "pageup" or k == "page_up"
          then
            if block.cache.steps_view and block.cache.steps_view:handle_key(ev) then
              block:redraw()
            end
          end
        end
        return
      end

      if mkind == "location" then
        local items = build_location_items(block)
        if ch == "j" or k == "down" then
          move_sel(block, 1)
        elseif ch == "k" or k == "up" then
          move_sel(block, -1)
        elseif ch == "c" then
          execute_location_choice(block, items[#items])
        elseif k == "enter" then
          execute_location_choice(block, items[block.cache.sel or 1])
        end
        return
      end

      if mkind == "rail_menu" then
        local items = block.cache.move_mode and (block.cache.move_dests or {}) or build_rail_menu_actions(block.cache.extra and block.cache.extra.row)
        if ch == "j" or k == "down" then
          move_sel(block, 1)
        elseif ch == "k" or k == "up" then
          move_sel(block, -1)
        elseif k == "enter" then
          execute_rail_menu_action(block, items[block.cache.sel or 1])
        end
        return
      end

      if mkind == "plugins" then
        if ch == "j" or k == "down" then
          move_sel(block, 1)
        elseif ch == "k" or k == "up" then
          move_sel(block, -1)
        elseif ch == "/" then
          block.cache.filtering = true
          block:redraw()
        elseif k == "space" or ch == " " or k == "enter" then
          toggle_selected_plugin(block)
        elseif ch == "A" then
          set_toast(block, "Applying plugin changes…")
          bridge.request("plugin_apply", {}, function(ok, res)
            if not ok then
              set_toast(block, "Apply failed: " .. tostring(res), true)
            else
              set_toast(block, "Applied plugin changes")
            end
          end)
        elseif ch == "U" then
          set_toast(block, "Checking for plugin updates…")
          bridge.request("plugin_check_updates", {}, function(ok, res)
            if not ok then
              set_toast(block, "Update check failed: " .. tostring(res), true)
            else
              set_toast(block, "Checked for updates")
            end
          end)
        end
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
      elseif mkind == "steps" then draw_steps(block, frame)
      elseif mkind == "location" then draw_location(block, frame)
      elseif mkind == "rail_menu" then draw_rail_menu(block, frame)
      elseif mkind == "plugins" then draw_plugins(block, frame)
      elseif mkind == "text_popup" then draw_text_popup(block, frame)
      elseif mkind == "share" then draw_share(block, frame)
      else draw_search(block, frame) end
    end,
  }
end

return M
