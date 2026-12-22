-- 1:1 Pi Roam Left Rail custom Lua block (com.enkelm.piroam.rail)
-- Matches Pi Roam's left rail: + New, Search, Pinned, Projects/Sessions tree with
-- relative times & status marks, 3-state Things layers toggle, Archive fold, and bottom footer.

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local modal = require("rex-pi-roam.lib.modal")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local function open_float_or_nav(block, kind, fallback_target)
  local ok = hub.open_float(block.id, { kind = kind, label = modal.LABELS[kind] }, modal.BOUNDS[kind])
  if not ok and fallback_target then
    hub.navigate(block.id, fallback_target)
  end
end

local THINGS_MODES = { "none", "content", "all" }
local THINGS_LABELS = { none = "off", content = "doc", all = "all" }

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

local function expanded_list(block)
  local out = rex.json.array()
  for id, on in pairs(block.state.expanded or {}) do
    if on then out[#out + 1] = id end
  end
  return out
end

local function sync_expanded(block)
  bridge.request("rail_expand", {
    sub = "rail:" .. block.id,
    expanded = expanded_list(block),
  })
end

local function is_active_session(ws_id)
  local t = hub.active_target
  return t and t.mode == "chat" and t.session == ws_id
end

local function is_row_working(row)
  if not row then return false end
  local p = row.presence
  local att = (type(p) == "table" and p.attention) or row.attention
  if att == "working" then return true end
  local sum = row.summary
  if type(sum) == "table" and (sum.run == "busy" or (tonumber(sum.busy) or 0) > 0) then
    return true
  end
  return false
end

local function session_end_cell(row, spinner_idx)
  if is_row_working(row) then
    local frames = ui.SPINNER_FRAMES
    local idx = ((spinner_idx or 1) - 1) % #frames + 1
    return frames[idx], ui.styles.warn_bold
  end
  local p = row.presence
  local att = (type(p) == "table" and p.attention) or row.attention
  if att == "needs-you" then return "•", ui.styles.accent end
  if att == "failed" then return "✕", ui.styles.err_bold end
  local touched = (type(p) == "table" and p.touchedAt) or row.touchedAt
  return ui.time_ago(touched), ui.styles.dim
end

local function stop_rail_spinner(block)
  if block.cache.spinner_timer then
    pcall(function() block.cache.spinner_timer:stop() end)
    block.cache.spinner_timer = nil
  end
end

local function sync_rail_spinner(block, any_working)
  if any_working then
    if not block.cache.spinner_timer then
      block.cache.spinner_idx = block.cache.spinner_idx or 1
      block.cache.spinner_timer = block:every(0.2, function()
        block.cache.spinner_idx = ((block.cache.spinner_idx or 1) % #ui.SPINNER_FRAMES) + 1
        block:redraw()
      end)
    end
  else
    stop_rail_spinner(block)
  end
end

local function build_rail_rows(block)
  local data = block.cache.data or {}
  local workspaces = data.workspaces or {}
  local pinned = data.pinned or {}
  local archived = data.archived or {}
  local things_mode = block.state.things_mode or "none"
  local expanded = block.state.expanded or {}
  local query = (block.cache.filter_field and block.cache.filter_field.text or ""):lower()

  local pinned_set = {}
  for _, p in ipairs(pinned) do
    local id = p.row or p.workspace
    if id then pinned_set[id] = true end
  end

  local function matches(text)
    if query == "" then return true end
    return (text or ""):lower():find(query, 1, true) ~= nil
  end

  local rows = {}
  local any_working = false
  local spin_idx = block.cache.spinner_idx or 1

  -- Top fixed action rows matching Pi Roam screenshot
  if query == "" then
    rows[#rows + 1] = { kind = "action_new", label = "+ New", end_text = "", style = ui.styles.new_action }
    rows[#rows + 1] = { kind = "action_search", label = "⌕ Search", end_text = "", style = ui.styles.search_action }
  end

  -- Pinned section
  if #pinned > 0 then
    local matching_pins = {}
    for _, p in ipairs(pinned) do
      if matches(p.name) then matching_pins[#matching_pins + 1] = p end
    end
    if #matching_pins > 0 then
      rows[#rows + 1] = { kind = "header", label = "★ Pinned", end_text = tostring(#matching_pins), style = ui.styles.pin_star, end_style = ui.styles.dim }
      for _, p in ipairs(matching_pins) do
        local sid = p.row or p.workspace
        if is_row_working(p) then any_working = true end
        local end_txt, end_st = session_end_cell(p, spin_idx)
        rows[#rows + 1] = {
          kind = "session",
          session = sid,
          parent = p.parent or "",
          name = p.name or "(unnamed)",
          pinned = true,
          raw = p,
          label = "★ " .. (p.name or "(unnamed)"),
          end_text = end_txt,
          end_style = end_st,
          active = is_active_session(sid),
        }
      end
    end
  end

  -- Recursive workspace tree starting from Root ("")
  local function append_level(ws_id, depth)
    local ws = workspaces[ws_id]
    if not ws then return end
    local indent = string.rep("  ", depth)
    local children = ws.children or {}
    local things = ws.things or {}
    local concrete_ws = (ws.info and ws.info.workspace) or ws_id

    -- 1. Content things (when things_mode is "content" or "all")
    if things_mode == "content" or things_mode == "all" then
      for _, th in ipairs(things) do
        if ui.is_content_kind(th.kind) and not th.hidden and matches(th.name) then
          local is_rw = (th.isRexWidget == true)
          rows[#rows + 1] = {
            kind = "thing",
            workspace = concrete_ws,
            thing = th.thing,
            thing_kind = th.kind,
            name = th.name or "(doc)",
            raw = th,
            label = indent .. (is_rw and "⊞ " or "≡ ") .. (th.name or "(doc)"),
            end_text = is_rw and "TUI" or ui.kind_badge(th.kind),
            end_style = is_rw and ui.styles.ok_bold or ui.kind_style(th.kind),
          }
        end
      end
    end

    -- 2. Sessions (non-pinned; newest activity first)
    local sessions = {}
    local projects = {}
    for _, ch in ipairs(children) do
      if ch.leaf == true or ch.kind == "pi.sessions.session" then
        if not pinned_set[ch.workspace] then
          sessions[#sessions + 1] = ch
        end
      else
        projects[#projects + 1] = ch
      end
    end
    table.sort(sessions, function(a, b)
      local ta = (a.presence and a.presence.touchedAt) or 0
      local tb = (b.presence and b.presence.touchedAt) or 0
      return ta > tb
    end)
    table.sort(projects, function(a, b)
      return (a.name or ""):lower() < (b.name or ""):lower()
    end)

    for _, s in ipairs(sessions) do
      if is_row_working(s) then any_working = true end
      if matches(s.name) then
        local end_txt, end_st = session_end_cell(s, spin_idx)
        local active = is_active_session(s.workspace)
        rows[#rows + 1] = {
          kind = "session",
          session = s.workspace,
          parent = concrete_ws,
          name = s.name or "(unnamed)",
          pinned = false,
          raw = s,
          label = indent .. (active and "▸ " or "  ") .. (s.name or "(unnamed)"),
          end_text = end_txt,
          end_style = end_st,
          active = active,
        }
      end
    end

    -- 3. Projects / container workspaces
    for _, pr in ipairs(projects) do
      local is_open = expanded[pr.workspace] == true
      if matches(pr.name) or is_open then
        rows[#rows + 1] = {
          kind = "project",
          workspace = pr.workspace,
          parent = concrete_ws,
          name = pr.name or "(project)",
          expanded = is_open,
          raw = pr,
          label = indent .. (is_open and "▾ " or "▸ ") .. (pr.name or "(project)"),
          end_text = "    +",
          end_style = ui.styles.new_action,
          style = ui.styles.project,
        }
        if is_open then
          append_level(pr.workspace, depth + 1)
        end
      end
    end

    -- 4. Archive fold (at root only, matching Pi Roam screenshot!)
    if ws_id == "" and query == "" then
      local arch_open = block.state.archive_open == true
      rows[#rows + 1] = {
        kind = "archive_toggle",
        expanded = arch_open,
        label = (arch_open and "▾ " or "▸ ") .. "Archive",
        end_text = #archived > 0 and tostring(#archived) or "›",
        end_style = ui.styles.dim,
        style = ui.styles.dim,
      }
      if arch_open then
        if #archived == 0 then
          rows[#rows + 1] = {
            kind = "header",
            label = "  Nothing archived.",
            end_text = "",
            style = ui.styles.dim,
          }
        else
          for _, a in ipairs(archived) do
            rows[#rows + 1] = {
              kind = "archived",
              workspace = a.workspace,
              parent = a.parent or "",
              name = a.name or "(archived)",
              raw = a,
              label = "  ↺ " .. (a.name or "(archived)"),
              end_text = ui.time_ago(a.archivedAt),
              end_style = ui.styles.dim,
              style = ui.styles.dim,
            }
          end
        end
      end
    end

    -- 5. All Things (when things_mode == "all")
    if things_mode == "all" then
      local local_things = {}
      local inherited_things = {}
      local disabled_things = {}
      for _, th in ipairs(things) do
        if not ui.is_content_kind(th.kind) and matches(th.name) then
          if th.hidden then
            disabled_things[#disabled_things + 1] = th
          elseif th.from and th.from ~= "" and th.from ~= concrete_ws then
            inherited_things[#inherited_things + 1] = th
          else
            local_things[#local_things + 1] = th
          end
        end
      end

      if #local_things > 0 then
        rows[#rows + 1] = {
          kind = "header",
          label = indent .. (ws_id == "" and "Global Things" or "Things"),
          end_text = tostring(#local_things),
          style = ui.styles.dim,
        }
        for _, th in ipairs(local_things) do
          rows[#rows + 1] = {
            kind = "thing",
            workspace = concrete_ws,
            thing = th.thing,
            thing_kind = th.kind,
            name = th.name or "(thing)",
            raw = th,
            label = indent .. "  " .. (th.name or "(thing)"),
            end_text = ui.kind_badge(th.kind),
            end_style = ui.kind_style(th.kind),
          }
        end
      end

      if #inherited_things > 0 then
        rows[#rows + 1] = {
          kind = "header",
          label = indent .. "↳ Inherited",
          end_text = tostring(#inherited_things),
          style = ui.styles.dim,
        }
        for _, th in ipairs(inherited_things) do
          rows[#rows + 1] = {
            kind = "thing",
            workspace = concrete_ws,
            thing = th.thing,
            thing_kind = th.kind,
            name = th.name or "(thing)",
            raw = th,
            label = indent .. "  " .. (th.name or "(thing)"),
            end_text = ui.kind_badge(th.kind),
            end_style = ui.styles.dim,
          }
        end
      end

      if #disabled_things > 0 then
        rows[#rows + 1] = {
          kind = "header",
          label = indent .. "⊘ Disabled",
          end_text = tostring(#disabled_things),
          style = ui.styles.dim,
        }
        for _, th in ipairs(disabled_things) do
          rows[#rows + 1] = {
            kind = "thing",
            workspace = concrete_ws,
            thing = th.thing,
            thing_kind = th.kind,
            name = th.name or "(thing)",
            raw = th,
            label = indent .. "  " .. (th.name or "(thing)"),
            end_text = "off",
            end_style = ui.styles.dim,
          }
        end
      end
    end
  end

  append_level("", 0)
  return rows, any_working
end

local function find_project_info(data, ws_id)
  if not ws_id or ws_id == "" then return nil end
  local workspaces = (data and data.workspaces) or {}
  local root_ws = workspaces[""]
  local root_concrete = root_ws and root_ws.info and root_ws.info.workspace
  if root_concrete and ws_id == root_concrete then return nil end
  local ws = workspaces[ws_id]
  if ws and ws.info and ws.info.name and ws.info.name ~= "" then
    return { workspace = ws_id, name = ws.info.name }
  end
  for _, w in pairs(workspaces) do
    for _, ch in ipairs(w.children or {}) do
      if ch.workspace == ws_id and not (ch.leaf == true or ch.kind == "pi.sessions.session") then
        return { workspace = ch.workspace, name = ch.name or "Project" }
      end
    end
  end
  return nil
end

local function activate_row(block, new_split)
  local rows = block.cache.rows or {}
  local r = rows[block.cache.selected or 1]
  if not r or r.kind == "header" then return end

  if r.kind == "action_new" then
    hub.navigate(block.id, { mode = "start", title = "New Session" }, { new_split = new_split })
    return
  end

  if r.kind == "action_search" then
    if new_split then
      hub.navigate(block.id, { mode = "search", title = "Search" }, { new_split = true })
    else
      open_float_or_nav(block, "search", { mode = "search", title = "Search" })
    end
    return
  end

  if r.kind == "session" then
    hub.navigate(block.id, {
      mode = "chat",
      session = r.session,
      title = r.name,
    }, { new_split = new_split })
    bridge.request("mark_read", { session = r.session })
    return
  end

  if r.kind == "project" then
    local exp = block.state.expanded or {}
    exp[r.workspace] = not exp[r.workspace]
    block.state.expanded = exp
    sync_expanded(block)
    block:redraw()
    return
  end

  if r.kind == "archive_toggle" then
    block.state.archive_open = not block.state.archive_open
    block:redraw()
    return
  end

  if r.kind == "archived" then
    set_toast(block, "Restoring " .. r.name .. "…")
    bridge.request("archive_workspace", {
      parent = r.parent or "",
      workspace = r.workspace,
      archived = false,
    }, function(ok, err)
      if not ok then
        set_toast(block, "Restore failed: " .. tostring(err), true)
      else
        set_toast(block, "Restored " .. r.name)
        block:after(0, function()
          hub.navigate(block.id, { mode = "chat", session = r.workspace, title = r.name })
        end)
      end
    end)
    return
  end

  if r.kind == "thing" then
    hub.navigate(block.id, {
      mode = "thing",
      workspace = r.workspace,
      thing = r.thing,
      kind = r.thing_kind,
      title = r.name,
    }, { new_split = new_split })
    return
  end
end

local function move_selection(block, delta)
  local rows = block.cache.rows or {}
  if #rows == 0 then return end
  local cur = block.cache.selected or 1
  local tries = 0
  repeat
    cur = cur + delta
    if cur < 1 then cur = 1 break end
    if cur > #rows then cur = #rows break end
    tries = tries + 1
  until rows[cur].kind ~= "header" or tries > #rows
  block.cache.selected = cur
  block:redraw()
end

local function prompt_new_project(block)
  local name = block:input{ title = "New Project name" }
  if not name or name == "" then return end
  local folder = block:input{
    title = "Project folder path",
    value = os.getenv("HOME") or "/",
  }
  if not folder or folder == "" then return end
  bridge.request("make_workspace", {
    parent = "",
    kind = "pi.coding.project",
    name = name,
    input = { folder = folder },
  }, function(ok, res)
    set_toast(block, ok and ("Created project " .. name) or ("Failed: " .. tostring(res)), not ok)
  end)
end

local function prompt_new_thing(block)
  local kind_in = block:input{
    title = "New Thing kind (doc | instructions | full kind)",
    value = "doc",
  }
  if not kind_in or kind_in == "" then return end
  local kind, input = kind_in, {}
  if kind_in == "doc" or kind_in == "markdown" then
    kind = "pi.markdown-documents.document"
    input = { markdown = "# New Document\n\n" }
  elseif kind_in == "instructions" or kind_in == "instr" then
    kind = "pi.prompt.instructions"
    input = { text = "" }
  end
  local name = block:input{ title = "Thing name" }
  if not name or name == "" then return end

  local rows = block.cache.rows or {}
  local cur = rows[block.cache.selected or 1]
  local ws = ""
  if cur and cur.kind == "project" then ws = cur.workspace
  elseif cur and cur.kind == "session" then ws = cur.session end

  bridge.request("make_thing", { workspace = ws, kind = kind, name = name, input = input }, function(ok, res)
    if not ok then
      set_toast(block, "Failed: " .. tostring(res), true)
    else
      set_toast(block, "Created " .. name)
      if type(res) == "table" and res.thing then
        block:after(0, function()
          hub.navigate(block.id, { mode = "thing", workspace = ws, thing = res.thing, kind = kind, title = name })
        end)
      end
    end
  end)
end

local function cycle_things_mode(block)
  local cur = block.state.things_mode or "none"
  local next_idx = 1
  for i, m in ipairs(THINGS_MODES) do
    if m == cur then next_idx = (i % #THINGS_MODES) + 1 break end
  end
  block.state.things_mode = THINGS_MODES[next_idx]
  set_toast(block, "Things layer: " .. block.state.things_mode)
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.rail",
    title = "Pi Roam Rail",
    description = "1:1 Pi Roam sidebar rail with + New, Search, Pinned, Projects/Sessions tree, 3-state Things layers, Archive, and footer.",
    options = {
      type = "object",
      properties = {
        things_mode = { type = "string", description = "none, content, or all." },
      },
    },
    create = function(block)
      block.state.things_mode = block.state.things_mode or (block.options and block.options.things_mode) or "none"
      block.state.expanded = block.state.expanded or {}
      block.state.archive_open = block.state.archive_open or false
      block.cache.selected = 1
      block.cache.focused = true
      block.cache.filtering = false
      block.cache.filter_field = rex.tui.field()
      block.cache.rows = {}

      block:set_title("Pi Roam")
      hub.register_rail(block, {
        set_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
        toggle_project = function(ws_id)
          if not ws_id or ws_id == "" then return end
          local exp = block.state.expanded or {}
          exp[ws_id] = not exp[ws_id]
          block.state.expanded = exp
          sync_expanded(block)
          block:redraw()
        end,
        expand_project = function(ws_id)
          if not ws_id or ws_id == "" then return end
          local exp = block.state.expanded or {}
          if not exp[ws_id] then
            exp[ws_id] = true
            block.state.expanded = exp
            sync_expanded(block)
            block:redraw()
          end
        end,
        prompt_new_project = function() prompt_new_project(block) end,
        prompt_new_thing = function() prompt_new_thing(block) end,
        cycle_things_mode = function() cycle_things_mode(block) end,
        reconnect = function()
          bridge.restart()
          set_toast(block, "Reconnecting…")
        end,
      })

      bridge.on_status("rail:" .. block.id, function()
        block:redraw()
      end)

      bridge.subscribe("rail:" .. block.id, "rail", {
        expanded = expanded_list(block),
      }, function(_, data)
        block.cache.data = data
        hub.set_rail_data(data)
        block:redraw()
      end)
    end,
    close = function(block)
      stop_rail_spinner(block)
      hub.unregister_rail(block.id)
      bridge.unsubscribe("rail:" .. block.id)
      bridge.off_status("rail:" .. block.id)
    end,
    on = {
      focus = ui.handle_focus,
      paste = function(block, ev)
        local txt = type(ev) == "table" and (ev.text or ev.data) or (type(ev) == "string" and ev or "")
        if txt == "" then return end
        txt = txt:gsub("[\r\n]+", " ")
        block.cache.filtering = true
        pcall(function() block.cache.filter_field:insert(txt) end)
        block.cache.selected = 1
        block:redraw()
      end,
      mouse = function(block, ev)
        if not ev then return end
        local x = tonumber(ev.x) or 0
        local y = tonumber(ev.y) or 0

        if ui.is_right_click(ev) then
          if block.cache.last_list then
            local ok, idx = pcall(function() return block.cache.last_list:at(x, y) end)
            if ok and type(idx) == "number" and idx >= 1 then
              local r = (block.cache.rows or {})[idx]
              if r and (r.kind == "session" or r.kind == "project" or r.kind == "thing" or r.kind == "archived") then
                block.cache.selected = idx
                block:redraw()
                local extra = { row = r }
                local mcols, mrows = modal.menu_size("rail_menu", extra)
                hub.open_float(block.id, {
                  kind = "rail_menu",
                  label = "⋯ " .. tostring(r.name or "Actions"),
                  extra = extra,
                }, ui.cursor_menu_bounds(block, ev, mcols, mrows))
                return
              end
            end
          end
          local extra = { rail_global = true }
          local mcols, mrows = modal.menu_size("rail_menu", extra)
          hub.open_float(block.id, {
            kind = "rail_menu",
            label = "⋯ Pi Roam",
            extra = extra,
          }, ui.cursor_menu_bounds(block, ev, mcols, mrows))
          return
        end

        if not ui.is_left_click(ev) then return end

        -- Footer icon clicks (Home, Inbox, Things toggle, Settings)
        if block.cache.frame_h and y == block.cache.frame_h then
          for _, hit in ipairs(block.cache.footer_hits or {}) do
            if x >= hit.x1 and x <= hit.x2 then
              if hit.id == "home" then
                hub.navigate(block.id, { mode = "home", title = "Home" })
              elseif hit.id == "inbox" then
                open_float_or_nav(block, "inbox", { mode = "inbox", title = "Inbox" })
              elseif hit.id == "things" then
                cycle_things_mode(block)
              elseif hit.id == "settings" then
                local r = (block.cache.rows or {})[block.cache.selected or 1]
                local ws, name = "", "Global"
                if r and r.kind == "project" then ws, name = r.workspace, r.name
                elseif r and r.kind == "session" then ws, name = r.session, r.name end
                hub.navigate(block.id, { mode = "settings", workspace = ws, title = name .. " Settings" })
              end
              return
            end
          end
          return
        end

        if not block.cache.last_list then return end
        local ok, idx = pcall(function() return block.cache.last_list:at(x, y) end)
        if ok and type(idx) == "number" and idx >= 1 then
          local prev = block.cache.selected
          block.cache.selected = idx
          local r = (block.cache.rows or {})[idx]
          if r and r.kind ~= "header" then
            if r.kind == "project" and x >= (block.cache.frame_w or 30) - 3 then
              block:redraw()
              hub.navigate(block.id, {
                mode = "start",
                title = "New · " .. (r.name or "Project"),
                project_workspace = r.workspace,
                project_name = r.name or "Project",
              })
              return
            end
            -- Single-click activates sessions, projects, things, and actions immediately!
            if r.kind ~= "archived" or prev == idx or (ev.clicks or 1) >= 2 then
              activate_row(block, false)
            else
              block:redraw()
            end
          end
        end
      end,
    },
    keys = {
      ["ctrl+b"] = function(block) hub.focus_main(block.id) end,
    },
    key = function(block, ev)
      local k, ch = ui.key_match(ev)
      if k == "ctrl+b" or (ev and ev.ctrl and k == "b") then
        hub.focus_main(block.id)
        return
      end
      if block.cache.filtering then
        if ui.is_esc(ev) then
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

      local r = (block.cache.rows or {})[block.cache.selected or 1]

      if ui.is_esc(ev) then
        if block.cache.filter_field and block.cache.filter_field.text ~= "" then
          block.cache.filter_field.text = ""
          block.cache.selected = 1
          block:redraw()
        end
        return
      elseif k == "tab" then
        hub.focus_main(block.id)
        return
      elseif ch == "j" or k == "down" then
        move_selection(block, 1)
      elseif ch == "k" or k == "up" then
        move_selection(block, -1)
      elseif ch == "g" then
        block.cache.selected = 1
        block:redraw()
      elseif ch == "G" then
        block.cache.selected = math.max(1, #(block.cache.rows or {}))
        block:redraw()
      elseif k == "enter" or ch == "l" or k == "right" then
        activate_row(block, false)
      elseif ch == "o" then
        activate_row(block, true)
      elseif ch == "h" or k == "left" then
        if r and r.kind == "project" and r.expanded then
          block.state.expanded[r.workspace] = false
          sync_expanded(block)
          block:redraw()
        end
      elseif ch == "/" then
        block.cache.filtering = true
        block:redraw()
      elseif ch == "n" then
        if r and r.kind == "project" then
          hub.navigate(block.id, {
            mode = "start",
            title = "New · " .. (r.name or "Project"),
            project_workspace = r.workspace,
            project_name = r.name or "Project",
          })
        elseif r and r.kind == "session" and r.parent and r.parent ~= "" then
          local proj = find_project_info(block.cache.data, r.parent)
          if proj then
            hub.navigate(block.id, {
              mode = "start",
              title = "New · " .. proj.name,
              project_workspace = proj.workspace,
              project_name = proj.name,
            })
          else
            hub.navigate(block.id, { mode = "start", title = "New Session" })
          end
        else
          hub.navigate(block.id, { mode = "start", title = "New Session" })
        end
      elseif ch == "N" or ch == "P" then
        prompt_new_project(block)
      elseif ch == "t" then
        prompt_new_thing(block)
      elseif ch == "s" then
        open_float_or_nav(block, "search", { mode = "search", title = "Search" })
      elseif ch == "H" then
        if r and r.kind == "thing" then
          local next_h = not (r.raw and r.raw.hidden == true)
          bridge.request("hide_thing", { workspace = r.workspace, thing = r.thing, hidden = next_h }, function(ok, err)
            set_toast(block, ok and (next_h and "Disabled here" or "Enabled here") or tostring(err), not ok)
          end)
        else
          hub.navigate(block.id, { mode = "home", title = "Home" })
        end
      elseif ch == "I" then
        open_float_or_nav(block, "inbox", { mode = "inbox", title = "Inbox" })
      elseif ch == "S" then
        local ws = ""
        local name = "Global"
        if r and r.kind == "project" then ws, name = r.workspace, r.name
        elseif r and r.kind == "session" then ws, name = r.session, r.name end
        hub.navigate(block.id, { mode = "settings", workspace = ws, title = name .. " Settings" })
      elseif ch == "X" then
        open_float_or_nav(block, "plugins")
      elseif ch == "." and r and (r.kind == "session" or r.kind == "project" or r.kind == "thing" or r.kind == "archived") then
        local extra = { row = r }
        local mcols, mrows = modal.menu_size("rail_menu", extra)
        local fh = math.max(6, block.cache.frame_h or 30)
        local sel_y = math.max(3, math.min(fh - 3, 2 + (block.cache.selected or 1)))
        hub.open_float(block.id, {
          kind = "rail_menu",
          label = "⋯ " .. tostring(r.name or "Actions"),
          extra = extra,
        }, ui.cursor_menu_bounds(block, { x = 4, y = sel_y }, mcols, mrows))
      elseif ch == "L" then
        cycle_things_mode(block)
      elseif ch == "p" and r and r.kind == "session" then
        local next_pin = not r.pinned
        bridge.request("pin_session", { session = r.session, pinned = next_pin }, function(ok, err)
          set_toast(block, ok and (next_pin and "Pinned" or "Unpinned") or tostring(err), not ok)
        end)
      elseif ch == "r" and r and (r.kind == "session" or r.kind == "project" or r.kind == "thing") then
        local next_name = block:input{ title = "Rename", value = r.name or "" }
        if next_name and next_name ~= "" and next_name ~= r.name then
          if r.kind == "thing" then
            bridge.request("rename_thing", { workspace = r.workspace, thing = r.thing, name = next_name }, function(ok, err)
              set_toast(block, ok and "Renamed" or tostring(err), not ok)
            end)
          else
            bridge.request("rename_workspace", { workspace = r.session or r.workspace, name = next_name }, function(ok, err)
              set_toast(block, ok and "Renamed" or tostring(err), not ok)
            end)
          end
        end
      elseif ch == "a" and r and (r.kind == "session" or r.kind == "project") then
        bridge.request("archive_workspace", {
          parent = r.parent or "",
          workspace = r.session or r.workspace,
          archived = true,
        }, function(ok, err)
          set_toast(block, ok and ("Archived " .. r.name) or tostring(err), not ok)
        end)
      elseif ch == "d" or ch == "D" then
        if r and r.kind == "thing" then
          if r.raw and r.raw.fixed then
            set_toast(block, "Fixed thing (use H to disable here)", true)
            return
          end
          local c = block:input{ title = "Type yes to delete " .. r.name }
          if c == "yes" then
            bridge.request("remove_thing", { workspace = r.workspace, thing = r.thing }, function(ok, err)
              set_toast(block, ok and "Deleted" or tostring(err), not ok)
            end)
          end
        elseif r and (r.kind == "archived" or r.kind == "session" or r.kind == "project") then
          local c = block:input{ title = "Type yes to permanently delete " .. r.name }
          if c == "yes" then
            bridge.request("remove_workspace", { parent = r.parent or "", workspace = r.session or r.workspace }, function(ok, err)
              set_toast(block, ok and "Deleted" or tostring(err), not ok)
            end)
          end
        end
      elseif ch == "R" then
        bridge.restart()
        set_toast(block, "Reconnecting…")
      elseif ch == "q" then
        block:close()
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local is_focused = (block.cache.focused ~= false)
      local data = block.cache.data or {}
      local instance = data.instance or "default"
      local dot = bridge.status.connected and st.ok("● ") or st.warn("○ ")
      local me_name = (data.me and data.me.name) or (bridge.status.me and bridge.status.me.name) or ""

      -- Top rail header matching screenshot: [π ● default]        [Enkelm]
      local top, body = frame:cut_top(2)
      local r1 = top:row(1)
      r1:print(1, 1, st.pi_brand("π "))
      r1:print(3, 1, dot)
      r1:print(5, 1, st.plain(instance))
      if me_name ~= "" and frame.width >= 20 then
        r1:print_right(1, st.dim(me_name))
      end
      ui.hline(top:row(2), 1, is_focused and st.border_focus or st.divider)

      -- Optional inline quick-filter bar
      if block.cache.filtering or (block.cache.filter_field and block.cache.filter_field.text ~= "") then
        local frow
        frow, body = body:cut_top(1)
        frow:print(1, 1, st.accent("/ "))
        local _, fin = frow:cut_left(2)
        fin:field(block.cache.filter_field, { focused = block.cache.filtering and is_focused, placeholder = "Filter…" })
      end

      -- Footer matching screenshot: divider + [π H  Inbox I  ≡ L  ⚙ S]
      local mid, foot = body:cut_bottom(2)
      local toast_area
      if block.cache.toast or (not bridge.status.connected and bridge.status.error) then
        mid, toast_area = mid:cut_bottom(1)
      end

      -- Rail list
      block.cache.frame_w = frame.width
      block.cache.frame_h = frame.height
      local rows, any_working = build_rail_rows(block)
      sync_rail_spinner(block, any_working)
      block.cache.rows = rows
      if (block.cache.selected or 1) > #rows then
        block.cache.selected = math.max(1, #rows)
      end

      if #rows == 0 then
        block.cache.last_list = nil
        mid:print(2, 2, st.dim("Connecting…"))
      else
        local items = {}
        for _, r in ipairs(rows) do
          local lbl_st = r.active and st.session_active or r.style or st.plain
          local end_st = r.end_style or st.dim
          items[#items + 1] = {
            lbl_st(r.label),
            end_st(r.end_text or ""),
          }
        end
        local list_opts = {
          items = items,
          columns = {
            { width = math.max(10, mid.width - 7) },
            { width = 6 },
          },
          selected = block.cache.selected or 1,
        }
        if not is_focused then
          list_opts.selected_style = st.plain
        end
        block.cache.last_list = mid:list(list_opts)
      end

      if toast_area then
        local msg = block.cache.toast or bridge.status.error or ""
        local ts = (block.cache.toast_err or not bridge.status.connected) and st.err or st.ok
        toast_area:print(1, 1, ts(msg))
      end

      -- Bottom rail icon bar with semantic ANSI colors and recorded clickable hit regions
      ui.hline(foot:row(1), 1, st.divider)
      local fbar = foot:row(2)
      local inbox_n = #(data.inbox or bridge.inbox or {})
      local things_mode = block.state.things_mode or "none"
      local things_lbl = THINGS_LABELS[things_mode] or "off"
      fbar:print(1, 1, st.pi_brand("π"))
      fbar:print(3, 1, st.dim("H"))

      local hits = {
        { id = "home", x1 = 1, x2 = 4 },
      }
      local inb_txt = inbox_n > 0 and ("▲" .. tostring(inbox_n) .. "(I)") or "Inb(I)"
      local inb_st = inbox_n > 0 and st.warn_bold or st.dim
      local th_txt = "≡" .. things_lbl .. "(L)"
      local th_st = things_mode ~= "none" and st.cyan or st.dim
      local set_txt = "⚙(S)"
      local right_str = inb_txt .. " " .. th_txt .. " " .. set_txt
      local total_w = rex.text.width(right_str)
      local rx = math.max(5, fbar.width - total_w + 1)

      ui.print_spans(fbar, rx, 1, {
        { text = inb_txt, style = inb_st },
        { text = " ", style = st.plain },
        { text = th_txt, style = th_st },
        { text = " ", style = st.plain },
        { text = set_txt, style = st.dim },
      })

      local inb_w = rex.text.width(inb_txt)
      local th_w = rex.text.width(th_txt)
      local set_w = rex.text.width(set_txt)
      hits[#hits + 1] = { id = "inbox", x1 = rx, x2 = rx + inb_w - 1 }
      hits[#hits + 1] = { id = "things", x1 = rx + inb_w + 1, x2 = rx + inb_w + th_w }
      hits[#hits + 1] = { id = "settings", x1 = rx + inb_w + th_w + 2, x2 = rx + inb_w + th_w + set_w + 1 }
      block.cache.footer_hits = hits
    end,
  }
end

return M
