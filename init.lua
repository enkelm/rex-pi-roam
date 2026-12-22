-- Rex configuration module for the 1:1 Pi Roam interface inside Rex.
-- Usage in ~/.config/rex/init.lua:
--   require("rex-pi-roam").setup()

local M = {}

local LADYBIRD_APP_BIN = "/Applications/Ladybird.app/Contents/MacOS/Ladybird"

local function file_readable(path)
  if not path or path == "" then return false end
  local f = io.open(path, "r")
  if f then f:close() return true end
  return false
end

local function plugin_root_dir()
  local info = debug.getinfo(1, "S")
  local src = info and info.source or ""
  if src:sub(1, 1) == "@" then src = src:sub(2) end
  local dir = src:match("^(.*)/init%.lua$")
  if dir and file_readable(dir .. "/bridge/common.mjs") then return dir end
  local home = os.getenv("HOME") or ""
  local cfg_root = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
  local candidates = {
    cfg_root .. "/rex/rex-pi-roam",
    home .. "/Projects/oss/rex-pi-roam",
  }
  for _, c in ipairs(candidates) do
    if file_readable(c .. "/bridge/common.mjs") then return c end
  end
  return dir or "."
end

local function write_browser_config(browser_opt)
  if browser_opt == nil then return end
  local cfg
  if type(browser_opt) == "string" then
    cfg = { engine = browser_opt }
  elseif type(browser_opt) == "table" then
    cfg = browser_opt
  else
    return
  end
  local home = os.getenv("HOME") or ""
  local cfg_root = os.getenv("XDG_CONFIG_HOME") or (home ~= "" and (home .. "/.config") or "")
  if cfg_root == "" then return end
  local path = cfg_root .. "/rex/pi-roam-browser.json"
  local encoded = rex.json and rex.json.encode and rex.json.encode(cfg) or nil
  if not encoded then return end
  local f = io.open(path, "w")
  if f then
    f:write(encoded .. "\n")
    f:close()
  end
end

local function find_node_bin()
  local override = os.getenv("PI_ROAM_NODE")
  if override and override ~= "" then return override end
  local home = os.getenv("HOME") or ""
  local support = os.getenv("PI_ROAM_SUPPORT_DIR") or (home .. "/Library/Application Support/Pi")
  local r = rex.exec({
    "/bin/sh",
    "-c",
    'ls -td "' .. support .. '/runtime"/*/node/bin/node 2>/dev/null | head -n 1',
  }, { timeout = 3 })
  if r and r.ok and r.stdout then
    local bin = r.stdout:gsub("%s+$", "")
    if bin ~= "" then return bin end
  end
  local p = rex.exec({ "/bin/sh", "-c", "command -v node" }, {
    env = { PATH = rex.exec.login_path() },
    timeout = 3,
  })
  if p and p.ok and p.stdout then
    local bin = p.stdout:gsub("%s+$", "")
    if bin ~= "" then return bin end
  end
  return "node"
end

function M.setup(opts)
  opts = opts or {}

  if opts.browser ~= nil then
    write_browser_config(opts.browser)
  end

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

  rex.action{
    name = "pi_roam_browser_signin",
    title = "Pi Roam: Sign in Embedded Browser",
    category = "Pi Roam",
    keywords = "pi roam browser ladybird signin login auth owner",
    description = "Mint a one-time Pi Roam owner sign-in URL and open it in the embedded browser (Ladybird --profile rex).",
    args = {
      dpr = "number?",
      profile = "string?",
    },
    run = function(ctx, args)
      if not ctx.session_id or not ctx.block_id then
        error("Focus a pane before opening the Pi Roam sign-in browser.", 0)
      end
      local root = plugin_root_dir()
      local node_bin = find_node_bin()
      local r = rex.exec({
        node_bin,
        "-e",
        'import { pathToFileURL } from "node:url"; const m = await import(pathToFileURL(process.argv[1]).href); console.log(await m.mintOwnerSignInUrl());',
        root .. "/bridge/common.mjs",
      }, { timeout = 10 })
      if not (r and r.ok and r.stdout) then
        error("Could not mint Pi Roam owner sign-in URL: " .. tostring(r and r.stderr or "unknown error"), 0)
      end
      local url = r.stdout:gsub("%s+$", "")
      if url == "" then error("Empty owner sign-in URL returned by Pi Roam.", 0) end

      local profile = (args and args.profile) or (type(opts.browser) == "table" and opts.browser.profile) or "rex"
      local dpr = tostring((args and args.dpr) or (type(opts.browser) == "table" and opts.browser.dpr) or 1)
      if file_readable(LADYBIRD_APP_BIN) then
        local res, err = rex.session.new_split{
          session_id = ctx.session_id,
          anchor_id = ctx.block_id,
          direction = "horizontal",
          side = "after",
          ratio = 0.5,
          focus = true,
          layout = rex.layout.block{
            flavor = "com.superlogical.terminal.shell",
            label = "Pi Roam · Sign In",
            options = {
              command = { LADYBIRD_APP_BIN, "--headless=terminal", "--profile", profile, "--device-pixel-ratio", dpr, url },
            },
          },
        }
        if not res then error(err or "Could not open Ladybird sign-in split.", 0) end
        return res
      end

      local open_res = rex.exec({ "rex", "open", url }, {
        env = { PATH = rex.exec.login_path() },
        timeout = 15,
      })
      if not (open_res and open_res.ok) then
        rex.exec({ "/usr/bin/open", url }, { timeout = 15 })
      end
      return { url = url, external = true }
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
