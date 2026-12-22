-- Rex configuration module for the 1:1 Pi Roam interface inside Rex.
-- Usage in ~/.config/rex/init.lua:
--   require("rex-pi-roam").setup()

local M = {}

function M.setup(opts)
  opts = opts or {}

  rex.plugin{
    name = opts.plugin_name or "pi-roam",
    module = opts.module or "rex-pi-roam.plugin",
  }

  -- Open a complete 1:1 Pi Roam workspace tab: Left Rail (24%) + Main Workspace (76%)
  rex.action{
    name = "pi_roam_open",
    title = "Pi Roam: Open Workspace Tab",
    category = "Pi Roam",
    keywords = "pi roam chat things workspaces sessions app",
    description = "Open the full 1:1 Pi Roam workspace (Left Rail + Main Chat/Start pane) in a new Rex tab.",
    args = {
      mode = "string?",
      things_mode = "string?",
      ratio = "number?",
    },
    run = function(ctx, args)
      if not ctx.session_id then
        error("Focus a session before opening Pi Roam.", 0)
      end
      local rail_opts = {}
      if args and args.things_mode then rail_opts.things_mode = args.things_mode end
      local main_opts = { mode = (args and args.mode) or "start" }
      local res, err = rex.session.new_window{
        session_id = ctx.session_id,
        label = "Pi Roam",
        focus = true,
        layout = rex.layout.horizontal(
          (args and args.ratio) or 0.24,
          rex.layout.block{
            flavor = "com.enkelm.piroam.rail",
            label = "Pi Roam",
            options = rail_opts,
          },
          rex.layout.block{
            flavor = "com.enkelm.piroam.main",
            label = "Chat",
            options = main_opts,
          }
        ),
      }
      if not res then error(err or "Could not open Pi Roam workspace.", 0) end
      if res.block_ids and res.block_ids[2] then
        rex.session.focus_block{
          session_id = ctx.session_id,
          block_id = res.block_ids[2],
        }
      end
      return res
    end,
  }

  -- Open just the Left Rail beside your current pane
  rex.action{
    name = "pi_roam_rail_split",
    title = "Pi Roam: Open Rail Split",
    category = "Pi Roam",
    keywords = "pi roam rail sidebar split things",
    description = "Open the Pi Roam Left Rail in a split beside the focused pane.",
    args = {
      things_mode = "string?",
      ratio = "number?",
    },
    run = function(ctx, args)
      if not ctx.session_id or not ctx.block_id then
        error("Focus a pane before opening Pi Roam Rail.", 0)
      end
      local rail_opts = {}
      if args and args.things_mode then rail_opts.things_mode = args.things_mode end
      local res, err = rex.session.new_split{
        session_id = ctx.session_id,
        anchor_id = ctx.block_id,
        direction = "horizontal",
        side = "before",
        ratio = (args and args.ratio) or 0.24,
        focus = true,
        layout = rex.layout.block{
          flavor = "com.enkelm.piroam.rail",
          label = "Pi Roam",
          options = rail_opts,
        },
      }
      if not res then error(err or "Could not open Pi Roam Rail.", 0) end
      return res
    end,
  }

  rex.action{
    name = "pi_roam_things",
    title = "Pi Roam: Open with Things Expanded",
    category = "Pi Roam",
    keywords = "pi roam things browse settings",
    description = "Open Pi Roam with the Things layer enabled and Global Settings visible.",
    run = function()
      return rex.invoke("pi_roam_open", { mode = "settings", things_mode = "all" })
    end,
  }

  local keys = opts.keys
  if keys ~= false then
    local open_key = (type(keys) == "table" and keys.open ~= nil) and keys.open or "ctrl+cmd+r"
    local split_key = (type(keys) == "table" and keys.split ~= nil) and keys.split or "ctrl+shift+cmd+r"
    if open_key then rex.bind(open_key, "pi_roam_open") end
    if split_key then rex.bind(split_key, "pi_roam_rail_split") end
  end
end

return M
