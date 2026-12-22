-- Picker modals for `com.enkelm.piroam.modal`:
--   model | location | project | add_pane | rail_menu | context_menu

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local THINKING_LEVELS = { "off", "minimal", "low", "medium", "high", "xhigh", "max" }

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

local function cycle_thinking(block)
  local cur = block.cache.thinking or "medium"
  local idx = 4
  for i, lvl in ipairs(THINKING_LEVELS) do
    if lvl == cur then idx = (i % #THINKING_LEVELS) + 1 break end
  end
  block.cache.thinking = THINKING_LEVELS[idx]
  block:redraw()
end

local function build_rail_menu_actions(row)
  local st = ui.styles
  if not row then return {} end
  local browser_lbl = ui.browser_label()
  local out = {}
  if row.kind == "session" then
    out[#out + 1] = { id = "open",          icon = "▸", icon_st = st.accent,     label = "Open in Main",             desc = "Switch workspace to session" }
    out[#out + 1] = { id = "open_split",    icon = "⊞", icon_st = st.cyan,       label = "Open in Split",            desc = "Open beside current pane" }
    out[#out + 1] = { id = "open_browser",  icon = "◎", icon_st = st.accent,     label = "Open in Embedded Browser", desc = "Open in " .. browser_lbl .. " split" }
    out[#out + 1] = { id = "open_external", icon = "↗", icon_st = st.link,       label = "Open in External Browser", desc = "Open via rex open" }
    out[#out + 1] = { id = "pin",           icon = "★", icon_st = st.pin_star,   label = row.pinned and "Unpin Session" or "Pin Session", desc = "Toggle Pinned section" }
    out[#out + 1] = { id = "rename",        icon = "✎", icon_st = st.plain,      label = "Rename…",                  desc = "Change session title" }
    out[#out + 1] = { id = "move",          icon = "↪", icon_st = st.project,    label = "Move to project…",         desc = "Move under Root or another Project" }
    out[#out + 1] = { id = "settings",      icon = "⚙", icon_st = st.thing,      label = "Session Settings",         desc = "Inspect Things & defaults" }
    out[#out + 1] = { id = "archive",       icon = "▤", icon_st = st.warn,       label = "Archive",                  desc = "Move to Archive fold" }
    out[#out + 1] = { id = "delete",        icon = "✕", icon_st = st.err_bold,   label = "Delete…",                  desc = "Permanently remove session" }
  elseif row.kind == "project" then
    out[#out + 1] = { id = "toggle_exp", icon = row.expanded and "▾" or "▸", icon_st = st.project, label = row.expanded and "Collapse Project" or "Expand Project", desc = "Toggle children in Rail" }
    out[#out + 1] = { id = "new_sess",   icon = "+", icon_st = st.new_action, label = "New Session in Project", desc = "Start a session in this project" }
    out[#out + 1] = { id = "settings",   icon = "⚙", icon_st = st.thing,      label = "Project Settings",   desc = "Inspect project Things" }
    out[#out + 1] = { id = "rename",     icon = "✎", icon_st = st.plain,      label = "Rename…",            desc = "Change project name" }
    out[#out + 1] = { id = "move",       icon = "↪", icon_st = st.project,    label = "Move to project…",   desc = "Move under Root or another Project" }
    out[#out + 1] = { id = "archive",    icon = "▤", icon_st = st.warn,       label = "Archive",            desc = "Archive project & sessions" }
    out[#out + 1] = { id = "delete",     icon = "✕", icon_st = st.err_bold,   label = "Delete…",            desc = "Permanently remove project" }
  elseif row.kind == "thing" then
    if row.raw and row.raw.isRexWidget then
      out[#out + 1] = { id = "open_rex_widget", icon = "⊞", icon_st = st.ok_bold, label = "Open as TUI Widget", desc = "Interactive Rex TUI split" }
    end
    out[#out + 1] = { id = "open",       icon = "▸", icon_st = st.accent,     label = "Inspect / Edit",     desc = "Open Thing in Main" }
    out[#out + 1] = { id = "open_split", icon = "⊞", icon_st = st.cyan,       label = "Open in Split",      desc = "Open Thing in new split" }
    if ui.is_web_thing_kind(row.thing_kind) then
      out[#out + 1] = { id = "open_browser",  icon = "◎", icon_st = st.accent, label = "Open in Embedded Browser", desc = "Open in " .. browser_lbl .. " split" }
      out[#out + 1] = { id = "open_external", icon = "↗", icon_st = st.link,   label = "Open in External Browser", desc = "Open via rex open" }
    end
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

local function build_rail_global_actions()
  local st = ui.styles
  return {
    { id = "new_session",     icon = "+", icon_st = st.new_action,    label = "+ New Session",      desc = "Start a new session" },
    { id = "new_project",     icon = "▸", icon_st = st.project,       label = "New Project",        desc = "Create project workspace" },
    { id = "new_thing",       icon = "≡", icon_st = st.thing,         label = "New Thing",          desc = "Create doc or instructions" },
    { id = "search",          icon = "⌕", icon_st = st.search_action, label = "Search Pi Roam",     desc = "Search workspace" },
    { id = "inbox",           icon = "▲", icon_st = st.warn_bold,     label = "Inbox",              desc = "Requests & notifications" },
    { id = "cycle_things",    icon = "≡", icon_st = st.cyan,          label = "Cycle Things Layer", desc = "Toggle off / doc / all" },
    { id = "plugins",         icon = "❖", icon_st = st.accent,        label = "Plugins",            desc = "Manage plugins" },
    { id = "global_settings", icon = "⚙", icon_st = st.dim,           label = "Global Settings",    desc = "Global Things & defaults" },
    { id = "reconnect",       icon = "↻", icon_st = st.ok,            label = "Reconnect Bridge",   desc = "Restart bridge connection" },
  }
end

local function build_context_menu_items(extra)
  local st = ui.styles
  extra = extra or {}
  local mode = extra.mode or "chat"
  local items = {}

  if mode == "chat" then
    local thit = extra.transcript_hit
    if type(thit) == "table" then
      if thit.kind == "steps" then
        items[#items + 1] = { id = "inspect_step", icon = "⚙", icon_st = st.accent, label = "Inspect Tool Step", desc = "Open step in inspector" }
      elseif thit.kind == "compaction" then
        items[#items + 1] = { id = "view_compaction", icon = "▤", icon_st = st.accent, label = "View Compaction Summary", desc = "Read full summary" }
      elseif thit.kind == "file" and thit.path then
        items[#items + 1] = { id = "quick_look_file", icon = "◈", icon_st = st.accent, label = "Quick Look File", desc = ui.short_path(thit.path) }
      end
    end
    items[#items + 1] = { id = "add_pane",     icon = "+", icon_st = st.plus_action, label = "+ Add Pane (^N)",            desc = "Files, terminal, git, widgets" }
    items[#items + 1] = { id = "model",        icon = "◈", icon_st = st.model_name,  label = "Choose Model (^P)",          desc = "Switch model & thinking" }
    items[#items + 1] = { id = "location",     icon = "⌖", icon_st = st.location,    label = "Working Folder (^W)",        desc = "Change folder or machine" }
    items[#items + 1] = { id = "steps",        icon = "≡", icon_st = st.cyan,        label = "Steps Inspector",            desc = "Inspect tool calls" }
    items[#items + 1] = { id = "info",         icon = "i", icon_st = st.thing,       label = "Session Info",               desc = "Overview, trace & usage" }
    items[#items + 1] = { id = "changes",      icon = "±", icon_st = st.warn_bold,   label = "Git Changes",                desc = "VCS diffs & review" }
    items[#items + 1] = { id = "terminal",     icon = ">", icon_st = st.ok_bold,     label = "Open Terminal (^T)",         desc = "Attach or open PTY" }
    items[#items + 1] = { id = "files",        icon = "⊞", icon_st = st.cyan,        label = "Open Files",                 desc = "Native Rex File Browser" }
    items[#items + 1] = { id = "share",        icon = "◎", icon_st = st.link,        label = "Share & Presence",           desc = "Share link & presence" }
    items[#items + 1] = { id = "compose_nvim", icon = "✎", icon_st = st.plain,       label = "Edit Prompt in Neovim (^E)", desc = "Compose multiline prompt" }
    items[#items + 1] = { id = "toggle_mode",  icon = "⇄", icon_st = st.model_think, label = "Toggle Chat Mode (^G)",      desc = "Switch Pi / People mode" }
    items[#items + 1] = { id = "focus_rail",   icon = "◂", icon_st = st.dim,         label = "Jump to Sidebar (^B)",       desc = "Focus Left Rail" }
  elseif mode == "start" then
    items[#items + 1] = { id = "project",      icon = "▸", icon_st = st.project,       label = "Choose Project (^K)",        desc = "Select target project" }
    items[#items + 1] = { id = "model",        icon = "◈", icon_st = st.model_name,    label = "Choose Model (^P)",          desc = "Select model & thinking" }
    items[#items + 1] = { id = "location",     icon = "⌖", icon_st = st.location,      label = "Working Folder (^W)",        desc = "Choose folder or machine" }
    items[#items + 1] = { id = "compose_nvim", icon = "✎", icon_st = st.plain,         label = "Edit Prompt in Neovim (^E)", desc = "Compose multiline prompt" }
    items[#items + 1] = { id = "search",       icon = "⌕", icon_st = st.search_action, label = "Search Pi Roam",             desc = "Search workspace" }
    items[#items + 1] = { id = "home",         icon = "π", icon_st = st.pi_brand,      label = "Home",                       desc = "Open Pi Roam Home" }
    items[#items + 1] = { id = "focus_rail",   icon = "◂", icon_st = st.dim,           label = "Jump to Sidebar (^B)",       desc = "Focus Left Rail" }
  elseif mode == "widget" then
    items[#items + 1] = { id = "widget_send",  icon = "▸", icon_st = st.send_ok, label = "Send Values to Pi (S)", desc = "Flush & notify Pi" }
    items[#items + 1] = { id = "widget_nvim",  icon = "✎", icon_st = st.cyan,    label = "Edit in Neovim (E)",    desc = "Edit widget markdown" }
    items[#items + 1] = { id = "widget_raw",   icon = "≡", icon_st = st.thing,   label = "Open Raw Thing (M)",    desc = "Inspect raw document" }
    items[#items + 1] = { id = "focus_rail",   icon = "◂", icon_st = st.dim,     label = "Jump to Sidebar (^B)",  desc = "Focus Left Rail" }
    items[#items + 1] = { id = "close_split",  icon = "✕", icon_st = st.err,     label = "Close Split (q)",       desc = "Close this pane" }
  elseif mode == "thing" then
    local browser_lbl = ui.browser_label()
    if extra.has_rex_widget then
      items[#items + 1] = { id = "thing_rex_widget", icon = "⊞", icon_st = st.ok_bold, label = "Open as TUI Widget (W)", desc = "Interactive Rex TUI split" }
    end
    if extra.is_web then
      items[#items + 1] = { id = "thing_browser",  icon = "◎", icon_st = st.accent, label = "Open in Embedded Browser (B)", desc = browser_lbl .. " split" }
      items[#items + 1] = { id = "thing_external", icon = "↗", icon_st = st.link,   label = "Open in External Browser (O)", desc = "Open via rex open" }
    end
    if extra.can_edit_nvim then
      items[#items + 1] = { id = "thing_nvim", icon = "✎", icon_st = st.cyan, label = "Edit in Neovim (E)", desc = "Edit with auto-sync" }
    end
    items[#items + 1] = { id = "focus_rail",  icon = "◂", icon_st = st.dim, label = "Jump to Sidebar (^B)", desc = "Focus Left Rail" }
    items[#items + 1] = { id = "close_split", icon = "✕", icon_st = st.err, label = "Close Split (q)",      desc = "Close this pane" }
  end

  return items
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

function M.new(ctx)
  local set_toast = ctx.set_toast
  local close_self = ctx.close_self
  local source_main = ctx.source_main
  local source_session_data = ctx.source_session_data
  local source_state = ctx.source_state
  local toast_workspace = ctx.toast_workspace
  local skip_headers = ctx.skip_headers

  -- 1. Model picker ----------------------------------------------------------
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

  local model = {
    init = function(block)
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
    end,
    move = function(block, delta)
      local count = #filter_models(block.cache.models, block.cache.search_field.text)
      if count <= 0 then return end
      block.cache.sel = math.max(1, math.min(count, (block.cache.sel or 1) + delta))
      block:redraw()
    end,
    paste = function(block, clean)
      pcall(function() block.cache.search_field:insert(clean) end)
      block.cache.sel = 1
      block:redraw()
    end,
    mouse = function(block, x, y)
      if block.cache.thinking_hit then
        local h = block.cache.thinking_hit
        if y == h.y and x >= h.x1 and x <= h.x2 then
          cycle_thinking(block)
          return true
        end
      end
      return false
    end,
    activate_row = function(block, idx)
      execute_model_choice(block, (block.cache.filtered_models or {})[idx])
    end,
    key = function(block, ev, k)
      if k == "down" or k == "ctrl+j" or (ev and ev.ctrl and k == "j") then
        local count = #filter_models(block.cache.models, block.cache.search_field.text)
        if count > 0 then
          block.cache.sel = math.max(1, math.min(count, (block.cache.sel or 1) + 1))
          block:redraw()
        end
      elseif k == "up" or k == "ctrl+k" or (ev and ev.ctrl and k == "k") then
        local count = #filter_models(block.cache.models, block.cache.search_field.text)
        if count > 0 then
          block.cache.sel = math.max(1, math.min(count, (block.cache.sel or 1) - 1))
          block:redraw()
        end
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
    end,
    draw = function(block, frame)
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
    end,
  }

  -- 2. Location picker -------------------------------------------------------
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

  local location = {
    init = function(block)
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
    end,
    move = function(block, delta)
      local items = build_location_items(block)
      block.cache.sel = skip_headers(items, block.cache.sel or 1, delta)
      block:redraw()
    end,
    activate_row = function(block, _, it)
      execute_location_choice(block, it)
    end,
    key = function(block, _, k, ch)
      local items = build_location_items(block)
      if ch == "j" or k == "down" then
        block.cache.sel = skip_headers(items, block.cache.sel or 1, 1)
        block:redraw()
      elseif ch == "k" or k == "up" then
        block.cache.sel = skip_headers(items, block.cache.sel or 1, -1)
        block:redraw()
      elseif ch == "c" then
        execute_location_choice(block, items[#items])
      elseif k == "enter" then
        execute_location_choice(block, items[block.cache.sel or 1])
      end
    end,
    draw = function(block, frame)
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
    end,
  }

  -- 3. + Add Pane picker -----------------------------------------------------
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
    local browser_lbl = ui.browser_label()
    for _, th in ipairs(data.things or {}) do
      if not th.hidden and th.kind == "pi.markdown-documents.document" and th.isRexWidget == true then
        items[#items + 1] = {
          id = "open_rex_widget",
          thing = th,
          num = "⊞",
          num_st = st.ok_bold,
          label = "TUI Widget: " .. (th.widgetTitle or th.name or "(widget)"),
          desc = "Interactive Rex TUI split",
        }
      end
    end
    for _, th in ipairs(data.things or {}) do
      if not th.hidden then
        if th.kind == "pi.html-widgets.widget" then
          items[#items + 1] = {
            id = "open_web_thing",
            thing = th,
            num = "◈",
            num_st = st.thing,
            label = "Widget: " .. (th.name or "(widget)"),
            desc = "Browser split (" .. browser_lbl .. ")",
          }
        elseif th.kind == "pi.canvas.board" then
          items[#items + 1] = {
            id = "open_web_thing",
            thing = th,
            num = "◫",
            num_st = st.cyan,
            label = "Canvas: " .. (th.name or "(board)"),
            desc = "Browser split (" .. browser_lbl .. ")",
          }
        elseif ui.is_content_kind(th.kind) and not th.isRexWidget then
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
    end
    items[#items + 1] = {
      id = "create_demo_widget",
      num = "⊞",
      num_st = st.accent,
      label = "TUI Widget: Create Demo Controls",
      desc = "Create & open interactive demo widget",
    }
    items[#items + 1] = {
      id = "install_widget_guide",
      num = "✦",
      num_st = st.ok,
      label = "TUI Widget: Install Pi Widget Guide",
      desc = "Teach Pi the rex-widget & browser format",
    }
    items[#items + 1] = {
      id = "browser_session",
      num = "◎",
      num_st = st.accent,
      label = "Browser: Open Session Web View",
      desc = "Open session in " .. browser_lbl,
    }
    items[#items + 1] = {
      id = "browser_signin",
      num = "✦",
      num_st = st.warn_bold,
      label = "Browser: Sign in Embedded Browser",
      desc = "One-time owner link (" .. browser_lbl .. ")",
    }
    return items
  end

  local function filter_add_pane_items(items, query)
    local q = (query or ""):lower():match("^%s*(.-)%s*$")
    if q == "" then return items or {} end
    local tokens = {}
    for tok in q:gmatch("%S+") do tokens[#tokens + 1] = tok end
    local out = {}
    local pending_header = nil
    for _, it in ipairs(items or {}) do
      if it.header then
        pending_header = it
      else
        local hay = (tostring(it.label or "") .. " " .. tostring(it.desc or "") .. " " .. tostring(it.id or "")):lower()
        local ok = true
        for _, tok in ipairs(tokens) do
          if not hay:find(tok, 1, true) then ok = false break end
        end
        if ok then
          if pending_header then
            out[#out + 1] = pending_header
            pending_header = nil
          end
          out[#out + 1] = it
        end
      end
    end
    return out
  end

  local function execute_add_pane_choice(block, item)
    if not item or item.header then return end
    local main_entry = source_main(block)
    close_self(block)
    if main_entry and main_entry.actions and main_entry.actions.execute_add_pane then
      hub.defer_on_workspace(function()
        main_entry.actions.execute_add_pane(item)
      end)
    end
  end

  local add_pane = {
    init = function(block)
      local items = build_add_pane_items(block)
      block.cache.sel = skip_headers(items, 0, 1)
    end,
    esc = function(block)
      if (block.cache.search_field.text or "") ~= "" then
        block.cache.search_field.text = ""
        block.cache.sel = skip_headers(build_add_pane_items(block), 0, 1)
        block:redraw()
        return true
      end
      return false
    end,
    move = function(block, delta)
      local items = filter_add_pane_items(build_add_pane_items(block), block.cache.search_field.text)
      if #items <= 0 then return end
      block.cache.sel = skip_headers(items, block.cache.sel or 1, delta)
      block:redraw()
    end,
    paste = function(block, clean)
      pcall(function() block.cache.search_field:insert(clean) end)
      local items = filter_add_pane_items(build_add_pane_items(block), block.cache.search_field.text)
      block.cache.sel = skip_headers(items, 0, 1)
      block:redraw()
    end,
    activate_row = function(block, _, it)
      execute_add_pane_choice(block, it)
    end,
    key = function(block, ev, k)
      local items = filter_add_pane_items(build_add_pane_items(block), block.cache.search_field.text)
      if k == "down" or k == "ctrl+j" or (ev and ev.ctrl and k == "j") then
        if #items > 0 then
          block.cache.sel = skip_headers(items, block.cache.sel or 1, 1)
          block:redraw()
        end
      elseif k == "up" or k == "ctrl+k" or (ev and ev.ctrl and k == "k") then
        if #items > 0 then
          block.cache.sel = skip_headers(items, block.cache.sel or 1, -1)
          block:redraw()
        end
      elseif k == "enter" then
        execute_add_pane_choice(block, items[block.cache.sel or 1])
      else
        local prev = block.cache.search_field.text or ""
        block.cache.search_field:key(ev)
        if (block.cache.search_field.text or "") ~= prev then
          local next_items = filter_add_pane_items(build_add_pane_items(block), block.cache.search_field.text)
          block.cache.sel = skip_headers(next_items, 0, 1)
        end
        block:redraw()
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local top, rest = frame:cut_top(2)
      top:row(1):print(2, 1, st.plus_action("+ Add Pane to Session"))
      top:row(1):print_right(1, st.dim("Esc to close "))
      ui.hline(top:row(2), 1, st.border_focus)

      local srow, after_s = rest:cut_top(2)
      srow:row(1):print(2, 1, st.accent("⌕ "))
      local _, sfield = srow:row(1):cut_left(3)
      sfield:field(block.cache.search_field, {
        focused = true,
        placeholder = "Filter panes (files, terminal, git, widget…)",
      })
      if (block.cache.search_field.text or "") == "" then
        ui.print_spans(sfield, 2, 1, {
          { text = "Filter panes (files, terminal, git, widget…)", style = st.dim },
        })
      end
      ui.hline(srow:row(2), 1, st.divider)

      local mid, foot = after_s:cut_bottom(1)
      local items = filter_add_pane_items(build_add_pane_items(block), block.cache.search_field.text)
      block.cache.items = items
      if #items == 0 then
        mid:print(2, 2, st.dim("No matching panes."))
        block.cache.list = nil
      else
        if (block.cache.sel or 1) > #items or (block.cache.sel or 1) < 1 then
          block.cache.sel = skip_headers(items, 0, 1)
        elseif items[block.cache.sel] and items[block.cache.sel].header then
          block.cache.sel = skip_headers(items, block.cache.sel, 1)
        end

        local litems = {}
        for _, it in ipairs(items) do
          if it.header then
            litems[#litems + 1] = {
              st.dim("──"),
              st.dim(it.label or ""),
              st.dim(""),
            }
          else
            litems[#litems + 1] = {
              (it.num_st or st.bold)(" " .. tostring(it.num or "·")),
              st.bold(it.label),
              st.dim(it.desc),
            }
          end
        end
        block.cache.list = mid:list{
          items = litems,
          columns = {
            { width = 3 },
            { width = 36 },
            { width = "auto" },
          },
          selected = block.cache.sel or 1,
        }
      end
      foot:hints{
        { key = "Type", label = "filter" },
        { key = "↑↓/^J^K", label = "move" },
        { key = "↵", label = "open split" },
        { key = "Esc", label = "close" },
      }
    end,
  }

  -- 3b. Project picker (for Start screen) ------------------------------------
  local function build_project_items()
    local st = ui.styles
    local data = hub.rail_data or {}
    local workspaces = data.workspaces or {}

    local items = {
      {
        none = true,
        workspace = "",
        name = "(Without a project)",
        badge = "ROOT",
        badge_st = st.dim,
        detail = "Top-level session",
      },
    }

    local seen = {}
    local function visit(ws_id, parent_path)
      local ws = workspaces[ws_id]
      if not ws then return end
      local projs = {}
      for _, ch in ipairs(ws.children or {}) do
        if not (ch.leaf == true or ch.kind == "pi.sessions.session") and ch.workspace and not seen[ch.workspace] then
          projs[#projs + 1] = ch
        end
      end
      table.sort(projs, function(a, b)
        return (a.name or ""):lower() < (b.name or ""):lower()
      end)
      for _, pr in ipairs(projs) do
        seen[pr.workspace] = true
        local pname = pr.name or "(project)"
        items[#items + 1] = {
          workspace = pr.workspace,
          name = pname,
          badge = "PROJ",
          badge_st = st.project,
          detail = parent_path ~= "" and ("in " .. parent_path) or "Project",
        }
        visit(pr.workspace, parent_path ~= "" and (parent_path .. " / " .. pname) or pname)
      end
    end

    visit("", "")

    -- Also catch any container children in other cached workspace entries not reachable from ""
    local extras = {}
    for _, ws in pairs(workspaces) do
      for _, ch in ipairs(ws.children or {}) do
        if not (ch.leaf == true or ch.kind == "pi.sessions.session") and ch.workspace and not seen[ch.workspace] then
          seen[ch.workspace] = true
          extras[#extras + 1] = ch
        end
      end
    end
    table.sort(extras, function(a, b)
      return (a.name or ""):lower() < (b.name or ""):lower()
    end)
    for _, pr in ipairs(extras) do
      items[#items + 1] = {
        workspace = pr.workspace,
        name = pr.name or "(project)",
        badge = "PROJ",
        badge_st = st.project,
        detail = "Project",
      }
    end

    return items
  end

  local function filter_project_items(items, query)
    local q = (query or ""):lower():match("^%s*(.-)%s*$")
    if q == "" then return items or {} end
    local tokens = {}
    for tok in q:gmatch("%S+") do tokens[#tokens + 1] = tok end
    local out = {}
    for _, it in ipairs(items or {}) do
      local hay = (tostring(it.name or "") .. " " .. tostring(it.detail or "")):lower()
      local ok = true
      for _, tok in ipairs(tokens) do
        if not hay:find(tok, 1, true) then ok = false break end
      end
      if ok then out[#out + 1] = it end
    end
    return out
  end

  local function execute_project_choice(block, item)
    if not item then return end
    local main_entry = source_main(block)
    local chosen = (not item.none and item.workspace and item.workspace ~= "")
      and { workspace = item.workspace, name = item.name }
      or nil
    close_self(block)
    if main_entry and main_entry.actions and main_entry.actions.set_start_project then
      hub.defer_on_workspace(function()
        main_entry.actions.set_start_project(chosen)
      end)
    end
  end

  local project = {
    init = function(block)
      local items = build_project_items()
      local cur = source_state(block).start_project
      block.cache.sel = 1
      if cur and cur.workspace then
        for i, it in ipairs(items) do
          if it.workspace == cur.workspace then
            block.cache.sel = i
            break
          end
        end
      end
    end,
    esc = function(block)
      if (block.cache.search_field.text or "") ~= "" then
        block.cache.search_field.text = ""
        block.cache.sel = 1
        block:redraw()
        return true
      end
      return false
    end,
    move = function(block, delta)
      local items = filter_project_items(build_project_items(), block.cache.search_field.text)
      if #items <= 0 then return end
      block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) + delta))
      block:redraw()
    end,
    paste = function(block, clean)
      pcall(function() block.cache.search_field:insert(clean) end)
      block.cache.sel = 1
      block:redraw()
    end,
    activate_row = function(block, _, it)
      execute_project_choice(block, it)
    end,
    key = function(block, ev, k)
      local items = filter_project_items(build_project_items(), block.cache.search_field.text)
      if k == "down" or k == "ctrl+j" or (ev and ev.ctrl and k == "j") then
        if #items > 0 then
          block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) + 1))
          block:redraw()
        end
      elseif k == "up" or k == "ctrl+k" or (ev and ev.ctrl and k == "k") then
        if #items > 0 then
          block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) - 1))
          block:redraw()
        end
      elseif k == "enter" then
        execute_project_choice(block, items[block.cache.sel or 1])
      else
        local prev = block.cache.search_field.text or ""
        block.cache.search_field:key(ev)
        if (block.cache.search_field.text or "") ~= prev then
          block.cache.sel = 1
        end
        block:redraw()
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local cur = source_state(block).start_project
      local cur_ws = cur and cur.workspace or ""

      local top, rest = frame:cut_top(2)
      top:row(1):print(2, 1, st.project("▸ Choose Project"))
      top:row(1):print_right(1, st.dim("Esc to close "))
      ui.hline(top:row(2), 1, st.border_focus)

      local srow, after_s = rest:cut_top(2)
      srow:row(1):print(2, 1, st.accent("⌕ "))
      local _, sfield = srow:row(1):cut_left(3)
      sfield:field(block.cache.search_field, {
        focused = true,
        placeholder = "Filter projects…",
      })
      if (block.cache.search_field.text or "") == "" then
        ui.print_spans(sfield, 2, 1, {
          { text = "Filter projects…", style = st.dim },
        })
      end
      ui.hline(srow:row(2), 1, st.divider)

      local mid, foot = after_s:cut_bottom(1)
      local items = filter_project_items(build_project_items(), block.cache.search_field.text)
      block.cache.items = items
      if #items == 0 then
        mid:print(2, 2, st.dim("No matching projects."))
        block.cache.list = nil
      else
        if (block.cache.sel or 1) > #items then
          block.cache.sel = math.max(1, #items)
        end
        local litems = {}
        for _, it in ipairs(items) do
          local is_cur = (it.none and cur_ws == "") or (not it.none and it.workspace == cur_ws)
          local name_txt = (is_cur and "● " or "  ") .. it.name
          litems[#litems + 1] = {
            (it.badge_st or st.project)(it.badge or "PROJ"),
            is_cur and st.session_active(name_txt) or (it.none and st.dim(name_txt) or st.bold(name_txt)),
            st.dim(it.detail or ""),
          }
        end
        block.cache.list = mid:list{
          items = litems,
          columns = {
            { width = 5 },
            { title = "Project", width = "auto" },
            { width = 18 },
          },
          selected = block.cache.sel or 1,
        }
      end
      foot:hints{
        { key = "Type", label = "filter" },
        { key = "↑↓/^J^K", label = "move" },
        { key = "↵", label = "select" },
        { key = "Esc", label = "close" },
      }
    end,
  }

  -- 4. Rail ⋯ action menu ---------------------------------------------------
  local function rail_menu_items(block)
    local extra = block.cache.extra or {}
    if extra.rail_global then
      return build_rail_global_actions()
    end
    return build_rail_menu_actions(extra.row)
  end

  local function execute_rail_menu_action(block, action)
    if not action then return end
    local extra = block.cache.extra or {}
    local anchor = block.cache.source_block_id or block.id

    if extra.rail_global then
      local id = action.id
      close_self(block)
      hub.defer_on_workspace(function()
        local r = hub.get_rail(anchor)
        if id == "new_session" then
          hub.navigate(anchor, { mode = "start", title = "New Session" })
        elseif id == "new_project" then
          if r and r.actions and r.actions.prompt_new_project then
            r.actions.prompt_new_project()
          end
        elseif id == "new_thing" then
          if r and r.actions and r.actions.prompt_new_thing then
            r.actions.prompt_new_thing()
          end
        elseif id == "search" then
          ctx.open_modal(anchor, "search", nil, nil, { mode = "search", title = "Search" })
        elseif id == "inbox" then
          ctx.open_modal(anchor, "inbox", nil, nil, { mode = "inbox", title = "Inbox" })
        elseif id == "cycle_things" then
          if r and r.actions and r.actions.cycle_things_mode then
            r.actions.cycle_things_mode()
          end
        elseif id == "plugins" then
          ctx.open_modal(anchor, "plugins")
        elseif id == "global_settings" then
          hub.navigate(anchor, { mode = "settings", workspace = "", title = "Global Settings" })
        elseif id == "reconnect" then
          if r and r.actions and r.actions.reconnect then
            r.actions.reconnect()
          else
            bridge.restart()
            toast_workspace(block, "Reconnecting…")
          end
        end
      end, nil, anchor)
      return
    end

    local row = extra.row
    if not row then return end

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
      if id == "open_rex_widget" and row.kind == "thing" then
        local ws = (row.raw and row.raw.from and row.raw.from ~= "" and row.raw.from) or row.workspace or ""
        local ttl = (row.raw and row.raw.widgetTitle) or row.name or "TUI Widget"
        local active_sess = (hub.active_target and hub.active_target.session) or ws
        local conv = tostring((hub.active_target and hub.active_target.conversation) or "1")
        local _, err = ui.open_split(anchor, "com.enkelm.piroam.widget", ttl, {
          workspace = ws,
          thing = row.thing,
          title = ttl,
          session = active_sess,
          conversation = conv,
        }, { direction = "horizontal", side = "after", ratio = 0.55 })
        if err then toast_workspace(block, tostring(err), true) end
      elseif id == "open" or id == "open_split" then
        local new_split = (id == "open_split")
        if row.kind == "session" then
          hub.navigate(anchor, { mode = "chat", session = row.session, title = row.name }, { new_split = new_split })
          bridge.request("mark_read", { session = row.session })
        elseif row.kind == "thing" then
          hub.navigate(anchor, { mode = "thing", workspace = row.workspace, thing = row.thing, kind = row.thing_kind, title = row.name }, { new_split = new_split })
        end
      elseif id == "open_browser" or id == "open_external" then
        local req_args
        if row.kind == "session" then
          req_args = { workspace = row.session }
        elseif row.kind == "thing" then
          local ws = (row.raw and row.raw.from and row.raw.from ~= "" and row.raw.from) or row.workspace or ""
          req_args = { workspace = ws, thing = row.thing }
        end
        if req_args then
          ui.open_pi_url_in_browser(anchor, req_args, {
            external = (id == "open_external"),
            label = row.name or "Pi Roam",
            on_toast = function(msg, is_err) toast_workspace(block, msg, is_err) end,
          })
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
        hub.navigate(anchor, {
          mode = "start",
          title = "New · " .. (row.name or "Project"),
          project_workspace = row.workspace,
          project_name = row.name or "Project",
        })
      elseif id == "toggle_exp" and row.kind == "project" then
        local r = hub.get_rail(anchor)
        if r and r.actions and r.actions.toggle_project then
          r.actions.toggle_project(row.workspace)
        end
      end
    end, nil, anchor)
  end

  local rail_menu = {
    esc = function(block)
      if block.cache.move_mode then
        block.cache.move_mode = false
        block.cache.sel = 1
        block:redraw()
        return true
      end
      return false
    end,
    move = function(block, delta)
      local items = block.cache.move_mode and (block.cache.move_dests or {}) or rail_menu_items(block)
      if #items > 0 then
        block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) + delta))
        block:redraw()
      end
    end,
    activate_row = function(block, _, it)
      execute_rail_menu_action(block, it)
    end,
    key = function(block, _, k, ch)
      local items = block.cache.move_mode and (block.cache.move_dests or {}) or rail_menu_items(block)
      if ch == "j" or k == "down" then
        if #items > 0 then
          block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) + 1))
          block:redraw()
        end
      elseif ch == "k" or k == "up" then
        if #items > 0 then
          block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) - 1))
          block:redraw()
        end
      elseif k == "enter" then
        execute_rail_menu_action(block, items[block.cache.sel or 1])
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local extra = block.cache.extra or {}
      local row = extra.row or {}
      local top, rest = frame:cut_top(2)

      if block.cache.move_mode then
        top:row(1):print(2, 1, st.project("↪ Move " .. tostring(row.name or "item") .. " to…"))
        top:row(1):print_right(1, st.dim("Esc back "))
      elseif extra.rail_global then
        top:row(1):print(2, 1, st.pi_brand("π Pi Roam"))
        top:row(1):print_right(1, st.dim("rail "))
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
        local actions = rail_menu_items(block)
        block.cache.items = actions
        if (block.cache.sel or 1) > #actions then block.cache.sel = math.max(1, #actions) end
        if #actions == 0 then
          mid:print(2, 2, st.dim("No actions available for this item."))
          block.cache.list = nil
        else
          local show_desc = (mid.width >= 48)
          local litems = {}
          for _, a in ipairs(actions) do
            if show_desc then
              litems[#litems + 1] = {
                (a.icon_st or st.plain)(" " .. (a.icon or "·")),
                st.bold(a.label),
                st.dim(a.desc or ""),
              }
            else
              litems[#litems + 1] = {
                (a.icon_st or st.plain)(" " .. (a.icon or "·")),
                st.bold(a.label),
              }
            end
          end
          block.cache.list = mid:list{
            items = litems,
            columns = show_desc and {
              { width = 3 },
              { width = 26 },
              { width = "auto" },
            } or {
              { width = 3 },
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
    end,
  }

  -- 5. Context Menu (Chat, Start, Widget, Thing right-click) ----------------
  local function defer_context_action(extra, anchor, fn)
    if extra and extra.source_block and type(extra.source_block.after) == "function" then
      extra.source_block:after(0.04, fn)
      return
    end
    hub.defer_on_workspace(fn, nil, anchor)
  end

  local function execute_context_menu_action(block, item)
    if not item then return end
    local extra = block.cache.extra or {}
    local anchor = block.cache.source_block_id or block.id
    local id = item.id
    local thit = extra.transcript_hit
    local cb_actions = extra.actions or {}

    close_self(block)
    defer_context_action(extra, anchor, function()
      local main_entry = hub.get_main(anchor)
      local ma = main_entry and main_entry.actions or {}

      if id == "inspect_step" and thit then
        if ma.open_steps then ma.open_steps(thit.step_idx) end
      elseif id == "view_compaction" and thit then
        if ma.open_text_popup then
          ma.open_text_popup("Context Compaction Summary", thit.text or "")
        end
      elseif id == "quick_look_file" and thit and thit.path then
        if ma.open_quick_look then ma.open_quick_look(thit.path) end
      elseif id == "add_pane" then
        if ma.open_modal then ma.open_modal("add_pane") end
      elseif id == "model" then
        if ma.open_modal then ma.open_modal("model") end
      elseif id == "location" then
        if ma.open_modal then ma.open_modal("location") end
      elseif id == "project" then
        if ma.open_modal then ma.open_modal("project") end
      elseif id == "steps" then
        if ma.open_steps then ma.open_steps() end
      elseif id == "info" then
        if ma.execute_add_pane then ma.execute_add_pane({ id = "info" }) end
      elseif id == "changes" then
        if ma.execute_add_pane then ma.execute_add_pane({ id = "changes" }) end
      elseif id == "terminal" then
        if ma.open_terminal then ma.open_terminal() end
      elseif id == "files" then
        if ma.execute_add_pane then ma.execute_add_pane({ id = "files" }) end
      elseif id == "share" then
        if ma.open_modal then ma.open_modal("share") end
      elseif id == "compose_nvim" then
        if ma.open_compose_nvim then ma.open_compose_nvim() end
      elseif id == "toggle_mode" then
        if ma.toggle_chat_mode then ma.toggle_chat_mode() end
      elseif id == "search" then
        if ma.open_modal then
          ma.open_modal("search", { mode = "search", title = "Search" })
        else
          ctx.open_modal(anchor, "search", nil, nil, { mode = "search", title = "Search" })
        end
      elseif id == "home" then
        hub.navigate(anchor, { mode = "home", title = "Home" })
      elseif id == "focus_rail" then
        hub.focus_rail(anchor)
      elseif id == "widget_send" and cb_actions.send then
        cb_actions.send()
      elseif id == "widget_nvim" and cb_actions.edit_nvim then
        cb_actions.edit_nvim()
      elseif id == "widget_raw" and cb_actions.open_raw then
        cb_actions.open_raw()
      elseif id == "thing_rex_widget" and cb_actions.open_rex_widget then
        cb_actions.open_rex_widget()
      elseif id == "thing_browser" and cb_actions.open_browser then
        cb_actions.open_browser()
      elseif id == "thing_external" and cb_actions.open_external then
        cb_actions.open_external()
      elseif id == "thing_nvim" and cb_actions.edit_nvim then
        cb_actions.edit_nvim()
      elseif id == "close_split" and cb_actions.close then
        cb_actions.close()
      end
    end)
  end

  local context_menu = {
    move = function(block, delta)
      local items = build_context_menu_items(block.cache.extra)
      if #items > 0 then
        block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) + delta))
        block:redraw()
      end
    end,
    activate_row = function(block, _, it)
      execute_context_menu_action(block, it)
    end,
    key = function(block, _, k, ch)
      local items = build_context_menu_items(block.cache.extra)
      if ch == "j" or k == "down" then
        if #items > 0 then
          block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) + 1))
          block:redraw()
        end
      elseif ch == "k" or k == "up" then
        if #items > 0 then
          block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) - 1))
          block:redraw()
        end
      elseif k == "enter" then
        execute_context_menu_action(block, items[block.cache.sel or 1])
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local extra = block.cache.extra or {}
      local mode = extra.mode or "chat"
      local top, rest = frame:cut_top(2)

      local header_title = "⋯ Menu"
      if mode == "chat" then
        header_title = "⋯ Chat Actions"
      elseif mode == "start" then
        header_title = "⋯ New Session"
      elseif mode == "widget" then
        header_title = "⊞ " .. tostring(extra.title or "TUI Widget")
      elseif mode == "thing" then
        header_title = "⋯ " .. tostring(extra.title or "Thing")
      end

      top:row(1):print(2, 1, st.accent(header_title))
      top:row(1):print_right(1, st.dim(mode .. " "))
      ui.hline(top:row(2), 1, st.border_focus)

      local mid, foot = rest:cut_bottom(1)
      local toast_row
      if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

      local items = build_context_menu_items(extra)
      block.cache.items = items
      if (block.cache.sel or 1) > #items then block.cache.sel = math.max(1, #items) end

      if #items == 0 then
        mid:print(2, 2, st.dim("No actions available."))
        block.cache.list = nil
      else
        local show_desc = (mid.width >= 50)
        local litems = {}
        for _, it in ipairs(items) do
          if show_desc then
            litems[#litems + 1] = {
              (it.icon_st or st.plain)(" " .. (it.icon or "·")),
              st.bold(it.label),
              st.dim(it.desc or ""),
            }
          else
            litems[#litems + 1] = {
              (it.icon_st or st.plain)(" " .. (it.icon or "·")),
              st.bold(it.label),
            }
          end
        end
        block.cache.list = mid:list{
          items = litems,
          columns = show_desc and {
            { width = 3 },
            { width = 28 },
            { width = "auto" },
          } or {
            { width = 3 },
            { width = "auto" },
          },
          selected = block.cache.sel or 1,
        }
      end

      if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
      foot:hints{
        { key = "j/k", label = "move" },
        { key = "↵", label = "run" },
        { key = "Esc/q", label = "close" },
      }
    end,
  }

  return {
    model = model,
    location = location,
    project = project,
    add_pane = add_pane,
    rail_menu = rail_menu,
    context_menu = context_menu,
  }
end

return M
