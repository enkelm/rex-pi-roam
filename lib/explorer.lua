-- Pi Roam Explorer custom Lua block (com.enkelm.piroam.explorer)
-- Renders Workspaces / Projects / Sessions, Things, and Inbox requests with native Rex split launching.

local bridge = require("rex-pi-roam.lib.bridge")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local TABS = { "all", "places", "things", "inbox" }
local TAB_LABELS = {
  all = "1:All",
  places = "2:Places",
  things = "3:Things",
  inbox = "4:Inbox",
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

local function build_rows(block)
  local data = block.cache.data or {}
  local tab = block.state.tab or "all"
  local query = (block.cache.filter_field and block.cache.filter_field.text or ""):lower()
  local rows = {}

  local function matches(name, kind)
    if query == "" then return true end
    local n = (name or ""):lower()
    local k = (kind or ""):lower()
    return n:find(query, 1, true) ~= nil or k:find(query, 1, true) ~= nil
  end

  if tab == "inbox" then
    local inbox = data.inbox or bridge.inbox or {}
    for _, req in ipairs(inbox) do
      local title = type(req.title) == "string" and req.title or req.type or req.request or "Request"
      local place = req.place or ""
      if matches(title, place) then
        rows[#rows + 1] = {
          entry_type = "request",
          raw = req,
          badge = "REQ",
          name = title,
          meta = place ~= "" and place or (req.asker or ""),
          flags = req.waiting or "",
        }
      end
    end
    return rows
  end

  if tab == "all" or tab == "places" then
    local children = data.children or {}
    for _, ch in ipairs(children) do
      if matches(ch.name, ch.kind) then
        local is_session = ch.leaf == true or ch.kind == "pi.sessions.session"
        local att = ui.attention_tag(ch)
        rows[#rows + 1] = {
          entry_type = is_session and "session" or "workspace",
          raw = ch,
          badge = ui.kind_badge(ch.kind),
          name = (is_session and "▸ " or "▾ ") .. (ch.name or "(unnamed)"),
          meta = ui.short_kind(ch.kind),
          flags = att,
        }
      end
    end
  end

  if tab == "all" or tab == "things" then
    local things = data.things or {}
    local here_ws = (data.info and data.info.workspace) or block.state.workspace or ""
    for _, th in ipairs(things) do
      if matches(th.name, th.kind) then
        local fl = {}
        if th.hidden then fl[#fl + 1] = "hidden" end
        if th.fixed then fl[#fl + 1] = "fixed" end
        if th.from and th.from ~= "" and th.from ~= here_ws then
          fl[#fl + 1] = "above"
        end
        if th.blocked then fl[#fl + 1] = "blocked" end
        rows[#rows + 1] = {
          entry_type = "thing",
          raw = th,
          badge = ui.kind_badge(th.kind),
          name = th.name or "(unnamed)",
          meta = ui.short_kind(th.kind),
          flags = table.concat(fl, " "),
        }
      end
    end
  end

  return rows
end

local function subscribe_workspace(block, ws_id)
  block.state.workspace = ws_id or ""
  block.cache.selected = 1
  local sub_id = "exp:" .. block.id
  bridge.subscribe(sub_id, "explorer", { workspace = block.state.workspace }, function(_, data)
    block.cache.data = data
    local name = (data and data.info and data.info.name) or "Pi Roam"
    block:set_title("Pi Roam · " .. name)
    block:redraw()
  end)
  block:redraw()
end

local function open_selected(block)
  local rows = block.cache.rows or {}
  local item = rows[block.cache.selected or 1]
  if not item then return end

  if item.entry_type == "workspace" then
    -- Drill into child workspace (e.g. Project)
    local trail = block.state.trail or {}
    local cur_name = (block.cache.data and block.cache.data.info and block.cache.data.info.name) or "Root"
    trail[#trail + 1] = { id = block.state.workspace or "", name = cur_name }
    block.state.trail = trail
    subscribe_workspace(block, item.raw.workspace)
    return
  end

  if item.entry_type == "session" then
    local label = item.raw.name or "Pi Session"
    local _, err = ui.open_split(block.id, "com.enkelm.piroam.session", label, {
      session = item.raw.workspace,
      title = label,
    }, 0.34)
    if err then set_toast(block, "Split failed: " .. tostring(err), true) end
    return
  end

  if item.entry_type == "thing" then
    local th = item.raw
    local ws = (block.cache.data and block.cache.data.info and block.cache.data.info.workspace) or block.state.workspace or ""
    local _, err = ui.open_split(block.id, "com.enkelm.piroam.thing", th.name or "Thing", {
      workspace = ws,
      thing = th.thing,
      kind = th.kind,
      title = th.name,
    }, 0.35)
    if err then set_toast(block, "Split failed: " .. tostring(err), true) end
    return
  end

  if item.entry_type == "request" then
    local req = item.raw
    local _, err = ui.open_split(block.id, "com.enkelm.piroam.thing", "Request", {
      request = req.request,
      title = type(req.title) == "string" and req.title or "Request",
    }, 0.35)
    if err then set_toast(block, "Split failed: " .. tostring(err), true) end
    return
  end
end

local function go_up(block)
  local trail = block.state.trail or {}
  if #trail > 0 then
    local prev = table.remove(trail)
    block.state.trail = trail
    subscribe_workspace(block, prev.id)
    return
  end
  local parent = block.cache.data and block.cache.data.info and block.cache.data.info.parent
  if parent and parent ~= "" then
    subscribe_workspace(block, parent)
  elseif (block.state.workspace or "") ~= "" then
    subscribe_workspace(block, "")
  end
end

local function prompt_new_session(block)
  local name = block:input{
    title = "New Pi Roam Session",
    placeholder = "Session name…",
  }
  if not name or name == "" then return end
  local parent = (block.cache.data and block.cache.data.info and block.cache.data.info.workspace) or block.state.workspace or ""
  set_toast(block, "Creating session " .. name .. "…")
  bridge.request("make_workspace", {
    parent = parent,
    kind = "pi.sessions.session",
    name = name,
    input = {},
  }, function(ok, res)
    if not ok then
      set_toast(block, "Create session failed: " .. tostring(res), true)
      return
    end
    set_toast(block, "Created session: " .. name)
    if type(res) == "table" and res.workspace then
      ui.open_split(block.id, "com.enkelm.piroam.session", name, {
        session = res.workspace,
        title = name,
      }, 0.34)
    end
  end)
end

local function prompt_new_project(block)
  local name = block:input{
    title = "New Pi Roam Project",
    placeholder = "Project name…",
  }
  if not name or name == "" then return end
  local folder = block:input{
    title = "Project folder path",
    placeholder = "/Users/…",
    value = os.getenv("HOME") or "/",
  }
  if not folder or folder == "" then return end
  local parent = (block.cache.data and block.cache.data.info and block.cache.data.info.workspace) or block.state.workspace or ""
  set_toast(block, "Creating project " .. name .. "…")
  bridge.request("make_workspace", {
    parent = parent,
    kind = "pi.coding.project",
    name = name,
    input = { folder = folder },
  }, function(ok, res)
    if not ok then
      set_toast(block, "Create project failed: " .. tostring(res), true)
    else
      set_toast(block, "Created project: " .. name)
    end
  end)
end

local function prompt_new_thing(block)
  local kind_in = block:input{
    title = "New Thing kind (doc | instructions | full kind)",
    placeholder = "doc",
    value = "doc",
  }
  if not kind_in or kind_in == "" then return end
  local kind = kind_in
  local input = {}
  if kind_in == "doc" or kind_in == "markdown" then
    kind = "pi.markdown-documents.document"
    input = { markdown = "# New Document\n\n" }
  elseif kind_in == "instructions" or kind_in == "instr" then
    kind = "pi.prompt.instructions"
    input = { text = "" }
  end
  local name = block:input{
    title = "Name for " .. ui.short_kind(kind),
    placeholder = "Thing name…",
  }
  if not name or name == "" then return end
  local ws = (block.cache.data and block.cache.data.info and block.cache.data.info.workspace) or block.state.workspace or ""
  set_toast(block, "Creating " .. name .. "…")
  bridge.request("make_thing", {
    workspace = ws,
    kind = kind,
    name = name,
    input = input,
  }, function(ok, res)
    if not ok then
      set_toast(block, "Create thing failed: " .. tostring(res), true)
      return
    end
    set_toast(block, "Created " .. name)
    if type(res) == "table" and res.thing then
      ui.open_split(block.id, "com.enkelm.piroam.thing", name, {
        workspace = ws,
        thing = res.thing,
        kind = kind,
        title = name,
      }, 0.35)
    end
  end)
end

local function prompt_rename(block)
  local item = (block.cache.rows or {})[block.cache.selected or 1]
  if not item then return end
  local cur = item.raw.name or ""
  local next_name = block:input{
    title = "Rename " .. item.entry_type,
    value = cur,
  }
  if not next_name or next_name == "" or next_name == cur then return end
  local ws = (block.cache.data and block.cache.data.info and block.cache.data.info.workspace) or block.state.workspace or ""
  if item.entry_type == "thing" then
    bridge.request("rename_thing", { workspace = ws, thing = item.raw.thing, name = next_name }, function(ok, err)
      set_toast(block, ok and ("Renamed to " .. next_name) or ("Rename failed: " .. tostring(err)), not ok)
    end)
  elseif item.entry_type == "workspace" or item.entry_type == "session" then
    bridge.request("rename_workspace", { workspace = item.raw.workspace, name = next_name }, function(ok, err)
      set_toast(block, ok and ("Renamed to " .. next_name) or ("Rename failed: " .. tostring(err)), not ok)
    end)
  end
end

local function toggle_hide(block)
  local item = (block.cache.rows or {})[block.cache.selected or 1]
  if not item or item.entry_type ~= "thing" then return end
  local ws = (block.cache.data and block.cache.data.info and block.cache.data.info.workspace) or block.state.workspace or ""
  local next_hidden = not (item.raw.hidden == true)
  bridge.request("hide_thing", { workspace = ws, thing = item.raw.thing, hidden = next_hidden }, function(ok, err)
    if ok then
      set_toast(block, (next_hidden and "Disabled here: " or "Enabled here: ") .. (item.raw.name or ""))
    else
      set_toast(block, "Toggle failed: " .. tostring(err), true)
    end
  end)
end

local function prompt_delete(block)
  local item = (block.cache.rows or {})[block.cache.selected or 1]
  if not item then return end
  if item.entry_type == "thing" and item.raw.fixed then
    set_toast(block, "Fixed built-in things cannot be deleted (use H to disable here)", true)
    return
  end
  local confirm = block:input{
    title = "Type yes to remove/archive \"" .. (item.raw.name or "") .. "\"",
    placeholder = "yes",
  }
  if confirm ~= "yes" then return end
  local ws = (block.cache.data and block.cache.data.info and block.cache.data.info.workspace) or block.state.workspace or ""
  if item.entry_type == "thing" then
    bridge.request("remove_thing", { workspace = ws, thing = item.raw.thing }, function(ok, err)
      set_toast(block, ok and "Deleted thing" or ("Delete failed: " .. tostring(err)), not ok)
    end)
  elseif item.entry_type == "workspace" or item.entry_type == "session" then
    bridge.request("archive_workspace", { parent = ws, workspace = item.raw.workspace }, function(ok, err)
      set_toast(block, ok and "Archived workspace" or ("Archive failed: " .. tostring(err)), not ok)
    end)
  end
end

local function move_selection(block, delta)
  local rows = block.cache.rows or {}
  if #rows == 0 then return end
  local cur = block.cache.selected or 1
  if block.cache.last_list then
    local ok, next_idx = pcall(function() return block.cache.last_list:move(cur, delta) end)
    if ok and type(next_idx) == "number" then
      block.cache.selected = next_idx
      block:redraw()
      return
    end
  end
  cur = math.max(1, math.min(#rows, cur + delta))
  block.cache.selected = cur
  block:redraw()
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.explorer",
    title = "Pi Roam Explorer",
    description = "Browse Pi Roam workspaces, projects, sessions, Things, and Inbox requests inside Rex.",
    options = {
      type = "object",
      properties = {
        workspace = { type = "string", description = "Workspace ID (empty for Root/Global)." },
        tab = { type = "string", description = "Initial tab: all, places, things, or inbox." },
      },
    },
    create = function(block)
      block.state.workspace = block.state.workspace or (block.options and block.options.workspace) or ""
      block.state.tab = block.state.tab or (block.options and block.options.tab) or "all"
      block.state.trail = block.state.trail or {}
      block.cache.selected = 1
      block.cache.filtering = false
      block.cache.filter_field = rex.tui.field()
      block.cache.rows = {}

      block:set_title("Pi Roam")

      bridge.on_status("exp:" .. block.id, function()
        block:redraw()
      end)
      bridge.on_inbox("exp:" .. block.id, function()
        block:redraw()
      end)

      subscribe_workspace(block, block.state.workspace)
    end,
    close = function(block)
      bridge.unsubscribe("exp:" .. block.id)
      bridge.off_status("exp:" .. block.id)
      bridge.off_inbox("exp:" .. block.id)
    end,
    on = {
      mouse = function(block, ev)
        if not ev or not block.cache.last_list then return end
        if ev.action == "press" or ev.type == "press" or ev.button == "left" then
          local ok, idx = pcall(function() return block.cache.last_list:at(ev.x, ev.y) end)
          if ok and type(idx) == "number" and idx >= 1 then
            if block.cache.selected == idx and (ev.clicks or 1) >= 2 then
              open_selected(block)
            else
              block.cache.selected = idx
              block:redraw()
            end
          end
        end
      end,
    },
    key = function(block, ev)
      local k = ev and ev.key or ""
      if block.cache.filtering then
        if k == "escape" then
          block.cache.filtering = false
          block.cache.filter_field.text = ""
          block.cache.selected = 1
          block:redraw()
          return
        elseif k == "enter" then
          block.cache.filtering = false
          block:redraw()
          return
        else
          block.cache.filter_field:key(ev)
          block.cache.selected = 1
          block:redraw()
          return
        end
      end

      if k == "j" or k == "down" then
        move_selection(block, 1)
      elseif k == "k" or k == "up" then
        move_selection(block, -1)
      elseif k == "page_down" or (ev.ctrl and k == "d") then
        move_selection(block, 10)
      elseif k == "page_up" or (ev.ctrl and k == "u") then
        move_selection(block, -10)
      elseif k == "g" then
        block.cache.selected = 1
        block:redraw()
      elseif k == "G" then
        block.cache.selected = math.max(1, #(block.cache.rows or {}))
        block:redraw()
      elseif k == "enter" or k == "l" or k == "right" then
        open_selected(block)
      elseif k == "backspace" or k == "h" or k == "left" or k == "-" then
        go_up(block)
      elseif k == "/" then
        block.cache.filtering = true
        block:redraw()
      elseif k == "1" or k == "2" or k == "3" or k == "4" then
        local idx = tonumber(k)
        block.state.tab = TABS[idx] or "all"
        block.cache.selected = 1
        block:redraw()
      elseif k == "tab" then
        local cur = 1
        for i, t in ipairs(TABS) do
          if t == block.state.tab then cur = i break end
        end
        block.state.tab = TABS[(cur % #TABS) + 1]
        block.cache.selected = 1
        block:redraw()
      elseif k == "n" then
        prompt_new_session(block)
      elseif k == "P" then
        prompt_new_project(block)
      elseif k == "t" then
        prompt_new_thing(block)
      elseif k == "r" then
        prompt_rename(block)
      elseif k == "H" then
        toggle_hide(block)
      elseif k == "d" then
        prompt_delete(block)
      elseif k == "R" then
        bridge.restart()
        set_toast(block, "Reconnecting to Pi Roam…")
      elseif k == "q" then
        block:close()
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local data = block.cache.data or {}
      local info = data.info or {}

      -- Build breadcrumb title
      local crumbs = {}
      for _, p in ipairs(block.state.trail or {}) do
        crumbs[#crumbs + 1] = p.name
      end
      crumbs[#crumbs + 1] = info.name or (block.state.workspace == "" and "Root" or block.state.workspace)
      local crumb_str = table.concat(crumbs, " › ")

      local conn_span = bridge.status.connected
        and st.ok("● :" .. tostring(bridge.status.port))
        or st.warn("○ offline")

      local body = ui.header(frame, st.title("π Pi Roam  " .. crumb_str), conn_span)

      -- Tab bar
      local tab_row, rest = body:cut_top(1)
      local inbox_count = #(data.inbox or bridge.inbox or {})
      local x = 1
      for _, tab_id in ipairs(TABS) do
        local label = " " .. TAB_LABELS[tab_id]
        if tab_id == "inbox" and inbox_count > 0 then
          label = label .. "(" .. tostring(inbox_count) .. ")"
        end
        label = label .. " "
        local span = (block.state.tab == tab_id) and st.tab_active(label) or st.tab_dim(label)
        tab_row:print(x, 1, span)
        x = x + #label + 1
      end

      -- Optional filter bar
      if block.cache.filtering or (block.cache.filter_field and block.cache.filter_field.text ~= "") then
        local frow
        frow, rest = rest:cut_top(1)
        frow:print(1, 1, st.accent("/ "))
        local _, fin = frow:cut_left(2)
        fin:field(block.cache.filter_field, {
          focused = block.cache.filtering,
          placeholder = "Filter by name or kind…",
        })
      end

      -- Footer: hints + optional toast
      local mid, hints_area = rest:cut_bottom(1)
      local toast_area
      if block.cache.toast or (not bridge.status.connected and bridge.status.error) then
        mid, toast_area = mid:cut_bottom(1)
      end

      -- Rows
      local rows = build_rows(block)
      block.cache.rows = rows
      if (block.cache.selected or 1) > #rows then
        block.cache.selected = math.max(1, #rows)
      end

      if not bridge.status.connected and #rows == 0 then
        block.cache.last_list = nil
        mid:print(2, 2, st.warn(bridge.status.error or "Connecting to Pi Roam server…"))
        mid:print(2, 4, st.dim("Make sure Pi Roam.app or pi-roam server is running locally."))
      elseif #rows == 0 then
        block.cache.last_list = nil
        mid:print(2, 2, st.dim("Nothing here yet. Press n for a new session, P for a project, or t for a Thing."))
      else
        local list_items = {}
        for _, r in ipairs(rows) do
          local badge_style = st.thing
          if r.entry_type == "workspace" then badge_style = st.project
          elseif r.entry_type == "session" then badge_style = st.session
          elseif r.entry_type == "request" then badge_style = st.warn_bold
          end
          local flag_style = (r.flags:find("failed") or r.flags:find("blocked")) and st.err
            or (r.flags:find("needs") or r.flags:find("working")) and st.warn
            or st.dim
          list_items[#list_items + 1] = {
            badge_style(r.badge),
            r.name,
            st.dim(r.meta),
            flag_style(r.flags),
          }
        end
        block.cache.last_list = mid:list{
          items = list_items,
          columns = {
            { title = "Type", width = 6 },
            { title = "Name", width = "auto" },
            { title = "Kind", width = 22 },
            { title = "State", width = 12 },
          },
          selected = block.cache.selected or 1,
        }
      end

      if toast_area then
        local msg = block.cache.toast or bridge.status.error or ""
        local style = (block.cache.toast_err or not bridge.status.connected) and st.err or st.ok
        toast_area:print(1, 1, style(msg))
      end

      hints_area:hints{
        { key = "↵", label = "open" },
        { key = "/", label = "filter" },
        { key = "n", label = "session" },
        { key = "P", label = "project" },
        { key = "t", label = "thing" },
        { key = "r", label = "rename" },
        { key = "H", label = "hide" },
        { key = "⌫", label = "up" },
      }
    end,
  }
end

return M
