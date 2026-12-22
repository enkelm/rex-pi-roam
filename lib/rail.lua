-- 1:1 Pi Roam Left Rail custom Lua block (com.enkelm.piroam.rail)
-- Matches Pi Roam's left rail: + New, Search, Pinned, Projects/Sessions tree with
-- relative times & status marks, 3-state Things layers toggle, Archive fold, and bottom footer.

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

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

local function session_end_cell(row)
  local p = row.presence
  local att = (type(p) == "table" and p.attention) or row.attention
  if att == "working" then return "●", ui.styles.warn_bold end
  if att == "needs-you" then return "•", ui.styles.accent end
  if att == "failed" then return "✕", ui.styles.err_bold end
  local touched = (type(p) == "table" and p.touchedAt) or row.touchedAt
  return ui.time_ago(touched), ui.styles.dim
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

  -- Top fixed action rows matching Pi Roam screenshot
  if query == "" then
    rows[#rows + 1] = { kind = "action_new", label = "+ New", end_text = "", style = ui.styles.plain }
    rows[#rows + 1] = { kind = "action_search", label = "⌕ Search", end_text = "", style = ui.styles.plain }
  end

  -- Pinned section
  if #pinned > 0 then
    local matching_pins = {}
    for _, p in ipairs(pinned) do
      if matches(p.name) then matching_pins[#matching_pins + 1] = p end
    end
    if #matching_pins > 0 then
      rows[#rows + 1] = { kind = "header", label = "Pinned", end_text = tostring(#matching_pins), style = ui.styles.dim }
      for _, p in ipairs(matching_pins) do
        local sid = p.row or p.workspace
        local end_txt, end_st = session_end_cell(p)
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
          rows[#rows + 1] = {
            kind = "thing",
            workspace = concrete_ws,
            thing = th.thing,
            thing_kind = th.kind,
            name = th.name or "(doc)",
            raw = th,
            label = indent .. "≡ " .. (th.name or "(doc)"),
            end_text = ui.kind_badge(th.kind),
            end_style = ui.styles.thing,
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
      if matches(s.name) then
        local end_txt, end_st = session_end_cell(s)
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
          end_text = "",
          end_style = ui.styles.dim,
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
            end_style = ui.styles.thing,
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
  return rows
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
    hub.navigate(block.id, { mode = "search", title = "Search" }, { new_split = new_split })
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
      block.cache.filtering = false
      block.cache.filter_field = rex.tui.field()
      block.cache.rows = {}

      block:set_title("Pi Roam")
      hub.register_rail(block)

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
      hub.unregister_rail(block.id)
      bridge.unsubscribe("rail:" .. block.id)
      bridge.off_status("rail:" .. block.id)
    end,
    on = {
      mouse = function(block, ev)
        if not ev or not block.cache.last_list then return end
        if ev.action == "press" or ev.type == "press" or ev.button == "left" then
          local ok, idx = pcall(function() return block.cache.last_list:at(ev.x, ev.y) end)
          if ok and type(idx) == "number" and idx >= 1 then
            local prev = block.cache.selected
            block.cache.selected = idx
            local r = (block.cache.rows or {})[idx]
            if r and (r.kind == "action_new" or r.kind == "action_search" or r.kind == "archive_toggle" or prev == idx or (ev.clicks or 1) >= 2) then
              activate_row(block, false)
            else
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

      local r = (block.cache.rows or {})[block.cache.selected or 1]

      if k == "j" or k == "down" then
        move_selection(block, 1)
      elseif k == "k" or k == "up" then
        move_selection(block, -1)
      elseif k == "g" then
        block.cache.selected = 1
        block:redraw()
      elseif k == "G" then
        block.cache.selected = math.max(1, #(block.cache.rows or {}))
        block:redraw()
      elseif k == "enter" or k == "l" or k == "right" then
        activate_row(block, false)
      elseif k == "o" then
        activate_row(block, true)
      elseif k == "h" or k == "left" then
        if r and r.kind == "project" and r.expanded then
          block.state.expanded[r.workspace] = false
          sync_expanded(block)
          block:redraw()
        end
      elseif k == "/" then
        block.cache.filtering = true
        block:redraw()
      elseif k == "n" then
        hub.navigate(block.id, { mode = "start", title = "New Session" })
      elseif k == "N" or k == "P" then
        prompt_new_project(block)
      elseif k == "t" then
        prompt_new_thing(block)
      elseif k == "s" then
        hub.navigate(block.id, { mode = "search", title = "Search" })
      elseif k == "H" then
        if r and r.kind == "thing" then
          local next_h = not (r.raw and r.raw.hidden == true)
          bridge.request("hide_thing", { workspace = r.workspace, thing = r.thing, hidden = next_h }, function(ok, err)
            set_toast(block, ok and (next_h and "Disabled here" or "Enabled here") or tostring(err), not ok)
          end)
        else
          hub.navigate(block.id, { mode = "home", title = "Home" })
        end
      elseif k == "I" then
        hub.navigate(block.id, { mode = "inbox", title = "Inbox" })
      elseif k == "S" then
        local ws = ""
        local name = "Global"
        if r and r.kind == "project" then ws, name = r.workspace, r.name
        elseif r and r.kind == "session" then ws, name = r.session, r.name end
        hub.navigate(block.id, { mode = "settings", workspace = ws, title = name .. " Settings" })
      elseif k == "L" then
        local cur = block.state.things_mode or "none"
        local next_idx = 1
        for i, m in ipairs(THINGS_MODES) do
          if m == cur then next_idx = (i % #THINGS_MODES) + 1 break end
        end
        block.state.things_mode = THINGS_MODES[next_idx]
        set_toast(block, "Things layer: " .. block.state.things_mode)
      elseif k == "p" and r and r.kind == "session" then
        local next_pin = not r.pinned
        bridge.request("pin_session", { session = r.session, pinned = next_pin }, function(ok, err)
          set_toast(block, ok and (next_pin and "Pinned" or "Unpinned") or tostring(err), not ok)
        end)
      elseif k == "r" and r and (r.kind == "session" or r.kind == "project" or r.kind == "thing") then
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
      elseif k == "a" and r and (r.kind == "session" or r.kind == "project") then
        bridge.request("archive_workspace", {
          parent = r.parent or "",
          workspace = r.session or r.workspace,
          archived = true,
        }, function(ok, err)
          set_toast(block, ok and ("Archived " .. r.name) or tostring(err), not ok)
        end)
      elseif k == "d" or k == "D" then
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
      elseif k == "R" then
        bridge.restart()
        set_toast(block, "Reconnecting…")
      elseif k == "q" then
        block:close()
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local data = block.cache.data or {}
      local instance = data.instance or "default"
      local dot = bridge.status.connected and st.ok("● ") or st.warn("○ ")
      local me_name = (data.me and data.me.name) or (bridge.status.me and bridge.status.me.name) or ""

      -- Top rail header matching screenshot: [π ● default]        [Enkelm]
      local top, body = frame:cut_top(2)
      local r1 = top:row(1)
      r1:print(1, 1, st.bold("π "))
      r1:print(3, 1, dot)
      r1:print(5, 1, st.plain(instance))
      if me_name ~= "" and frame.width >= 20 then
        r1:print_right(1, st.dim(me_name))
      end
      ui.hline(top:row(2), 1, st.divider)

      -- Optional inline quick-filter bar
      if block.cache.filtering or (block.cache.filter_field and block.cache.filter_field.text ~= "") then
        local frow
        frow, body = body:cut_top(1)
        frow:print(1, 1, st.accent("/ "))
        local _, fin = frow:cut_left(2)
        fin:field(block.cache.filter_field, { focused = block.cache.filtering, placeholder = "Filter…" })
      end

      -- Footer matching screenshot: divider + [π H  Inbox I  ≡ L  ⚙ S]
      local mid, foot = body:cut_bottom(2)
      local toast_area
      if block.cache.toast or (not bridge.status.connected and bridge.status.error) then
        mid, toast_area = mid:cut_bottom(1)
      end

      -- Rail list
      local rows = build_rail_rows(block)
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
          local lbl_st = r.active and st.bold or r.style or st.plain
          local end_st = r.end_style or st.dim
          items[#items + 1] = {
            lbl_st(r.label),
            end_st(r.end_text or ""),
          }
        end
        block.cache.last_list = mid:list{
          items = items,
          columns = {
            { width = "auto" },
            { width = 6 },
          },
          selected = block.cache.selected or 1,
        }
      end

      if toast_area then
        local msg = block.cache.toast or bridge.status.error or ""
        local ts = (block.cache.toast_err or not bridge.status.connected) and st.err or st.ok
        toast_area:print(1, 1, ts(msg))
      end

      -- Bottom rail icon bar
      ui.hline(foot:row(1), 1, st.divider)
      local fbar = foot:row(2)
      local inbox_n = #(data.inbox or bridge.inbox or {})
      local things_lbl = THINGS_LABELS[block.state.things_mode or "none"] or "off"
      fbar:print(1, 1, st.bold("π"))
      fbar:print(3, 1, st.dim("H"))
      local right_parts = {}
      if inbox_n > 0 then
        right_parts[#right_parts + 1] = "📥" .. tostring(inbox_n) .. "(I)"
      else
        right_parts[#right_parts + 1] = "Inb(I)"
      end
      right_parts[#right_parts + 1] = "≡" .. things_lbl .. "(L)"
      right_parts[#right_parts + 1] = "⚙(S)"
      fbar:print_right(1, st.dim(table.concat(right_parts, " ")))
    end,
  }
end

return M
