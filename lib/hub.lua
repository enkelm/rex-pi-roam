-- Shared in-VM workspace coordinator linking Pi Roam Rail blocks, Main Workspace blocks,
-- and native Rex floating modal layers (`com.enkelm.piroam.modal`).
-- Because all Lua blocks in this plugin share one Lua VM, navigating in the Rail or acting
-- inside a native floating modal updates the Main pane instantaneously with zero extra RPC hops.

local ui = require("rex-pi-roam.lib.ui")

local M = {}

local main_blocks = {}  -- block_id -> { block, navigate, actions }
local rail_blocks = {}  -- block_id -> { block, actions }
local active_main_id = nil

-- Active native floating modal state
local active_float = nil   -- { session_id, window_id, layer_id, block_id, source_block_id, kind }
local modal_blocks = {}    -- block_id -> block
local pending_spec = nil   -- transient spec passed synchronously to modal create()

-- Per-session composer drafts: key (session_id or "__start__") -> { text = "...", pending_mentions = { ... } }
M.drafts = {}

-- Per-session sent prompt history: key (session_id or "__start__") -> { prompt1, prompt2, ... } (capped at 50)
M.history = {}

function M.push_history(key, text)
  if not key or key == "" then key = "__start__" end
  local t = tostring(text or "")
  if t == "" or t:match("^%s*$") then return end
  local list = M.history[key]
  if not list then
    list = {}
    M.history[key] = list
  end
  if list[#list] ~= t then
    list[#list + 1] = t
    while #list > 50 do
      table.remove(list, 1)
    end
  end
end

-- Cached global rail data (shared with Start / Home / Settings / Search / Modals)
M.rail_data = nil
M.active_target = { mode = "start" }

function M.save_draft(key, text, pending_mentions)
  if not key or key == "" then return end
  local t = tostring(text or "")
  local pm = {}
  if type(pending_mentions) == "table" then
    for i, m in ipairs(pending_mentions) do pm[i] = m end
  end
  if t == "" and #pm == 0 then
    M.drafts[key] = nil
  else
    M.drafts[key] = { text = t, pending_mentions = pm }
  end
end

function M.load_draft(key)
  if not key or key == "" then return "", {} end
  local d = M.drafts[key]
  if not d then return "", {} end
  local pm = {}
  for i, m in ipairs(d.pending_mentions or {}) do pm[i] = m end
  return tostring(d.text or ""), pm
end

function M.clear_draft(key)
  if key and key ~= "" then
    M.drafts[key] = nil
  end
end

function M.register_rail(block, actions)
  rail_blocks[block.id] = { block = block, actions = actions or {} }
end

function M.unregister_rail(block_id)
  rail_blocks[block_id] = nil
end

function M.get_rail(block_id)
  if block_id and rail_blocks[block_id] then
    return rail_blocks[block_id]
  end
  local _, entry = next(rail_blocks)
  return entry
end

function M.register_main(block, navigate_fn, actions)
  main_blocks[block.id] = {
    block = block,
    navigate = navigate_fn,
    actions = actions or {},
  }
  active_main_id = block.id
end

function M.set_active_main(block_id)
  if block_id and main_blocks[block_id] then
    active_main_id = block_id
  end
end

function M.unregister_main(block_id)
  main_blocks[block_id] = nil
  if active_main_id == block_id then
    active_main_id = next(main_blocks)
  end
end

function M.get_main(block_id)
  if block_id and main_blocks[block_id] then
    return main_blocks[block_id]
  end
  if active_main_id and main_blocks[active_main_id] then
    return main_blocks[active_main_id]
  end
  return nil
end

function M.register_modal(block)
  modal_blocks[block.id] = block
end

function M.unregister_modal(block_id)
  modal_blocks[block_id] = nil
  if active_float and active_float.block_id == block_id then
    active_float = nil
  end
end

function M.take_pending_spec()
  local s = pending_spec
  pending_spec = nil
  return s
end

function M.redraw_float()
  for _, mb in pairs(modal_blocks) do
    pcall(function() mb:redraw() end)
  end
end

function M.notify_session_update()
  M.redraw_float()
end

function M.set_rail_data(data)
  M.rail_data = data
  for _, entry in pairs(main_blocks) do
    if entry.block then
      pcall(function() entry.block:redraw() end)
    end
  end
  M.redraw_float()
end

function M.redraw_rails()
  for _, entry in pairs(rail_blocks) do
    if entry and entry.block then
      pcall(function() entry.block:redraw() end)
    end
  end
end

function M.expand_project_in_rails(ws_id)
  if not ws_id or ws_id == "" then return end
  for _, entry in pairs(rail_blocks) do
    if entry and entry.actions and entry.actions.expand_project then
      entry.actions.expand_project(ws_id)
    end
  end
end

local MAIN_OPTION_KEYS = {
  "mode",
  "session",
  "conversation",
  "workspace",
  "thing",
  "kind",
  "title",
  "project_workspace",
  "project_name",
}

local function sanitize_main_options(target)
  local opts = {}
  if type(target) ~= "table" then return opts end
  for _, k in ipairs(MAIN_OPTION_KEYS) do
    local v = target[k]
    if v ~= nil and v ~= "" then
      opts[k] = tostring(v)
    end
  end
  if not opts.project_workspace and type(target.project) == "table"
    and target.project.workspace and target.project.workspace ~= ""
  then
    opts.project_workspace = tostring(target.project.workspace)
    if not opts.project_name and target.project.name and target.project.name ~= "" then
      opts.project_name = tostring(target.project.name)
    end
  end
  return opts
end

-- Find a live `com.enkelm.piroam.main` block in `anchor_block_id`'s window,
-- pruning any closed/dead entries from `main_blocks` along the way.
local function find_live_main_in_window(anchor_block_id)
  local anchor = (anchor_block_id and anchor_block_id ~= "")
    and ui.resolve_block(anchor_block_id)
    or nil

  local candidates = {}
  if active_main_id and main_blocks[active_main_id] then
    candidates[#candidates + 1] = active_main_id
  end
  for mid in pairs(main_blocks) do
    if mid ~= active_main_id then
      candidates[#candidates + 1] = mid
    end
  end

  for _, mid in ipairs(candidates) do
    local entry = main_blocks[mid]
    if entry then
      local mt = ui.resolve_block(mid)
      if not mt then
        M.unregister_main(mid)
      elseif not anchor or not anchor.window_id
        or (mt.session_id == anchor.session_id and mt.window_id == anchor.window_id)
      then
        return mid, entry, mt
      end
    end
  end
  return nil
end

-- Focus a Rex block directly (never wrap yielding rex.call / rex.session.* in pcall).
function M.focus_block(block_id)
  if not block_id or block_id == "" then return false end
  local sess, err = ui.resolve_session(block_id)
  if not sess then return false, err end
  local res, ferr = rex.session.focus_block{
    session_id = sess,
    block_id = block_id,
  }
  return res ~= nil, ferr
end

function M.focus_main(anchor_or_block_id)
  if anchor_or_block_id and main_blocks[anchor_or_block_id] then
    local mt = ui.resolve_block(anchor_or_block_id)
    if mt then
      active_main_id = anchor_or_block_id
      return M.focus_block(anchor_or_block_id)
    end
    M.unregister_main(anchor_or_block_id)
  end

  local mid = find_live_main_in_window(anchor_or_block_id)
  if mid then
    active_main_id = mid
    return M.focus_block(mid)
  end

  -- If triggered from a live Rail block and its Main pane was closed, spawn a Start pane beside it.
  if anchor_or_block_id and rail_blocks[anchor_or_block_id] then
    return M.navigate(anchor_or_block_id, { mode = "start", title = "New Session" })
  end
  return false
end

function M.focus_rail(anchor_or_block_id)
  if anchor_or_block_id and rail_blocks[anchor_or_block_id] then
    local rt = ui.resolve_block(anchor_or_block_id)
    if rt then
      return M.focus_block(anchor_or_block_id)
    end
    M.unregister_rail(anchor_or_block_id)
  end

  local anchor = (anchor_or_block_id and anchor_or_block_id ~= "")
    and ui.resolve_block(anchor_or_block_id)
    or nil

  local candidates = {}
  for rid in pairs(rail_blocks) do
    candidates[#candidates + 1] = rid
  end

  local fallback_id = nil
  for _, rid in ipairs(candidates) do
    local rt = ui.resolve_block(rid)
    if not rt then
      M.unregister_rail(rid)
    else
      if not anchor or not anchor.window_id
        or (rt.session_id == anchor.session_id and rt.window_id == anchor.window_id)
      then
        return M.focus_block(rid)
      end
      if not fallback_id then fallback_id = rid end
    end
  end

  if fallback_id then
    return M.focus_block(fallback_id)
  end
  return false
end

-- Schedule a callback on a live non-modal block's event loop (or invoke immediately if none).
-- A short default delay lets a closing floating layer finish restoring prior focus first
-- so subsequent `hub.navigate` / `hub.focus_block` deterministically wins.
function M.defer_on_workspace(fn, delay, preferred_block_id)
  local wait_s = delay
  if wait_s == nil then wait_s = 0.04 end
  if preferred_block_id then
    local me = main_blocks[preferred_block_id]
    if me and me.block then
      me.block:after(wait_s, fn)
      return
    end
    local re = rail_blocks[preferred_block_id]
    if re and re.block then
      re.block:after(wait_s, fn)
      return
    end
  end
  local _, rentry = next(rail_blocks)
  if rentry and rentry.block then
    rentry.block:after(wait_s, fn)
    return
  end
  local entry = M.get_main()
  if entry and entry.block then
    entry.block:after(wait_s, fn)
    return
  end
  fn()
end

-- Close any currently open Pi Roam native floating modal layer.
-- Calling `block:close()` on the floating layer's sole block immediately closes the layer
-- and restores focus to the block that had focus before.
function M.close_float(modal_block_id)
  local fl = active_float
  local mb = (modal_block_id and modal_blocks[modal_block_id])
    or (fl and fl.block_id and modal_blocks[fl.block_id])
    or nil

  if fl and (not modal_block_id or fl.block_id == modal_block_id) then
    active_float = nil
  end

  if mb then
    mb:close()
    return
  end

  if fl and fl.session_id and fl.layer_id then
    rex.call("session.close_layer", {
      session_id = fl.session_id,
      layer_id = fl.layer_id,
    })
  end
end

-- Open a native Rex floating modal layer (`com.enkelm.piroam.modal`) over the anchor block's window.
-- Closes any previously open Pi Roam floating layer first.
function M.open_float(anchor_block_id, modal_spec, bounds)
  modal_spec = modal_spec or {}
  bounds = bounds or { 0.20, 0.14, 0.60, 0.68 }

  -- Close any existing Pi Roam floating layer before creating the new one
  if active_float then
    M.close_float()
  end

  local target, rerr = ui.resolve_block(anchor_block_id)
  if not target or not target.session_id then
    return false, rerr or "Could not resolve session for floating window"
  end

  local bounds_obj
  if bounds.x ~= nil then
    bounds_obj = { x = bounds.x, y = bounds.y, w = bounds.w, h = bounds.h }
  else
    bounds_obj = { x = bounds[1], y = bounds[2], w = bounds[3], h = bounds[4] }
  end

  pending_spec = {
    kind = modal_spec.kind,
    label = modal_spec.label,
    source_block_id = anchor_block_id,
    extra = modal_spec.extra,
  }

  local params = {
    session_id = target.session_id,
    bounds = bounds_obj,
    focus = true,
    layout = rex.layout.block{
      flavor = "com.enkelm.piroam.modal",
      label = modal_spec.label or "Pi Roam",
      options = {
        kind = modal_spec.kind or "search",
        source_block_id = anchor_block_id,
      },
    },
  }
  if target.window_id and target.window_id ~= "" then
    params.window_id = target.window_id
  end

  local res, err = rex.session.new_layer(params)
  if not res or not res.layer_id then
    pending_spec = nil
    return false, err or "Failed to create floating layer"
  end

  active_float = {
    session_id = target.session_id,
    window_id = target.window_id,
    layer_id = res.layer_id,
    block_id = res.block_ids and res.block_ids[1] or nil,
    source_block_id = anchor_block_id,
    kind = modal_spec.kind,
  }
  return true, res
end

-- Navigate the linked Main pane to `target` (e.g. { mode = "chat", session = ..., title = ... }),
-- or spawn a new Main pane beside `anchor_block_id` if none exists in the same window (or if `new_split = true`).
function M.navigate(anchor_block_id, target, opts)
  opts = opts or {}
  target = target or { mode = "start" }
  M.active_target = target
  M.redraw_rails()

  if not opts.new_split then
    local mid, entry = find_live_main_in_window(anchor_block_id)
    if mid and entry then
      active_main_id = mid
      entry.navigate(target)
      if opts.focus ~= false then
        M.focus_block(mid)
      end
      return true
    end
  end

  -- No live Main pane in this window (or user asked for an extra split): open one beside the anchor!
  local label = target.title or (target.mode == "chat" and "Chat") or "Pi Roam"
  local main_opts = sanitize_main_options(target)
  local res, err = ui.open_split(anchor_block_id, "com.enkelm.piroam.main", label, main_opts, {
    direction = "horizontal",
    side = "after",
    ratio = opts.ratio or 0.24,
    focus = opts.focus ~= false,
  })
  if not res then
    rex.log("warn", "pi-roam hub.navigate open_split failed: " .. tostring(err))
    return false, err
  end
  return true, res
end

return M
