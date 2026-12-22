-- Non-Chat workspace screens for `com.enkelm.piroam.main`:
--   start | home | settings | inbox | search | inline thing

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local CODING_TOOLS = { "read", "write", "edit", "bash" }

local function is_switch_kind(kind)
  return kind == "pi.prompt.agents-files"
    or kind == "pi.prompt.skills"
    or kind == "pi.prompt.templates"
    or kind == "pi.tools.coding"
end

local function is_defaults_kind(kind)
  return kind == "pi.sessions.defaults"
end

local function format_defaults_location(loc)
  if type(loc) ~= "table" then return "Scratch (This device)" end
  if loc.kind == "folder" and loc.location then
    return ui.short_path(loc.location.folder or "")
  elseif loc.kind == "scratch" then
    return "Scratch (" .. tostring(loc.machine or "This device") .. ")"
  end
  return "Scratch (This device)"
end

local function build_defaults_rows(data)
  local d = data and data.content and data.content.state and data.content.state.defaults or {}
  local m = d.model
  local model_str = "(none — choose model)"
  if type(m) == "table" and m.model then
    model_str = tostring(m.model) .. ((m.thinking and m.thinking ~= "off") and (" · " .. tostring(m.thinking)) or "")
  end
  return {
    { key = "model",     mode = "defaults_model",    label = "Default Model",  desc = model_str,                       raw = m },
    { key = "shared",    mode = "defaults_shared",   label = "Shared",         desc = d.shared == true and "true" or "false", enabled = d.shared == true },
    { key = "location",  mode = "defaults_location", label = "Default Folder", desc = format_defaults_location(d.location), raw = d.location },
    { key = "opensWith", mode = "readonly",          label = "Opens With",     desc = tostring(d.opensWith or "(default)") },
  }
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
  if kind == "pi.html-widgets.widget" then
    local ver = content.version or 1
    local updated = content.writtenAt and ui.time_ago(content.writtenAt) or ""
    local lines = {
      "Version:    v" .. tostring(ver) .. (updated ~= "" and ("  (updated " .. updated .. ")") or ""),
      "Frames:     " .. tostring(content.framesCount or 0) .. " open · " .. tostring(content.presentCount or 0) .. " present",
    }
    local errs = type(content.errors) == "table" and content.errors or {}
    if #errs > 0 then
      lines[#lines + 1] = ""
      lines[#lines + 1] = "Runtime / CSP Errors (" .. tostring(#errs) .. "):"
      for _, e in ipairs(errs) do
        lines[#lines + 1] = "  [" .. tostring(e.kind or "error") .. "] " .. tostring(e.text or "")
      end
    end
    if content.error then
      lines[#lines + 1] = ""
      lines[#lines + 1] = "Read note:  " .. tostring(content.error)
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "HTML Source:"
    lines[#lines + 1] = string.rep("─", 48)
    local html = content.html or ""
    lines[#lines + 1] = html ~= "" and html or "(HTML source unavailable — press B to render in browser or E to write new HTML)"
    return table.concat(lines, "\n")
  end
  if kind == "pi.canvas.board" then
    local count = tonumber(content.itemCount) or 0
    local here_n = tonumber(content.hereCount) or 0
    local lines = {
      "Items:      " .. tostring(count),
      "Viewers:    " .. tostring(here_n) .. ((type(content.viewers) == "table" and #content.viewers > 0) and (" (" .. table.concat(content.viewers, ", ") .. ")") or ""),
    }
    if type(content.byKind) == "table" then
      local parts = {}
      local ks = {}
      for k in pairs(content.byKind) do ks[#ks + 1] = k end
      table.sort(ks)
      for _, k in ipairs(ks) do
        parts[#parts + 1] = tostring(k) .. ": " .. tostring(content.byKind[k])
      end
      if #parts > 0 then
        lines[#lines + 1] = "Breakdown:  " .. table.concat(parts, " · ")
      end
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Press B to open this Canvas board in " .. ui.browser_label() .. ", O for external browser, or S to sign in."
    return table.concat(lines, "\n")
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

function M.new(ctx)
  local set_toast = ctx.set_toast
  local navigate_to = ctx.navigate_to
  local open_native_modal = ctx.open_native_modal
  local in_rect = ctx.in_rect
  local draw_composer_dock = ctx.draw_composer_dock
  local match_slash_commands = ctx.match_slash_commands
  local detect_at_mention = ctx.detect_at_mention
  local build_mention_candidates = ctx.build_mention_candidates
  local slash_popup_height = ctx.slash_popup_height
  local mention_popup_height = ctx.mention_popup_height

  local function cycle_start_project(block)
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

  local function toggle_thing_switch_at(block, idx)
    local data = block.cache.thing_data or {}
    local kind = data.kind or block.state.kind or ""
    local ws = (data.row and data.row.from) or block.state.workspace or ""
    local item = (block.cache.switch_rows or {})[idx]
    if not item then return end
    if item.mode == "defaults_shared" then
      local next_val = not (item.enabled == true)
      bridge.request("set_defaults", {
        workspace = ws,
        thing = block.state.thing,
        fields = { shared = next_val },
      }, function(ok, err)
        set_toast(block, ok and ("Shared → " .. tostring(next_val)) or tostring(err), not ok)
      end)
      return
    elseif item.mode == "defaults_model" then
      open_native_modal(block, "model", nil, {
        target = "defaults",
        workspace = ws,
        thing = block.state.thing,
        current_model = item.raw,
        models = data.models,
      }, "Default Model")
      return
    elseif item.mode == "defaults_location" then
      open_native_modal(block, "location", nil, {
        target = "defaults",
        workspace = ws,
        thing = block.state.thing,
        current_location = item.raw,
      }, "Default Working Folder")
      return
    end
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

  local function draw_start(block, frame)
    local st = ui.styles
    local is_focused = (block.cache.focused ~= false)
    block.cache.hit = {}
    block.cache.main_list = nil

    local top, body = frame:cut_top(2)
    ui.print_spans(top:row(1), 2, 1, {
      { text = "π ", style = st.pi_brand },
      { text = "New Session", style = st.bold },
    })
    local me_name = (hub.rail_data and hub.rail_data.me and hub.rail_data.me.name) or ""
    if me_name ~= "" then top:row(1):print_right(1, st.dim(me_name .. " ")) end
    ui.hline(top:row(2), 1, is_focused and st.border_focus or st.divider)

    local mid, hints_row = body:cut_bottom(1)
    local toast_row
    if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

    local has_multiline = (block.cache.multiline_text ~= nil and block.cache.multiline_text ~= "")
    local comp_txt = has_multiline and "" or (block.cache.composer.text or "")
    local slash_matches = (block.cache.composing and not has_multiline) and match_slash_commands(comp_txt, block.cache.slash_dismissed) or nil
    local at_info = (block.cache.composing and not has_multiline and not slash_matches)
      and detect_at_mention(comp_txt, block.cache.mention_dismissed_at, block.cache.pending_mentions)
      or nil
    local mention_cands = at_info and build_mention_candidates(block, at_info.query) or nil
    local pop_h = slash_matches and slash_popup_height(slash_matches) or mention_popup_height(at_info, mention_cands)
    local cw = math.min(112, ui.chat_column_width(mid.width))
    local col = ui.center_column(mid, cw)
    local col_x0 = mid.width > cw and math.floor((mid.width - cw) / 2) or 0
    local needed_h = 12 + (has_multiline and 1 or 0) + pop_h
    local pad_top = math.max(1, math.floor((col.height - needed_h) / 2))
    local _, center = col:cut_top(pad_top)

    local heading = "What do you want to do?"
    local hpad = math.max(1, math.floor((center.width - #heading) / 2))
    center:print(math.max(1, math.floor(center.width / 2)), 1, st.pi_brand("π"))
    center:print(hpad, 3, st.bold(heading))

    local where_spans
    local where_w
    local proj_x_rel, proj_w
    local folder_x_rel, folder_w
    if block.cache.start_project then
      local prefix = "Work on "
      local p_txt = "[" .. block.cache.start_project.name .. " ▾]"
      where_spans = {
        { text = prefix, style = st.dim },
        { text = p_txt, style = st.project },
      }
      proj_x_rel = rex.text.width(prefix)
      proj_w = rex.text.width(p_txt)
      where_w = proj_x_rel + proj_w
      if block.cache.start_folder then
        local sep = " in "
        local f_txt = "[" .. ui.short_path(block.cache.start_folder) .. " ▾]"
        where_spans[#where_spans + 1] = { text = sep, style = st.dim }
        where_spans[#where_spans + 1] = { text = f_txt, style = st.location }
        folder_x_rel = where_w + rex.text.width(sep)
        folder_w = rex.text.width(f_txt)
        where_w = folder_x_rel + folder_w
      end
    elseif block.cache.start_folder then
      local prefix = "Work "
      local p_txt = "[without a project ▾]"
      local sep = " in "
      local f_txt = "[" .. ui.short_path(block.cache.start_folder) .. " ▾]"
      where_spans = {
        { text = prefix, style = st.dim },
        { text = p_txt, style = st.accent },
        { text = sep, style = st.dim },
        { text = f_txt, style = st.location },
      }
      proj_x_rel = rex.text.width(prefix)
      proj_w = rex.text.width(p_txt)
      folder_x_rel = proj_x_rel + proj_w + rex.text.width(sep)
      folder_w = rex.text.width(f_txt)
      where_w = folder_x_rel + folder_w
    else
      local prefix = "Work "
      local p_txt = "[without a project ▾]"
      where_spans = {
        { text = prefix, style = st.dim },
        { text = p_txt, style = st.accent },
      }
      proj_x_rel = rex.text.width(prefix)
      proj_w = rex.text.width(p_txt)
      where_w = proj_x_rel + proj_w
    end
    local wpad = math.max(1, math.floor((center.width - where_w) / 2))
    ui.print_spans(center, wpad, 5, where_spans)

    local where_y = 2 + pad_top + 5
    block.cache.hit.start_project = {
      y = where_y,
      x1 = col_x0 + wpad + proj_x_rel,
      x2 = col_x0 + wpad + proj_x_rel + proj_w - 1,
    }
    if folder_x_rel and folder_w then
      block.cache.hit.start_folder = {
        y = where_y,
        x1 = col_x0 + wpad + folder_x_rel,
        x2 = col_x0 + wpad + folder_x_rel + folder_w - 1,
      }
    end

    local _, comp_area = center:cut_top(6)
    local comp_start_y = 2 + pad_top + 6 + 1
    local sm = block.cache.start_model
    draw_composer_dock(block, comp_area, {
      col_width = cw,
      base_x0 = col_x0,
      show_dock = false,
      no_model = false,
      slash_matches = slash_matches,
      at_info = at_info,
      mention_cands = mention_cands,
      multiline_text = block.cache.multiline_text,
      model_name = sm and sm.model or nil,
      model_thinking = sm and sm.thinking or nil,
      model_label = "Choose a model (^P)",
      location_label = block.cache.start_folder and ui.short_path(block.cache.start_folder) or "This device",
      placeholder = "Message Pi… (/command or @mention)",
    }, comp_start_y)

    if toast_row then
      toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast))
    end

    hints_row:hints{
      { key = "^K", label = "project" },
      { key = "^P", label = "model" },
      { key = "^W", label = "folder" },
      { key = "^E", label = "nvim" },
      { key = "^B", label = "rail" },
    }
  end

  local function draw_home(block, frame)
    local st = ui.styles
    local is_focused = (block.cache.focused ~= false)
    local data = hub.rail_data or {}
    local me_name = (data.me and data.me.name) or "there"
    block.cache.hit = {}
    block.cache.main_list = nil

    local top, body = frame:cut_top(2)
    ui.print_spans(top:row(1), 2, 1, {
      { text = "π ", style = st.pi_brand },
      { text = "Pi Roam  Home", style = st.bold },
    })
    top:row(1):print_right(1, st.dim(me_name .. " "))
    ui.hline(top:row(2), 1, is_focused and st.border_focus or st.divider)

    local mid, hints_row = body:cut_bottom(1)
    local cw = math.min(120, ui.chat_column_width(mid.width))
    local col = ui.center_column(mid, cw)
    local col_x0 = mid.width > cw and math.floor((mid.width - cw) / 2) or 0
    col:print(2, 2, st.h1("Welcome, " .. me_name))
    col:print(2, 3, st.dim("Craft anything, with anyone, anywhere — natively inside Rex."))

    col:print(2, 5, st.h3("Apps"))
    local x = 4
    local home_chips = {}
    local chip_defs = {
      { id = "start",    label = "[1] New Session", style = st.new_action },
      { id = "inbox",    label = "[2] Inbox (" .. tostring(#(data.inbox or {})) .. ")", style = #(data.inbox or {}) > 0 and st.warn_bold or st.accent },
      { id = "settings", label = "[3] Settings", style = st.thing },
      { id = "search",   label = "[4] Search", style = st.search_action },
      { id = "plugins",  label = "[5] Plugins", style = st.cyan },
    }
    for _, c in ipairs(chip_defs) do
      col:print(x, 6, c.style(c.label))
      local cw = rex.text.width(c.label)
      home_chips[#home_chips + 1] = { id = c.id, y = 2 + 6, x1 = col_x0 + x, x2 = col_x0 + x + cw - 1 }
      x = x + cw + 3
    end
    block.cache.hit.home_chips = home_chips

    col:print(2, 8, st.h3("Model Providers"))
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
    col:print(2, y + 1, st.h3("Global Things (" .. tostring(#things) .. ")"))
    col:print(4, y + 2, st.dim("Press 3 to inspect/edit Global Things, or L in the Rail to toggle inline Things."))

    hints_row:hints{
      { key = "1", label = "new session" },
      { key = "2", label = "inbox" },
      { key = "3", label = "settings" },
      { key = "4", label = "search" },
      { key = "5", label = "plugins" },
      { key = "^B", label = "rail" },
    }
  end

  local function draw_settings(block, frame)
    local st = ui.styles
    local is_focused = (block.cache.focused ~= false)
    local data = hub.rail_data or {}
    local ws_id = block.state.workspace or ""
    local ws = (data.workspaces and data.workspaces[ws_id]) or (data.workspaces and data.workspaces[""]) or {}
    local things = ws.things or {}
    block.cache.hit = {}
    block.cache.main_list = nil

    local top, body = frame:cut_top(2)
    top:row(1):print(2, 1, st.accent("⚙ " .. (block.state.title ~= "" and block.state.title or "Global Settings")))
    top:row(1):print_right(1, st.dim(tostring(#things) .. " things "))
    ui.hline(top:row(2), 1, is_focused and st.border_focus or st.divider)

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
          ui.kind_style(th.kind)(ui.kind_badge(th.kind)),
          th.name or "(unnamed)",
          st.dim(ui.short_kind(th.kind)),
          st.dim(table.concat(flags, " ")),
        }
      end
      local list_opts = {
        items = items,
        columns = {
          { title = "Type", width = 6 },
          { title = "Thing", width = "auto" },
          { title = "Kind", width = 24 },
          { title = "State", width = 12 },
        },
        selected = block.cache.list_sel or 1,
      }
      if not is_focused then list_opts.selected_style = st.plain end
      block.cache.main_list = mid:list(list_opts)
    end

    if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
    hints_row:hints{
      { key = "↵", label = "inspect/edit" },
      { key = "a", label = "add thing" },
      { key = "H", label = "disable/enable" },
      { key = "r", label = "rename" },
      { key = "d", label = "delete" },
      { key = "^B", label = "rail" },
    }
  end

  local function draw_inbox(block, frame)
    local st = ui.styles
    local is_focused = (block.cache.focused ~= false)
    local reqs = (hub.rail_data and hub.rail_data.inbox) or bridge.inbox or {}
    block.cache.hit = {}
    block.cache.main_list = nil

    local top, body = frame:cut_top(2)
    top:row(1):print(2, 1, (#reqs > 0 and st.warn_bold or st.ok_bold)("📥 Inbox · Waiting for me (" .. tostring(#reqs) .. ")"))
    ui.hline(top:row(2), 1, is_focused and st.border_focus or st.divider)

    local mid, hints_row = body:cut_bottom(1)
    local toast_row
    if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

    if #reqs == 0 then
      local col = ui.center_column(mid, 60)
      col:print(2, 3, st.ok_bold("✓ All caught up"))
      col:print(2, 4, st.dim("No agent requests are waiting for your response."))
    else
      local items = {}
      for _, req in ipairs(reqs) do
        local title = type(req.title) == "string" and req.title or req.type or req.request
        items[#items + 1] = { st.warn_bold("▲"), title, st.link(req.place or ""), st.dim(req.asker or "") }
      end
      local list_opts = {
        items = items,
        columns = {
          { width = 2 },
          { title = "Request", width = "auto" },
          { title = "Place", width = 18 },
          { title = "From", width = 14 },
        },
        selected = block.cache.list_sel or 1,
      }
      if not is_focused then list_opts.selected_style = st.plain end
      block.cache.main_list = mid:list(list_opts)
    end

    if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
    hints_row:hints{
      { key = "a", label = "approve" },
      { key = "x", label = "decline" },
      { key = "r", label = "reply" },
      { key = "j/k", label = "move" },
      { key = "^B", label = "rail" },
    }
  end

  local function draw_search(block, frame)
    local st = ui.styles
    local is_focused = (block.cache.focused ~= false)
    block.cache.hit = {}
    block.cache.main_list = nil

    local top, body = frame:cut_top(2)
    top:row(1):print(2, 1, st.search_action("⌕ Search Pi Roam"))
    ui.hline(top:row(2), 1, is_focused and st.border_focus or st.divider)

    local srow, rest = body:cut_top(2)
    srow:row(1):print(2, 1, st.accent("⌕ "))
    local _, sfield = srow:row(1):cut_left(3)
    sfield:field(block.cache.search_field, {
      focused = block.cache.composing and is_focused,
      placeholder = "Search sessions, transcripts, and things… (Enter to search)",
    })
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
        items[#items + 1] = { st.accent(title), snip, st.dim(ui.time_ago(h.messageAt)) }
      end
      local list_opts = {
        items = items,
        columns = {
          { title = "Session", width = 22 },
          { title = "Match", width = "auto" },
          { title = "When", width = 6 },
        },
        selected = block.cache.list_sel or 1,
      }
      if not is_focused then list_opts.selected_style = st.plain end
      block.cache.main_list = mid:list(list_opts)
    end

    hints_row:hints{
      { key = "↵", label = block.cache.composing and "search" or "open" },
      { key = "Esc/i", label = "toggle list/input" },
      { key = "j/k", label = "move" },
      { key = "^B", label = "rail" },
    }
  end

  local function draw_thing(block, frame)
    local st = ui.styles
    local is_focused = (block.cache.focused ~= false)
    local data = block.cache.thing_data or {}
    local row = data.row or {}
    local kind = data.kind or block.state.kind or ""
    local title = row.name or block.state.title or "Thing"
    block.cache.hit = {}
    block.cache.main_list = nil

    local top, body = frame:cut_top(2)
    ui.print_spans(top:row(1), 2, 1, {
      { text = "π ", style = st.pi_brand },
      { text = title, style = st.bold },
    })
    top:row(1):print_right(1, ui.kind_style(kind)(ui.kind_badge(kind) .. " · " .. ui.short_kind(kind) .. " "))
    ui.hline(top:row(2), 1, is_focused and st.border_focus or st.divider)

    local mid, hints_row = body:cut_bottom(1)
    local toast_row
    if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

    local has_rex_widget = (kind == "pi.markdown-documents.document" and type(data.content and data.content.rexWidget) == "table")
    if has_rex_widget and mid.height >= 4 then
      local banner
      banner, mid = mid:cut_top(2)
      local brow = banner:row(1)
      local lx = 2
      local lead = "⊞ Rex TUI Widget"
      brow:print(lx, 1, st.ok_bold(lead))
      lx = lx + rex.text.width(lead) + 2
      local btn_txt = "[W] Open as Interactive TUI Widget"
      local bw = rex.text.width(btn_txt)
      local banner_hits = {}
      if lx + bw <= brow.width then
        brow:print(lx, 1, st.accent(btn_txt))
        banner_hits[#banner_hits + 1] = { id = "open_rex_widget", y = 3, x1 = lx, x2 = lx + bw - 1 }
      end
      block.cache.hit.web_banner = banner_hits
      ui.hline(banner:row(2), 1, st.divider)
    elseif ui.is_web_thing_kind(kind) and mid.height >= 4 then
      local banner
      banner, mid = mid:cut_top(2)
      local brow = banner:row(1)
      local content = data.content or {}
      local engine_lbl = ui.browser_label()
      local is_widget = (kind == "pi.html-widgets.widget")
      local lx = 2
      local lead = is_widget
        and ("◈ v" .. tostring(content.version or 1))
        or ("◫ " .. tostring(content.itemCount or 0) .. " items")
      brow:print(lx, 1, (is_widget and st.thing or st.cyan)(lead))
      lx = lx + rex.text.width(lead) + 2

      local banner_hits = {}
      local btns = {
        { id = "browser",  text = "[B] " .. engine_lbl, style = st.accent },
        { id = "external", text = "[O] External",       style = st.link },
        { id = "signin",   text = "[S] Sign In",        style = st.warn_bold },
      }
      if is_widget then
        btns[#btns + 1] = { id = "edit_html", text = "[E] nvim HTML", style = st.ok }
      end
      for _, b in ipairs(btns) do
        local bw = rex.text.width(b.text)
        if lx + bw <= brow.width then
          brow:print(lx, 1, b.style(b.text))
          banner_hits[#banner_hits + 1] = { id = b.id, y = 3, x1 = lx, x2 = lx + bw - 1 }
          lx = lx + bw + 2
        end
      end
      block.cache.hit.web_banner = banner_hits
      ui.hline(banner:row(2), 1, st.divider)
    end

    if (is_switch_kind(kind) or is_defaults_kind(kind)) and #(block.cache.switch_rows or {}) > 0 then
      local items = {}
      for _, r in ipairs(block.cache.switch_rows) do
        local check
        if r.mode == "readonly" then
          check = st.dim("  ·  ")
        elseif r.mode == "defaults_model" then
          check = st.model_name("  ◈  ")
        elseif r.mode == "defaults_location" then
          check = st.location("  🖥  ")
        elseif r.enabled then
          check = st.ok_bold("[ ✓ ]")
        else
          check = st.err("[   ]")
        end
        items[#items + 1] = {
          check,
          st.bold(r.label),
          (r.mode == "defaults_model" and st.model_name or r.mode == "defaults_location" and st.location or st.dim)(r.desc),
        }
      end
      local list_opts = {
        items = items,
        columns = { { title = "State", width = 6 }, { title = "Setting", width = 18 }, { title = "Value", width = "auto" } },
        selected = block.cache.list_sel or 1,
      }
      if not is_focused then list_opts.selected_style = st.plain end
      block.cache.main_list = mid:list(list_opts)
    else
      mid:text_view(block.cache.tv)
    end

    if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
    if is_switch_kind(kind) or is_defaults_kind(kind) then
      hints_row:hints{ { key = "Space/↵", label = is_defaults_kind(kind) and "edit/toggle" or "toggle" }, { key = "j/k", label = "move" }, { key = "H", label = "hide" }, { key = "y", label = "copy" } }
    elseif kind == "pi.html-widgets.widget" then
      hints_row:hints{ { key = "B", label = ui.browser_label() }, { key = "O", label = "external" }, { key = "S", label = "sign in" }, { key = "E", label = "nvim HTML" }, { key = "j/k", label = "scroll" }, { key = "y", label = "copy" } }
    elseif kind == "pi.canvas.board" then
      hints_row:hints{ { key = "B", label = ui.browser_label() }, { key = "O", label = "external" }, { key = "S", label = "sign in" }, { key = "j/k", label = "scroll" }, { key = "y", label = "copy" } }
    elseif kind == "pi.markdown-documents.document" or kind == "pi.prompt.instructions" then
      local h = {}
      if has_rex_widget then
        h[#h + 1] = { key = "W", label = "TUI widget" }
      end
      h[#h + 1] = { key = "E", label = "nvim" }
      h[#h + 1] = { key = "a", label = "append" }
      h[#h + 1] = { key = "e", label = "edit" }
      h[#h + 1] = { key = "j/k", label = "scroll" }
      h[#h + 1] = { key = "y", label = "copy" }
      hints_row:hints(h)
    else
      hints_row:hints{ { key = "j/k", label = "scroll" }, { key = "H", label = "hide" }, { key = "y", label = "copy" } }
    end
  end

  local function draw(block, frame, mode)
    if mode == "start" then draw_start(block, frame)
    elseif mode == "home" then draw_home(block, frame)
    elseif mode == "settings" then draw_settings(block, frame)
    elseif mode == "inbox" then draw_inbox(block, frame)
    elseif mode == "search" then draw_search(block, frame)
    elseif mode == "thing" then draw_thing(block, frame)
    else draw_start(block, frame) end
  end

  local function mouse(block, x, y, mode)
    local hit = block.cache.hit or {}

    if mode == "home" then
      for _, c in ipairs(hit.home_chips or {}) do
        if in_rect(x, y, c) then
          if c.id == "start" then navigate_to(block, { mode = "start" })
          elseif c.id == "inbox" then open_native_modal(block, "inbox", { mode = "inbox", title = "Inbox" })
          elseif c.id == "settings" then navigate_to(block, { mode = "settings", workspace = "", title = "Global Settings" })
          elseif c.id == "search" then open_native_modal(block, "search", { mode = "search", title = "Search" })
          elseif c.id == "plugins" then open_native_modal(block, "plugins") end
          return true
        end
      end
      return true
    end

    if mode == "search" and in_rect(x, y, hit.search_input) then
      block.cache.composing = true
      block:redraw()
      return true
    end

    if mode == "thing" and hit.web_banner then
      for _, bh in ipairs(hit.web_banner) do
        if in_rect(x, y, bh) then
          local data = block.cache.thing_data or {}
          local tkind = data.kind or block.state.kind or ""
          local ws = (data.row and data.row.from and data.row.from ~= "" and data.row.from) or block.state.workspace or ""
          local ttl = (data.row and data.row.name) or block.state.title or "Web Thing"
          if bh.id == "browser" then
            ui.open_pi_url_in_browser(block.id, { workspace = ws, thing = block.state.thing }, {
              block = block,
              label = ttl,
              on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
            })
          elseif bh.id == "external" then
            ui.open_pi_url_in_browser(block.id, { workspace = ws, thing = block.state.thing }, {
              block = block,
              external = true,
              label = ttl,
              on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
            })
          elseif bh.id == "signin" then
            ui.open_pi_signin_in_browser(block.id, {
              block = block,
              on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
            })
          elseif bh.id == "open_rex_widget" then
            local rw = data.content and data.content.rexWidget
            local wtitle = (type(rw) == "table" and rw.title) or ttl
            local active_sess = (hub.active_target and hub.active_target.session) or ws
            local conv = tostring((hub.active_target and hub.active_target.conversation) or "1")
            local _, werr = ui.open_split(block.id, "com.enkelm.piroam.widget", wtitle, {
              workspace = ws,
              thing = block.state.thing,
              title = wtitle,
              session = active_sess,
              conversation = conv,
            }, { direction = "horizontal", side = "after", ratio = 0.55 })
            if werr then set_toast(block, tostring(werr), true) end
          elseif bh.id == "edit_html" and tkind == "pi.html-widgets.widget" then
            ui.open_nvim_editor(block, {
              thing = block.state.thing,
              kind = tkind,
              workspace = ws,
              content = (data.content and data.content.html) or "",
              title = ttl,
              on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
            })
          end
          return true
        end
      end
    end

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
        return true
      end
    end

    return false
  end

  local function key(block, ev, k, ch, mode)
    if mode == "start" then
      if ch == "i" or k == "enter" then
        block.cache.composing = true
        block:redraw()
      elseif ch == "p" then
        open_native_modal(block, "project")
      elseif ch == "m" then
        open_native_modal(block, "model")
      elseif ch == "w" then
        open_native_modal(block, "location")
      elseif ch == "s" then
        open_native_modal(block, "search", { mode = "search", title = "Search" })
      elseif ch == "I" then
        open_native_modal(block, "inbox", { mode = "inbox", title = "Inbox" })
      end
      return
    end

    if mode == "home" then
      if ch == "1" then navigate_to(block, { mode = "start" })
      elseif ch == "2" then open_native_modal(block, "inbox", { mode = "inbox", title = "Inbox" })
      elseif ch == "3" then navigate_to(block, { mode = "settings", workspace = "", title = "Global Settings" })
      elseif ch == "4" then open_native_modal(block, "search", { mode = "search", title = "Search" })
      elseif ch == "5" then open_native_modal(block, "plugins") end
      return
    end

    if mode == "settings" then
      local things = block.cache.settings_things or {}
      local sel = things[block.cache.list_sel or 1]
      if ch == "j" or k == "down" then
        block.cache.list_sel = math.min(#things, (block.cache.list_sel or 1) + 1)
        block:redraw()
      elseif ch == "k" or k == "up" then
        block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1)
        block:redraw()
      elseif k == "enter" and sel then
        navigate_to(block, { mode = "thing", workspace = block.state.workspace or "", thing = sel.thing, kind = sel.kind, title = sel.name })
      elseif ch == "H" and sel then
        bridge.request("hide_thing", { workspace = block.state.workspace or "", thing = sel.thing, hidden = not sel.hidden }, function(ok, err)
          set_toast(block, ok and (sel.hidden and "Enabled here" or "Disabled here") or tostring(err), not ok)
        end)
      elseif ch == "r" and sel then
        local next_name = block:input{ title = "Rename Thing", value = sel.name or "" }
        if next_name and next_name ~= "" and next_name ~= sel.name then
          bridge.request("rename_thing", { workspace = block.state.workspace or "", thing = sel.thing, name = next_name }, function(ok, err)
            set_toast(block, ok and ("Renamed → " .. next_name) or tostring(err), not ok)
          end)
        end
      elseif (ch == "d" or ch == "D") and sel then
        if sel.fixed then
          set_toast(block, "Fixed thing (use H to disable here)", true)
          return
        end
        local c = block:input{ title = "Type yes to delete " .. tostring(sel.name or "") }
        if c == "yes" then
          bridge.request("remove_thing", { workspace = block.state.workspace or "", thing = sel.thing }, function(ok, err)
            set_toast(block, ok and "Deleted" or tostring(err), not ok)
          end)
        end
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
      if is_switch_kind(kind) or is_defaults_kind(kind) then
        local rows = block.cache.switch_rows or {}
        if ch == "j" or k == "down" then block.cache.list_sel = math.min(#rows, (block.cache.list_sel or 1) + 1); block:redraw(); return
        elseif ch == "k" or k == "up" then block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1); block:redraw(); return
        elseif k == "space" or ch == " " or k == "enter" then
          toggle_thing_switch_at(block, block.cache.list_sel or 1)
          return
        end
      end
      if ui.is_web_thing_kind(kind) then
        local ttl = (data.row and data.row.name) or block.state.title or "Web Thing"
        if ch == "B" then
          ui.open_pi_url_in_browser(block.id, { workspace = ws, thing = block.state.thing }, {
            block = block,
            label = ttl,
            on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
          })
          return
        elseif ch == "O" then
          ui.open_pi_url_in_browser(block.id, { workspace = ws, thing = block.state.thing }, {
            block = block,
            external = true,
            label = ttl,
            on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
          })
          return
        elseif ch == "S" then
          ui.open_pi_signin_in_browser(block.id, {
            block = block,
            on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
          })
          return
        elseif ch == "E" and kind == "pi.html-widgets.widget" then
          ui.open_nvim_editor(block, {
            thing = block.state.thing,
            kind = kind,
            workspace = ws,
            content = (data.content and data.content.html) or "",
            title = ttl,
            on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
          })
          return
        end
      end
      if kind == "pi.markdown-documents.document" and ch == "W" then
        local rw = data.content and data.content.rexWidget
        if type(rw) == "table" then
          local wtitle = rw.title or (data.row and data.row.name) or block.state.title or "TUI Widget"
          local active_sess = (hub.active_target and hub.active_target.session) or ws
          local conv = tostring((hub.active_target and hub.active_target.conversation) or "1")
          local _, werr = ui.open_split(block.id, "com.enkelm.piroam.widget", wtitle, {
            workspace = ws,
            thing = block.state.thing,
            title = wtitle,
            session = active_sess,
            conversation = conv,
          }, { direction = "horizontal", side = "after", ratio = 0.55 })
          if werr then set_toast(block, tostring(werr), true) end
          return
        end
      end
      if (kind == "pi.markdown-documents.document" or kind == "pi.prompt.instructions") and ch == "E" then
        local cur = kind == "pi.markdown-documents.document"
          and (data.content and data.content.markdown or "")
          or (data.content and data.content.state and data.content.state.text or "")
        ui.open_nvim_editor(block, {
          thing = block.state.thing,
          kind = kind,
          workspace = ws,
          content = cur,
          title = (data.row and data.row.name) or block.state.title or "doc",
          on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
        })
        return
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
  end

  return {
    is_defaults_kind = is_defaults_kind,
    build_defaults_rows = build_defaults_rows,
    build_thing_switches = build_thing_switches,
    format_thing_body = format_thing_body,
    cycle_start_project = cycle_start_project,
    draw = draw,
    mouse = mouse,
    key = key,
  }
end

return M
