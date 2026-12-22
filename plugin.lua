-- Rex Lua block plugin entry point for Pi Roam.
-- Declared in ~/.config/rex/init.lua via rex.plugin{ name = "pi-roam", module = "rex-pi-roam.plugin" }.

local bridge = require("rex-pi-roam.lib.bridge")
local explorer = require("rex-pi-roam.lib.explorer")
local session = require("rex-pi-roam.lib.session")
local thing = require("rex-pi-roam.lib.thing")

bridge.start_supervisor()

explorer.register()
session.register()
thing.register()
