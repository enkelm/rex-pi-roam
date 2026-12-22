-- Shared in-VM workspace coordinator linking Pi Roam Rail blocks to Main Workspace blocks.
-- Because all Lua blocks in this plugin run in one Lua VM, navigating in the Rail updates
-- the Main pane instantaneously without spawning duplicate splits (just like Pi Roam's shell).

local ui = require("rex-pi-roam.lib.ui")

local M = {}

local main_blocks = {}  -- block_id -> { block, navigate_fn }
local rail_blocks = {}  -- block_id -> block
local active_main_id = nil

-- Cached global rail data (shared with Start / Home / Settings / Search faces!)
M.rail_data = nil
M.active_target = { mode = "start" }

function M.register_rail(block)
  rail_blocks[block.id] = block
end

function M.unregister_rail(block_id)
  rail_blocks[block_id] = nil
end

function M.register_main(block, navigate_fn)
  main_blocks[block.id] = { block = block, navigate = navigate_fn }
  active_main_id = block.id
end

function M.unregister_main(block_id)
  main_blocks[block_id] = nil
  if active_main_id == block_id then
    active_main_id = next(main_blocks)
  end
end

function M.set_rail_data(data)
  M.rail_data = data
  for _, entry in pairs(main_blocks) do
    if entry.block then
      pcall(function() entry.block:redraw() end)
    end
  end
end

function M.redraw_rails()
  for _, b in pairs(rail_blocks) do
    pcall(function() b:redraw() end)
  end
end

-- Navigate the linked Main pane to `target` (e.g. { mode = "chat", session = ..., title = ... }),
-- or spawn a new Main pane beside `anchor_block_id` if none exists (or if `new_split = true`).
function M.navigate(anchor_block_id, target, opts)
  opts = opts or {}
  M.active_target = target
  M.redraw_rails()

  if not opts.new_split and active_main_id and main_blocks[active_main_id] then
    local entry = main_blocks[active_main_id]
    entry.navigate(target)
    if opts.focus ~= false then
      pcall(function()
        local sess = ui.resolve_session(active_main_id)
        if sess then
          rex.session.focus_block{ session_id = sess, block_id = active_main_id }
        end
      end)
    end
    return true
  end

  -- No active Main pane (or user asked for an extra split): open one beside the anchor!
  local label = target.title or (target.mode == "chat" and "Chat") or "Pi Roam"
  local res, err = ui.open_split(anchor_block_id, "com.enkelm.piroam.main", label, target, {
    direction = "horizontal",
    side = "after",
    ratio = opts.ratio or 0.24,
    focus = opts.focus ~= false,
  })
  return res ~= nil, err
end

return M
