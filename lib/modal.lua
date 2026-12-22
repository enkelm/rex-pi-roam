-- Native Rex floating window block (`com.enkelm.piroam.modal`).
-- Renders Pi Roam pickers & popups cleanly in native Rex floating layers (`rex.session.new_layer`)
-- over Chat & Rail instead of overtaking the entire pane:
--   Pickers (lib/modals/pickers.lua): model | location | project | add_pane | rail_menu | context_menu
--   Panels  (lib/modals/panels.lua):  search | steps | figures | subagents | inbox | plugins | share | text_popup

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local pickers = require("rex-pi-roam.lib.modals.pickers")
local panels = require("rex-pi-roam.lib.modals.panels")
local transcript = require("rex-pi-roam.lib.transcript")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

M.BOUNDS = {
  model      = { 0.20, 0.14, 0.60, 0.68 },
  add_pane   = { 0.20, 0.16, 0.60, 0.62 },
  search     = { 0.17, 0.12, 0.66, 0.70 },
  figures    = { 0.26, 0.22, 0.48, 0.50 },
  subagents  = { 0.24, 0.22, 0.52, 0.50 },
  inbox      = { 0.19, 0.14, 0.62, 0.66 },
  steps      = { 0.14, 0.10, 0.72, 0.78 },
  location   = { 0.22, 0.18, 0.56, 0.58 },
  project    = { 0.24, 0.18, 0.52, 0.56 },
  rail_menu    = { 0.25, 0.20, 0.22, 0.30 },
  context_menu = { 0.32, 0.22, 0.22, 0.30 },
  plugins      = { 0.16, 0.12, 0.68, 0.72 },
  text_popup   = { 0.18, 0.14, 0.64, 0.70 },
  share        = { 0.22, 0.16, 0.56, 0.60 },
}

M.LABELS = {
  model        = "Choose Model",
  add_pane     = "+ Add Pane",
  search       = "Search Pi Roam",
  figures      = "Context & Cost",
  subagents    = "Subagents",
  inbox        = "Inbox",
  steps        = "Steps Inspector",
  location     = "Working Folder & Machine",
  project      = "Choose Project",
  rail_menu    = "Actions",
  context_menu = "Menu",
  plugins      = "Plugins",
  text_popup   = "Summary",
  share        = "Share & Presence",
}

M.menu_size = pickers.menu_size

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

local function close_and_restore(block)
  local src = block.cache.source_block_id
  hub.close_float(block.id)
  if src and src ~= "" then
    hub.defer_on_workspace(function()
      hub.focus_block(src)
    end)
  end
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

local function open_modal(anchor_block_id, kind, extra, custom_label, fallback_target)
  local ok = hub.open_float(anchor_block_id, {
    kind = kind,
    label = custom_label or M.LABELS[kind] or "Pi Roam",
    extra = extra,
  }, M.BOUNDS[kind])
  if not ok and fallback_target then
    hub.navigate(anchor_block_id, fallback_target)
  end
end

local ctx = {
  set_toast = set_toast,
  close_self = close_self,
  close_and_restore = close_and_restore,
  source_main = source_main,
  source_session_data = source_session_data,
  source_state = source_state,
  source_entries = source_entries,
  toast_workspace = toast_workspace,
  skip_headers = skip_headers,
  open_modal = open_modal,
}

local handlers = {}
for k, v in pairs(pickers.new(ctx)) do handlers[k] = v end
for k, v in pairs(panels.new(ctx)) do handlers[k] = v end

local function get_handler(block)
  return handlers[block.cache.kind] or handlers.search
end

local function move_sel(block, delta)
  local h = get_handler(block)
  if h and h.move then
    h.move(block, delta)
  end
end

-- Modals with always-active text input (q types into field instead of closing).
local TEXT_INPUT_MODALS = {
  model = true,
  add_pane = true,
  project = true,
  search = true,
  plugins = true, -- plugins handles q itself when not filtering
}

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.modal",
    title = "Pi Roam Floating Modal",
    description = "Native Rex floating window for Pi Roam Model Picker, + Add Pane, Global Search, Context/Cost Figures, Subagents, Inbox, Steps Inspector, Location Picker, Rail Actions, Plugins Manager, Share, and Summaries.",
    options = {
      type = "object",
      properties = {
        kind = { type = "string", description = "model, add_pane, project, search, figures, subagents, inbox, steps, location, rail_menu, context_menu, plugins, share, or text_popup." },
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

      local h = get_handler(block)
      if h and h.init then h.init(block) end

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
        local h = get_handler(block)
        if h and h.paste then h.paste(block, clean) end
      end,
      mouse = function(block, ev)
        if not ev then return end
        local kind = ev.kind or ev.action or ev.type or ""
        local btn = ev.button
        local h = get_handler(block)

        if h and h.scroll and (kind == "scroll" or btn == "wheel_up" or btn == "wheel_down") then
          local delta = tonumber(ev.delta) or (btn == "wheel_up" and -3 or (btn == "wheel_down" and 3 or 0))
          if delta ~= 0 then h.scroll(block, delta) end
          return
        end

        if not ui.is_left_click(ev) then return end
        local x, y = tonumber(ev.x) or 0, tonumber(ev.y) or 0

        if h and h.mouse and h.mouse(block, x, y) then
          return
        end

        if block.cache.list then
          local ok, idx = pcall(function() return block.cache.list:at(x, y) end)
          if ok and type(idx) == "number" and idx >= 1 then
            local it = (block.cache.items or {})[idx]
            if it and it.header then return end
            block.cache.sel = idx
            if h and h.activate_row then
              h.activate_row(block, idx, it)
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
      local h = get_handler(block)

      if ui.is_esc(ev) then
        if h and h.esc and h.esc(block) then return end
        close_and_restore(block)
        return
      end

      if not TEXT_INPUT_MODALS[mkind] and ch == "q" then
        close_and_restore(block)
        return
      end

      if h and h.key then
        h.key(block, ev, k, ch)
      end
    end,
    draw = function(block, frame)
      local h = get_handler(block)
      if h and h.draw then h.draw(block, frame) end
    end,
  }
end

return M
