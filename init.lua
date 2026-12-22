-- Rex configuration module for Pi Roam custom Lua blocks.
-- Usage in ~/.config/rex/init.lua:
--   require("rex-pi-roam").setup()

local M = {}

function M.setup(opts)
  opts = opts or {}

  rex.plugin{
    name = opts.plugin_name or "pi-roam",
    module = opts.module or "rex-pi-roam.plugin",
  }

  rex.action{
    name = "pi_roam_open",
    title = "Pi Roam: Open Explorer Split",
    category = "Pi Roam",
    keywords = "pi roam things workspaces sessions explorer",
    description = "Open the Pi Roam Explorer & Things navigator in a split beside the focused pane.",
    args = {
      workspace = "string?",
      tab = "string?",
      side = "string?",
      ratio = "number?",
    },
    run = function(ctx, args)
      if not ctx.session_id or not ctx.block_id then
        error("Focus a pane before opening Pi Roam.", 0)
      end
      local options = {}
      if args and args.workspace and args.workspace ~= "" then options.workspace = args.workspace end
      if args and args.tab and args.tab ~= "" then options.tab = args.tab end
      local res, err = rex.session.new_split{
        session_id = ctx.session_id,
        anchor_id = ctx.block_id,
        direction = "horizontal",
        side = (args and args.side) or "before",
        ratio = (args and args.ratio) or 0.34,
        focus = true,
        layout = rex.layout.block{
          flavor = "com.enkelm.piroam.explorer",
          label = "Pi Roam",
          options = options,
        },
      }
      if not res then error(err or "Could not open Pi Roam Explorer.", 0) end
      return res
    end,
  }

  rex.action{
    name = "pi_roam_open_tab",
    title = "Pi Roam: Open in New Tab",
    category = "Pi Roam",
    keywords = "pi roam tab workspace things sessions",
    description = "Open the Pi Roam Explorer in a new tab of the current session.",
    args = {
      workspace = "string?",
      tab = "string?",
    },
    run = function(ctx, args)
      if not ctx.session_id then
        error("Focus a session before opening a Pi Roam tab.", 0)
      end
      local options = {}
      if args and args.workspace and args.workspace ~= "" then options.workspace = args.workspace end
      if args and args.tab and args.tab ~= "" then options.tab = args.tab end
      local res, err = rex.session.new_window{
        session_id = ctx.session_id,
        label = "Pi Roam",
        focus = true,
        layout = rex.layout.block{
          flavor = "com.enkelm.piroam.explorer",
          label = "Pi Roam",
          options = options,
        },
      }
      if not res then error(err or "Could not open Pi Roam tab.", 0) end
      return res
    end,
  }

  rex.action{
    name = "pi_roam_things",
    title = "Pi Roam: Browse Things",
    category = "Pi Roam",
    keywords = "pi roam things browse inspect",
    description = "Open the Pi Roam Explorer directly on the Things tab.",
    run = function(ctx)
      return rex.invoke("pi_roam_open", { tab = "things" })
    end,
  }

  local keys = opts.keys
  if keys ~= false then
    local open_key = (type(keys) == "table" and keys.open ~= nil) and keys.open or "ctrl+cmd+r"
    local tab_key = (type(keys) == "table" and keys.tab ~= nil) and keys.tab or "ctrl+shift+cmd+r"
    if open_key then rex.bind(open_key, "pi_roam_open") end
    if tab_key then rex.bind(tab_key, "pi_roam_open_tab") end
  end
end

return M
