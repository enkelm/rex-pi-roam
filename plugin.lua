-- Rex Lua block plugin entry point for the 1:1 Pi Roam interface.
-- Declared in ~/.config/rex/init.lua via rex.plugin{ name = "pi-roam", module = "rex-pi-roam.plugin" }.

local bridge = require("rex-pi-roam.lib.bridge")
local rail = require("rex-pi-roam.lib.rail")
local main_view = require("rex-pi-roam.lib.main")
local modal = require("rex-pi-roam.lib.modal")
local changes = require("rex-pi-roam.lib.changes")
local info = require("rex-pi-roam.lib.info")
local thing = require("rex-pi-roam.lib.thing")
local widget = require("rex-pi-roam.lib.widget")

bridge.start_supervisor()

rail.register()
main_view.register()
modal.register()
changes.register()
info.register()
thing.register()
widget.register()
