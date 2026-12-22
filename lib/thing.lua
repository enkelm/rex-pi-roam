-- Pi Roam Thing Inspector & Editor custom Lua block (com.enkelm.piroam.thing)
-- Renders & edits Markdown documents, Instructions, Boolean/Tool config switches,
-- Inbox approval requests, and generic metadata/state for any Thing kind.

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local modal = require("rex-pi-roam.lib.modal")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local CODING_TOOLS = { "read", "write", "edit", "bash" }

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

local function build_switch_rows(block)
  local data = block.cache.data or {}
  local kind = data.kind or block.state.kind
  local content = data.content or {}
  local state = content.state or {}
  local rows = {}

  if kind == "pi.tools.coding" then
    local disabled_set = {}
    for _, t in ipairs(state.disabled or {}) do
      disabled_set[t] = true
    end
    for _, tool in ipairs(CODING_TOOLS) do
      local enabled = not disabled_set[tool]
      rows[#rows + 1] = {
        key = tool,
        mode = "coding_tool",
        enabled = enabled,
        label = tool,
        desc = enabled and "enabled" or "disabled",
      }
    end
    rows[#rows + 1] = {
      key = "maxLines",
      mode = "readonly",
      label = "maxLines",
      desc = tostring(state.maxLines or ""),
    }
    rows[#rows + 1] = {
      key = "maxBytes",
      mode = "readonly",
      label = "maxBytes",
      desc = tostring(state.maxBytes or ""),
    }
    return rows
  end

  local keys = {}
  for k, v in pairs(state) do
    if type(v) == "boolean" then
      keys[#keys + 1] = k
    end
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local enabled = state[k] == true
    rows[#rows + 1] = {
      key = k,
      mode = "bool_switch",
      enabled = enabled,
      label = k,
      desc = enabled and "on" or "off",
    }
  end
  return rows
end

local function format_thing_text(block)
  if block.state.request and block.state.request ~= "" then
    local req = block.cache.request_data
    if not req then return "Loading request…" end
    local lines = {
      "Request:  " .. tostring(type(req.title) == "string" and req.title or req.type or req.request),
      "Place:    " .. tostring(req.place or req.workspace or ""),
      "Asker:    " .. tostring(req.asker or ""),
      "Rule:     " .. tostring(req.rule and req.rule.kind or ""),
      "",
      "Why:",
      tostring(req.why or "(none)"),
      "",
      "Description:",
      tostring(req.description or "(none)"),
      "",
      "Input:",
      ui.pretty_json(req.input),
    }
    return table.concat(lines, "\n")
  end

  local data = block.cache.data
  if not data then return "Loading Thing…" end
  local kind = data.kind or block.state.kind or ""
  local content = data.content or {}
  local row = data.row or {}

  if kind == "pi.markdown-documents.document" then
    if content.error then
      return "Error reading document: " .. tostring(content.error)
    end
    local md = content.markdown or ""
    if md == "" then
      return "(empty Markdown document — press a to append text or e to replace)"
    end
    return md
  end

  if kind == "pi.prompt.instructions" then
    local txt = content.state and content.state.text or ""
    if txt == "" then
      return "(empty instructions — press a to append or e to edit)"
    end
    return txt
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
    "Name:       " .. tostring(row.name or block.state.title or "(unnamed)"),
    "Kind:       " .. tostring(kind),
    "Thing ID:   " .. tostring(data.thing or block.state.thing or ""),
    "Workspace:  " .. tostring(row.from or data.workspace or "Root"),
    "Flags:      " .. table.concat({
      row.fixed and "fixed" or nil,
      row.hidden and "hidden" or nil,
      row.kept and ("kept:" .. tostring(row.kept.file or row.kept.keeper)) or nil,
      row.available == false and "unavailable" or nil,
    }, ", "),
  }
  if row.ticks and #row.ticks > 0 then
    lines[#lines + 1] = "Ticks:      " .. table.concat(row.ticks, ", ")
  end
  if content.type == "state" and content.state then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "State:"
    lines[#lines + 1] = ui.pretty_json(content.state)
  elseif content.type == "error" then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Note: " .. tostring(content.error)
  end
  return table.concat(lines, "\n")
end

local function subscribe_target(block)
  if block.state.request and block.state.request ~= "" then
    bridge.subscribe("req:" .. block.id, "request", {
      request = block.state.request,
    }, function(_, data)
      block.cache.request_data = data
      block.cache.tv.text = format_thing_text(block)
      local t = (data and type(data.title) == "string" and data.title) or "Request"
      block:set_title("π " .. t)
      block:redraw()
    end)
    return
  end

  if not block.state.thing or block.state.thing == "" then return end
  bridge.subscribe("th:" .. block.id, "thing", {
    workspace = block.state.workspace or "",
    thing = block.state.thing,
    kind = block.state.kind,
  }, function(_, data)
    block.cache.data = data
    if data and data.kind then block.state.kind = data.kind end
    if data and data.row and data.row.name then
      block.state.title = data.row.name
      block:set_title("π " .. data.row.name)
    end
    if is_defaults_kind(data and data.kind or block.state.kind) then
      block.cache.switch_rows = build_defaults_rows(data)
    else
      block.cache.switch_rows = build_switch_rows(block)
    end
    block.cache.tv.text = format_thing_text(block)
    block:redraw()
  end)
end

local function toggle_selected_switch(block)
  local rows = block.cache.switch_rows or {}
  local item = rows[block.cache.selected or 1]
  if not item or item.mode == "readonly" then return end

  local data = block.cache.data or {}
  local kind = data.kind or block.state.kind
  local ws = (data.row and data.row.from) or block.state.workspace or ""
  local thing = block.state.thing

  if item.mode == "defaults_shared" then
    local next_val = not (item.enabled == true)
    bridge.request("set_defaults", {
      workspace = ws,
      thing = thing,
      fields = { shared = next_val },
    }, function(ok, err)
      set_toast(block, ok and ("Shared → " .. tostring(next_val)) or ("Update failed: " .. tostring(err)), not ok)
    end)
    return
  elseif item.mode == "defaults_model" then
    hub.open_float(block.id, {
      kind = "model",
      label = "Default Model",
      extra = {
        target = "defaults",
        workspace = ws,
        thing = thing,
        current_model = item.raw,
        models = data.models,
      },
    }, modal.BOUNDS.model)
    return
  elseif item.mode == "defaults_location" then
    hub.open_float(block.id, {
      kind = "location",
      label = "Default Working Folder",
      extra = {
        target = "defaults",
        workspace = ws,
        thing = thing,
        current_location = item.raw,
      },
    }, modal.BOUNDS.location)
    return
  end

  if item.mode == "bool_switch" then
    local next_val = not item.enabled
    bridge.request("thing_set", {
      workspace = ws,
      thing = thing,
      kind = kind,
      patch = { [item.key] = next_val },
    }, function(ok, err)
      set_toast(block, ok and (item.key .. " → " .. tostring(next_val)) or ("Update failed: " .. tostring(err)), not ok)
    end)
  elseif item.mode == "coding_tool" then
    local cur_state = data.content and data.content.state or {}
    local disabled_set = {}
    for _, t in ipairs(cur_state.disabled or {}) do disabled_set[t] = true end
    if item.enabled then
      disabled_set[item.key] = true
    else
      disabled_set[item.key] = nil
    end
    local next_disabled = rex.json.array()
    for _, t in ipairs(CODING_TOOLS) do
      if disabled_set[t] then next_disabled[#next_disabled + 1] = t end
    end
    bridge.request("thing_set", {
      workspace = ws,
      thing = thing,
      kind = kind,
      patch = { disabled = next_disabled },
    }, function(ok, err)
      set_toast(block, ok and (item.key .. (item.enabled and " disabled" or " enabled")) or ("Update failed: " .. tostring(err)), not ok)
    end)
  end
end

local function edit_text_thing(block, append_mode)
  local data = block.cache.data or {}
  local kind = data.kind or block.state.kind
  local ws = (data.row and data.row.from) or block.state.workspace or ""
  local thing = block.state.thing

  if kind == "pi.markdown-documents.document" then
    local cur = (data.content and data.content.markdown) or ""
    local text = block:input{
      title = append_mode and "Append line to Markdown document" or "Replace Markdown document text",
      value = append_mode and "" or cur,
    }
    if text == nil then return end
    local next_md = append_mode and (cur ~= "" and (cur .. "\n" .. text) or text) or text
    bridge.request("doc_write", { workspace = ws, thing = thing, markdown = next_md }, function(ok, err)
      set_toast(block, ok and "Saved document" or ("Save failed: " .. tostring(err)), not ok)
    end)
  elseif kind == "pi.prompt.instructions" then
    local cur = (data.content and data.content.state and data.content.state.text) or ""
    local text = block:input{
      title = append_mode and "Append to Instructions" or "Set Instructions",
      value = append_mode and "" or cur,
    }
    if text == nil then return end
    local next_txt = append_mode and (cur ~= "" and (cur .. "\n" .. text) or text) or text
    bridge.request("instructions_set", { workspace = ws, thing = thing, text = next_txt }, function(ok, err)
      set_toast(block, ok and "Saved instructions" or ("Save failed: " .. tostring(err)), not ok)
    end)
  end
end

local function answer_request(block, answer)
  local req_id = block.state.request
  if not req_id or req_id == "" then return end
  bridge.request("request_answer", { request = req_id, answer = answer }, function(ok, err)
    set_toast(block, ok and "Answered request" or ("Answer failed: " .. tostring(err)), not ok)
  end)
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.thing",
    title = "Pi Roam Thing",
    description = "Inspect and edit any Pi Roam Thing (Markdown docs, Instructions, switches, Inbox requests, and generic Things).",
    options = {
      type = "object",
      properties = {
        workspace = { type = "string", description = "Workspace ID where the Thing is viewed." },
        thing = { type = "string", description = "Thing ID." },
        kind = { type = "string", description = "Thing kind name." },
        request = { type = "string", description = "Optional Inbox Request ID (Request view mode)." },
        title = { type = "string", description = "Optional display title." },
      },
    },
    create = function(block)
      block.state.workspace = block.state.workspace or (block.options and block.options.workspace) or ""
      block.state.thing = block.state.thing or (block.options and block.options.thing) or ""
      block.state.kind = block.state.kind or (block.options and block.options.kind) or ""
      block.state.request = block.state.request or (block.options and block.options.request) or ""
      block.state.title = block.state.title or (block.options and block.options.title) or "Thing"

      block.cache.selected = 1
      block.cache.focused = true
      block.cache.switch_rows = {}
      block.cache.tv = rex.tui.text_view()
      block.cache.tv.wrap = true
      block.cache.tv.text = "Loading…"

      block:set_title("π " .. block.state.title)

      bridge.on_status("th:" .. block.id, function()
        block:redraw()
      end)
      subscribe_target(block)
    end,
    close = function(block)
      ui.stop_nvim_sync(block)
      bridge.unsubscribe("th:" .. block.id)
      bridge.unsubscribe("req:" .. block.id)
      bridge.off_status("th:" .. block.id)
    end,
    on = {
      focus = ui.handle_focus,
      mouse = function(block, ev)
        if not ev then return end
        local x, y = tonumber(ev.x) or 0, tonumber(ev.y) or 0

        if ui.is_right_click(ev) then
          local rel_x = x / math.max(1, block.cache.frame_w or 80)
          local rel_y = y / math.max(1, block.cache.frame_h or 30)
          local data = block.cache.data or {}
          local tkind = data.kind or block.state.kind or ""
          local ws = (data.row and data.row.from and data.row.from ~= "" and data.row.from) or block.state.workspace or ""
          local ttl = (data.row and data.row.name) or block.state.title or "Thing"
          local is_web = ui.is_web_thing_kind(tkind)
          local is_doc_or_instr = (tkind == "pi.markdown-documents.document" or tkind == "pi.prompt.instructions")
          local is_html_widget = (tkind == "pi.html-widgets.widget")
          local has_rex_widget = (tkind == "pi.markdown-documents.document" and type(data.content and data.content.rexWidget) == "table")
          local can_edit_nvim = is_doc_or_instr or is_html_widget

          hub.open_float(block.id, {
            kind = "context_menu",
            label = "⋯ " .. tostring(ttl),
            extra = {
              mode = "thing",
              block_id = block.id,
              workspace = ws,
              thing = block.state.thing,
              title = ttl,
              kind = tkind,
              has_rex_widget = has_rex_widget,
              is_web = is_web,
              can_edit_nvim = can_edit_nvim,
              source_block = block,
              actions = {
                open_rex_widget = function()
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
                end,
                open_browser = function()
                  ui.open_pi_url_in_browser(block.id, { workspace = ws, thing = block.state.thing }, {
                    block = block,
                    label = ttl,
                    on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
                  })
                end,
                open_external = function()
                  ui.open_pi_url_in_browser(block.id, { workspace = ws, thing = block.state.thing }, {
                    block = block,
                    external = true,
                    label = ttl,
                    on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
                  })
                end,
                edit_nvim = function()
                  local cur
                  if is_html_widget then
                    cur = (data.content and data.content.html) or ""
                  elseif tkind == "pi.markdown-documents.document" then
                    cur = (data.content and data.content.markdown) or ""
                  else
                    cur = (data.content and data.content.state and data.content.state.text) or ""
                  end
                  ui.open_nvim_editor(block, {
                    thing = block.state.thing,
                    kind = tkind,
                    workspace = ws,
                    content = cur,
                    title = ttl,
                    on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
                  })
                end,
                close = function() block:close() end,
              },
            },
          }, ui.context_menu_bounds("main", rel_y, 0.36, 0.40, rel_x))
          return
        end

        if not ui.is_left_click(ev) then return end
        for _, bh in ipairs(block.cache.banner_hits or {}) do
          if y == bh.y and x >= bh.x1 and x <= bh.x2 then
            local data = block.cache.data or {}
            local tkind = data.kind or block.state.kind or ""
            local ws = (data.row and data.row.from and data.row.from ~= "" and data.row.from) or block.state.workspace or ""
            local ttl = (data.row and data.row.name) or block.state.title or "Thing"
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
            return
          end
        end
        if block.cache.list then
          local ok, idx = pcall(function() return block.cache.list:at(x, y) end)
          if ok and type(idx) == "number" and idx >= 1 then
            block.cache.selected = idx
            toggle_selected_switch(block)
          end
        end
      end,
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

      if block.state.request and block.state.request ~= "" then
        if k == "a" then
          answer_request(block, true)
        elseif k == "x" then
          answer_request(block, false)
        elseif k == "r" then
          local txt = block:input{ title = "Reply to request" }
          if txt ~= nil then answer_request(block, txt) end
        elseif k == "q" then
          block:close()
        else
          block.cache.tv:key(ev)
          block:redraw()
        end
        return
      end

      local kind = (block.cache.data and block.cache.data.kind) or block.state.kind or ""
      if is_switch_kind(kind) or is_defaults_kind(kind) then
        local rows = block.cache.switch_rows or {}
        if ch == "j" or k == "down" then
          block.cache.selected = math.min(#rows, (block.cache.selected or 1) + 1)
          block:redraw()
          return
        elseif ch == "k" or k == "up" then
          block.cache.selected = math.max(1, (block.cache.selected or 1) - 1)
          block:redraw()
          return
        elseif k == "space" or ch == " " or k == "enter" then
          toggle_selected_switch(block)
          return
        end
      end

      if ui.is_web_thing_kind(kind) then
        local data = block.cache.data or {}
        local ws = (data.row and data.row.from and data.row.from ~= "" and data.row.from) or block.state.workspace or ""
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

      if kind == "pi.markdown-documents.document" or kind == "pi.prompt.instructions" then
        if kind == "pi.markdown-documents.document" and ch == "W" then
          local data = block.cache.data or {}
          local rw = data.content and data.content.rexWidget
          if type(rw) == "table" then
            local ws = (data.row and data.row.from and data.row.from ~= "" and data.row.from) or block.state.workspace or ""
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
        if ch == "a" then
          edit_text_thing(block, true)
          return
        elseif ch == "e" then
          edit_text_thing(block, false)
          return
        elseif ch == "E" then
          local data = block.cache.data or {}
          local ws = (data.row and data.row.from) or block.state.workspace or ""
          local cur = (kind == "pi.markdown-documents.document")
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
      end

      if ch == "y" then
        block:copy(block.cache.tv.text or block.state.thing or "")
        set_toast(block, "Copied to clipboard")
      elseif ch == "H" and block.state.thing ~= "" then
        local row = block.cache.data and block.cache.data.row
        local next_hidden = not (row and row.hidden == true)
        bridge.request("hide_thing", {
          workspace = block.state.workspace or "",
          thing = block.state.thing,
          hidden = next_hidden,
        }, function(ok, err)
          set_toast(block, ok and (next_hidden and "Disabled here" or "Enabled here") or ("Failed: " .. tostring(err)), not ok)
        end)
      elseif ch == "q" or ui.is_esc(ev) then
        block:close()
      else
        block.cache.tv:key(ev)
        block:redraw()
      end
    end,
    draw = function(block, frame)
      block.cache.frame_w = frame.width
      block.cache.frame_h = frame.height
      local st = ui.styles
      local is_focused = (block.cache.focused ~= false)

      if block.state.request and block.state.request ~= "" then
        local title = (block.cache.request_data and type(block.cache.request_data.title) == "string" and block.cache.request_data.title) or "Inbox Request"
        local body = ui.header(frame, st.warn_bold("▲ " .. title), st.dim("request"))
        local mid, hints_area = body:cut_bottom(1)
        local toast_area
        if block.cache.toast then mid, toast_area = mid:cut_bottom(1) end
        mid:text_view(block.cache.tv)
        if toast_area then toast_area:print(1, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
        hints_area:hints{
          { key = "a", label = "approve" },
          { key = "x", label = "decline" },
          { key = "r", label = "reply" },
          { key = "j/k", label = "scroll" },
          { key = "q", label = "close" },
        }
        return
      end

      local data = block.cache.data or {}
      local row = data.row or {}
      local kind = data.kind or block.state.kind or ""
      local title = row.name or block.state.title or "Thing"
      local badge = ui.kind_badge(kind)

      local top, body = frame:cut_top(2)
      ui.print_spans(top:row(1), 2, 1, {
        { text = "π ", style = st.pi_brand },
        { text = title, style = st.title },
      })
      top:row(1):print_right(1, ui.kind_style(kind)(badge .. " · " .. ui.short_kind(kind) .. " "))
      ui.hline(top:row(2), 1, is_focused and st.border_focus or st.divider)

      local mid, hints_area = body:cut_bottom(1)
      local toast_area
      if block.cache.toast then
        mid, toast_area = mid:cut_bottom(1)
      end

      block.cache.banner_hits = {}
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
        if lx + bw <= brow.width then
          brow:print(lx, 1, st.accent(btn_txt))
          block.cache.banner_hits[#block.cache.banner_hits + 1] = {
            id = "open_rex_widget",
            y = 3,
            x1 = lx,
            x2 = lx + bw - 1,
          }
        end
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
            block.cache.banner_hits[#block.cache.banner_hits + 1] = {
              id = b.id,
              y = 3,
              x1 = lx,
              x2 = lx + bw - 1,
            }
            lx = lx + bw + 2
          end
        end
        ui.hline(banner:row(2), 1, st.divider)
      end

      block.cache.list = nil
      if (is_switch_kind(kind) or is_defaults_kind(kind)) and #(block.cache.switch_rows or {}) > 0 then
        local rows = block.cache.switch_rows
        local items = {}
        for _, r in ipairs(rows) do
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
          items[#items + 1] = { check, st.bold(r.label), (r.mode == "defaults_model" and st.model_name or r.mode == "defaults_location" and st.location or st.dim)(r.desc) }
        end
        local list_opts = {
          items = items,
          columns = {
            { title = "State", width = 6 },
            { title = "Setting", width = 18 },
            { title = "Value", width = "auto" },
          },
          selected = block.cache.selected or 1,
        }
        if not is_focused then
          list_opts.selected_style = st.plain
        end
        block.cache.list = mid:list(list_opts)
      else
        mid:text_view(block.cache.tv)
      end

      if toast_area then
        toast_area:print(1, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast))
      end

      if is_switch_kind(kind) or is_defaults_kind(kind) then
        hints_area:hints{
          { key = "Space/↵", label = is_defaults_kind(kind) and "edit/toggle" or "toggle" },
          { key = "j/k", label = "move" },
          { key = "H", label = "hide here" },
          { key = "y", label = "copy" },
          { key = "q", label = "close" },
        }
      elseif kind == "pi.html-widgets.widget" then
        hints_area:hints{
          { key = "B", label = ui.browser_label() },
          { key = "O", label = "external" },
          { key = "S", label = "sign in" },
          { key = "E", label = "nvim HTML" },
          { key = "j/k", label = "scroll" },
          { key = "q", label = "close" },
        }
      elseif kind == "pi.canvas.board" then
        hints_area:hints{
          { key = "B", label = ui.browser_label() },
          { key = "O", label = "external" },
          { key = "S", label = "sign in" },
          { key = "j/k", label = "scroll" },
          { key = "q", label = "close" },
        }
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
        h[#h + 1] = { key = "q", label = "close" }
        hints_area:hints(h)
      else
        hints_area:hints{
          { key = "j/k", label = "scroll" },
          { key = "H", label = "hide here" },
          { key = "y", label = "copy" },
          { key = "q", label = "close" },
        }
      end
    end,
  }
end

return M
