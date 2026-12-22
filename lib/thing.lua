-- Pi Roam Thing Inspector & Editor custom Lua block (com.enkelm.piroam.thing)
-- Renders & edits Markdown documents, Instructions, Boolean/Tool config switches,
-- Inbox approval requests, and generic metadata/state for any Thing kind.

local bridge = require("rex-pi-roam.lib.bridge")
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
    block.cache.switch_rows = build_switch_rows(block)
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
      bridge.unsubscribe("th:" .. block.id)
      bridge.unsubscribe("req:" .. block.id)
      bridge.off_status("th:" .. block.id)
    end,
    key = function(block, ev)
      local k = ev and ev.key or ""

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
      if is_switch_kind(kind) then
        local rows = block.cache.switch_rows or {}
        if k == "j" or k == "down" then
          block.cache.selected = math.min(#rows, (block.cache.selected or 1) + 1)
          block:redraw()
          return
        elseif k == "k" or k == "up" then
          block.cache.selected = math.max(1, (block.cache.selected or 1) - 1)
          block:redraw()
          return
        elseif k == "space" or k == " " or k == "enter" then
          toggle_selected_switch(block)
          return
        end
      end

      if kind == "pi.markdown-documents.document" or kind == "pi.prompt.instructions" then
        if k == "a" then
          edit_text_thing(block, true)
          return
        elseif k == "e" then
          edit_text_thing(block, false)
          return
        end
      end

      if k == "y" then
        block:copy(block.cache.tv.text or block.state.thing or "")
        set_toast(block, "Copied to clipboard")
      elseif k == "H" and block.state.thing ~= "" then
        local row = block.cache.data and block.cache.data.row
        local next_hidden = not (row and row.hidden == true)
        bridge.request("hide_thing", {
          workspace = block.state.workspace or "",
          thing = block.state.thing,
          hidden = next_hidden,
        }, function(ok, err)
          set_toast(block, ok and (next_hidden and "Disabled here" or "Enabled here") or ("Failed: " .. tostring(err)), not ok)
        end)
      elseif k == "q" then
        block:close()
      else
        block.cache.tv:key(ev)
        block:redraw()
      end
    end,
    draw = function(block, frame)
      local st = ui.styles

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
      ui.hline(top:row(2), 1, st.divider)

      local mid, hints_area = body:cut_bottom(1)
      local toast_area
      if block.cache.toast then
        mid, toast_area = mid:cut_bottom(1)
      end

      if is_switch_kind(kind) and #(block.cache.switch_rows or {}) > 0 then
        local rows = block.cache.switch_rows
        local items = {}
        for _, r in ipairs(rows) do
          local check
          if r.mode == "readonly" then
            check = st.dim("  ·  ")
          elseif r.enabled then
            check = st.ok_bold("[ ✓ ]")
          else
            check = st.err("[   ]")
          end
          items[#items + 1] = { check, r.label, st.dim(r.desc) }
        end
        mid:list{
          items = items,
          columns = {
            { title = "State", width = 6 },
            { title = "Setting", width = "auto" },
            { title = "Value", width = 14 },
          },
          selected = block.cache.selected or 1,
        }
      else
        mid:text_view(block.cache.tv)
      end

      if toast_area then
        toast_area:print(1, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast))
      end

      if is_switch_kind(kind) then
        hints_area:hints{
          { key = "Space/↵", label = "toggle" },
          { key = "j/k", label = "move" },
          { key = "H", label = "hide here" },
          { key = "y", label = "copy" },
          { key = "q", label = "close" },
        }
      elseif kind == "pi.markdown-documents.document" or kind == "pi.prompt.instructions" then
        hints_area:hints{
          { key = "a", label = "append" },
          { key = "e", label = "edit" },
          { key = "j/k", label = "scroll" },
          { key = "y", label = "copy" },
          { key = "q", label = "close" },
        }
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
