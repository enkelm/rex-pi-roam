-- 1:1 Pi Roam Main Workspace custom Lua block (com.enkelm.piroam.main)
-- Hosts Chat (rich ANSI-styled Markdown transcript, right-aligned user bubbles,
-- optimistic send, auto-scroll, spinner/elapsed timer, interactive /commands popup list,
-- native Rex floating windows for Model Picker, + Add Pane, Global Search, Figures, Subagents, Inbox),
-- Start Screen, Home, Settings, Inbox, Search, and Thing Editor.
-- Strictly adheres to native Rex terminal theming (16 ANSI colors + attributes, zero hardcoded RGB).

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local modal = require("rex-pi-roam.lib.modal")
local transcript = require("rex-pi-roam.lib.transcript")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local CODING_TOOLS = { "read", "write", "edit", "bash" }
local DETAIL_NAMES = { "Answers", "Standard", "Thinking", "Every step" }

local SLASH_COMMANDS = {
  { cmd = "/compact",  args = "[note]", desc = "Compact context",         takes_args = true },
  { cmd = "/model",    args = "",       desc = "Choose model & thinking" },
  { cmd = "/steps",    args = "",       desc = "Inspect tool steps" },
  { cmd = "/folder",   args = "",       desc = "Working folder & machine" },
  { cmd = "/plugins",  args = "",       desc = "Manage Pi Roam plugins" },
  { cmd = "/share",    args = "",       desc = "Presence, elevations & roles" },
  { cmd = "/terminal", args = "",       desc = "Pi Roam PTY terminal",    aliases = { "/term" } },
  { cmd = "/shell",    args = "",       desc = "Local shell in folder" },
  { cmd = "/files",    args = "",       desc = "Rex File Browser" },
  { cmd = "/changes",  args = "",       desc = "Git changes & diffs" },
  { cmd = "/info",     args = "",       desc = "Session overview & usage" },
  { cmd = "/new",      args = "",       desc = "Start a new session" },
  { cmd = "/home",     args = "",       desc = "Pi Roam Home" },
  { cmd = "/settings", args = "",       desc = "Workspace settings" },
  { cmd = "/inbox",    args = "",       desc = "Open Inbox" },
  { cmd = "/search",   args = "",       desc = "Global search" },
  { cmd = "/clear",    args = "",       desc = "Clear composer input" },
}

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

local function current_draft_key(block)
  if block.state.mode == "chat" and block.state.session and block.state.session ~= "" then
    return block.state.session
  end
  if block.state.mode == "start" then
    return "__start__"
  end
  return nil
end

local function save_current_draft(block)
  local key = current_draft_key(block)
  if not key or not block.cache.composer then return end
  local txt = (block.cache.multiline_text and block.cache.multiline_text ~= "")
    and block.cache.multiline_text
    or (block.cache.composer.text or "")
  hub.save_draft(key, txt, block.cache.pending_mentions or {})
end

local function restore_draft(block)
  local key = current_draft_key(block)
  if not key or not block.cache.composer then return end
  local txt, pm = hub.load_draft(key)
  if txt:find("\n", 1, true) then
    block.cache.multiline_text = txt
    block.cache.composer.text = ""
  else
    block.cache.multiline_text = nil
    block.cache.composer.text = txt
  end
  block.cache.pending_mentions = pm
end

local function join_path(folder, rel)
  if not rel or rel == "" then return folder or "" end
  if rel:sub(1, 1) == "/" then return rel end
  if not folder or folder == "" then return rel end
  if folder:sub(-1) == "/" then return folder .. rel end
  return folder .. "/" .. rel
end

local function count_active_mentions(text, pending_mentions)
  if type(text) ~= "string" or text == "" then return 0 end
  local n = 0
  local seen = {}
  for _, pm in ipairs(pending_mentions or {}) do
    if pm and pm.label and pm.label ~= "" and not seen[pm.label] then
      if text:find("@" .. pm.label, 1, true) then
        seen[pm.label] = true
        n = n + 1
      end
    end
  end
  return n
end

-- Detect an active `@<query>` token at the end of the composer (not when starting with `/`).
local function detect_at_mention(text, dismissed_pos, pending_mentions)
  if type(text) ~= "string" or text == "" then return nil end
  if text:sub(1, 1) == "/" then return nil end

  local at_pos = nil
  local i = #text
  while i >= 1 do
    local b = text:sub(i, i)
    if b == "@" then
      if i == 1 or text:sub(i - 1, i - 1):match("%s") then
        at_pos = i
      end
      break
    elseif b == "\n" or b == "\r" then
      break
    end
    i = i - 1
  end
  if not at_pos then return nil end
  if dismissed_pos and dismissed_pos == at_pos then return nil end

  local after = text:sub(at_pos + 1)
  if after:find("[\r\n@]") then return nil end

  -- Allow up to 1 space after `@` (e.g. `@My Doc`), reject 2+ spaces
  local spaces = 0
  for _ in after:gmatch(" ") do spaces = spaces + 1 end
  if spaces > 1 then return nil end

  -- If `after` ends with a space and matches an already-inserted pending mention, it's complete!
  if after:sub(-1) == " " then
    local trimmed = after:sub(1, -2)
    for _, pm in ipairs(pending_mentions or {}) do
      if pm and pm.label == trimmed then
        return nil
      end
    end
  end

  return { start_pos = at_pos, query = after }
end

local function active_files_context(block)
  local sdata = block.cache.session_data
  if block.state.mode == "chat" and sdata and sdata.location and sdata.location.machine and sdata.location.folder then
    return {
      workspace = block.state.session or "",
      machine = sdata.location.machine,
      folder = sdata.location.folder,
    }
  end
  if block.state.mode == "start" then
    if block.cache.start_machine and block.cache.start_folder then
      return {
        workspace = (block.cache.start_project and block.cache.start_project.workspace) or "",
        machine = block.cache.start_machine,
        folder = block.cache.start_folder,
      }
    end
    local rec = hub.rail_data and hub.rail_data.recentFolders or {}
    if rec[1] and rec[1].machine and rec[1].folder then
      return {
        workspace = (block.cache.start_project and block.cache.start_project.workspace) or "",
        machine = rec[1].machine,
        folder = rec[1].folder,
      }
    end
  end
  return nil
end

local function schedule_mention_files_search(block, query)
  local fctx = active_files_context(block)
  block.cache.mention_search_gen = (block.cache.mention_search_gen or 0) + 1
  local gen = block.cache.mention_search_gen
  if not fctx then
    block.cache.mention_files = nil
    block.cache.mention_searching = false
    return
  end

  block.cache.mention_searching = true
  block:after(0.15, function()
    if block.cache.mention_search_gen ~= gen then return end
    bridge.request("files_search", {
      workspace = fctx.workspace,
      machine = fctx.machine,
      folder = fctx.folder,
      query = query or "",
    }, function(ok, res)
      if block.cache.mention_search_gen ~= gen then return end
      block.cache.mention_searching = false
      if ok and type(res) == "table" and type(res.files) == "table" then
        block.cache.mention_files = {
          files = res.files,
          machine = fctx.machine,
          folder = fctx.folder,
          query = query or "",
        }
      else
        block.cache.mention_files = nil
      end
      block:redraw()
    end)
  end)
end

local function build_mention_candidates(block, query)
  local st = ui.styles
  local q = (query or ""):lower():match("^%s*(.-)%s*$")
  local tokens = {}
  for tok in q:gmatch("%S+") do tokens[#tokens + 1] = tok end

  local function matches(text)
    if #tokens == 0 then return true end
    local hay = (text or ""):lower()
    for _, tok in ipairs(tokens) do
      if not hay:find(tok, 1, true) then return false end
    end
    return true
  end

  local out = {}
  local rdata = hub.rail_data or {}
  local sdata = block.cache.session_data or {}
  local root_ws = rdata.workspaces and rdata.workspaces[""]
  local root_concrete = (root_ws and root_ws.info and root_ws.info.workspace) or ""
  local cur_ws = (block.state.mode == "chat" and block.state.session ~= "" and block.state.session) or root_concrete

  -- 1. Current workspace / session Things (plus root Things)
  local seen_thing = {}
  local function add_things(list, fallback_ws)
    for _, th in ipairs(list or {}) do
      if th and th.thing and th.name and th.name ~= "" and not th.hidden and not seen_thing[th.thing] then
        if matches(th.name .. " " .. ui.short_kind(th.kind)) then
          seen_thing[th.thing] = true
          local ws_id = (th.from and th.from ~= "" and th.from) or fallback_ws or root_concrete
          out[#out + 1] = {
            badge = ui.kind_badge(th.kind),
            badge_st = ui.kind_style(th.kind),
            label = th.name,
            detail = ui.short_kind(th.kind),
            mention = {
              kind = "mention",
              type = th.kind,
              subject = { workspace = ws_id, thing = th.thing },
              label = th.name,
            },
          }
        end
      end
    end
  end
  add_things(sdata.things, cur_ws)
  if root_ws then add_things(root_ws.things, root_concrete) end

  -- 2. Live Files / Folders from debounced files_search
  local mf = block.cache.mention_files
  if mf and type(mf.files) == "table" then
    local fcount = 0
    for _, f in ipairs(mf.files) do
      if f and f.path and f.path ~= "" and matches(f.path) then
        fcount = fcount + 1
        if fcount > 10 then break end
        local is_dir = (f.kind == "directory")
        out[#out + 1] = {
          badge = is_dir and "DIR" or "FILE",
          badge_st = is_dir and st.link or st.ok,
          label = f.path,
          detail = is_dir and "Folder" or "File",
          mention = {
            kind = "mention",
            type = "pi.files.file",
            subject = { machine = mf.machine, path = join_path(mf.folder, f.path) },
            label = f.path,
          },
        }
      end
    end
  end

  -- 3. Sessions
  local seen_sess = {}
  for _, p in ipairs(rdata.pinned or {}) do
    local sid = p.row or p.workspace
    if sid and p.name and p.name ~= "" and not seen_sess[sid] and matches(p.name) then
      seen_sess[sid] = true
      out[#out + 1] = {
        badge = "CHAT",
        badge_st = st.cyan,
        label = p.name,
        detail = "Pinned session",
        mention = {
          kind = "mention",
          type = "pi.sessions.session",
          subject = { session = sid },
          label = p.name,
        },
      }
    end
  end
  for _, ws in pairs(rdata.workspaces or {}) do
    for _, ch in ipairs(ws.children or {}) do
      if (ch.leaf == true or ch.kind == "pi.sessions.session") and ch.workspace and ch.name and ch.name ~= "" and not seen_sess[ch.workspace] then
        if matches(ch.name) then
          seen_sess[ch.workspace] = true
          out[#out + 1] = {
            badge = "CHAT",
            badge_st = st.cyan,
            label = ch.name,
            detail = "Session",
            mention = {
              kind = "mention",
              type = "pi.sessions.session",
              subject = { session = ch.workspace },
              label = ch.name,
            },
          }
        end
      end
    end
  end

  -- 4. Projects
  local seen_proj = {}
  for _, ws in pairs(rdata.workspaces or {}) do
    for _, ch in ipairs(ws.children or {}) do
      if not (ch.leaf == true or ch.kind == "pi.sessions.session") and ch.workspace and ch.name and ch.name ~= "" and not seen_proj[ch.workspace] then
        if matches(ch.name) then
          seen_proj[ch.workspace] = true
          out[#out + 1] = {
            badge = "PROJ",
            badge_st = st.project,
            label = ch.name,
            detail = "Project",
            mention = {
              kind = "mention",
              type = "pi.mentions.workspace",
              subject = { workspace = ch.workspace },
              label = ch.name,
            },
          }
        end
      end
    end
  end

  -- Cap to 24 entries for crisp popup navigation
  if #out > 24 then
    local capped = {}
    for i = 1, 24 do capped[i] = out[i] end
    return capped
  end
  return out
end

local function accept_mention_candidate(block, cand, at_info)
  if not cand or not at_info then return false end
  local txt = block.cache.composer.text or ""
  local prefix = txt:sub(1, at_info.start_pos - 1)
  local inserted = "@" .. tostring(cand.label) .. " "
  block.cache.composer.text = prefix .. inserted

  local pm = block.cache.pending_mentions or {}
  local replaced = false
  for i, existing in ipairs(pm) do
    if existing.label == cand.label then
      pm[i] = { label = cand.label, part = cand.mention }
      replaced = true
      break
    end
  end
  if not replaced then
    pm[#pm + 1] = { label = cand.label, part = cand.mention }
  end
  block.cache.pending_mentions = pm
  block.cache.mention_sel = 1
  block.cache.mention_dismissed_at = nil
  block:redraw()
  return true
end

-- Split composer text around tracked `@<label>` occurrences into Pi Roam structured `parts`.
local function build_submit_parts(text, pending_mentions)
  local parts = rex.json.array()
  local active = {}
  local seen = {}
  for _, pm in ipairs(pending_mentions or {}) do
    if pm and pm.label and pm.label ~= "" and pm.part and not seen[pm.label] then
      if text:find("@" .. pm.label, 1, true) then
        seen[pm.label] = true
        active[#active + 1] = pm
      end
    end
  end
  if #active == 0 then
    parts[1] = text
    return parts
  end

  table.sort(active, function(a, b) return #a.label > #b.label end)

  local pos = 1
  local len = #text
  while pos <= len do
    local best_s, best_e, best_pm = nil, nil, nil
    for _, pm in ipairs(active) do
      local needle = "@" .. pm.label
      local s, e = text:find(needle, pos, true)
      if s and (not best_s or s < best_s or (s == best_s and #needle > (best_e - best_s + 1))) then
        best_s, best_e, best_pm = s, e, pm
      end
    end
    if not best_s then
      local tail = text:sub(pos)
      if tail ~= "" then parts[#parts + 1] = tail end
      break
    end
    if best_s > pos then
      parts[#parts + 1] = text:sub(pos, best_s - 1)
    end
    parts[#parts + 1] = best_pm.part
    pos = best_e + 1
  end

  if #parts == 0 then parts[1] = text end
  return parts
end

-- Match slash commands by prefix first, then substring in command name or description.
local function match_slash_commands(text, dismissed)
  if dismissed then return nil end
  if type(text) ~= "string" or text:sub(1, 1) ~= "/" or text:find("\n", 1, true) then
    return nil
  end
  local first_tok, has_space = text:match("^(/%S*)(%s*)")
  local tok = (first_tok or "/"):lower()
  local needle = tok:sub(2)

  local prefix_hits = {}
  local sub_hits = {}
  local seen = {}

  for _, c in ipairs(SLASH_COMMANDS) do
    local matched_prefix = (c.cmd:sub(1, #tok) == tok)
    if not matched_prefix and c.aliases then
      for _, a in ipairs(c.aliases) do
        if a:sub(1, #tok) == tok or tok:sub(1, #a) == a then
          matched_prefix = true
          break
        end
      end
    end
    if matched_prefix then
      prefix_hits[#prefix_hits + 1] = c
      seen[c.cmd] = true
    end
  end

  if needle ~= "" and (not has_space or has_space == "") then
    for _, c in ipairs(SLASH_COMMANDS) do
      if not seen[c.cmd] then
        local hay = (c.cmd:sub(2) .. " " .. c.desc):lower()
        if hay:find(needle, 1, true) then
          sub_hits[#sub_hits + 1] = c
        end
      end
    end
  end

  local out = {}
  for _, c in ipairs(prefix_hits) do out[#out + 1] = c end
  for _, c in ipairs(sub_hits) do out[#out + 1] = c end
  return out
end

local function stop_spinner_timer(block)
  if block.cache.spinner_timer then
    pcall(function() block.cache.spinner_timer:stop() end)
    block.cache.spinner_timer = nil
  end
end

local function combined_entries(block, data)
  local out = {}
  local seen = {}
  for _, e in ipairs(block.cache.earlier_entries or {}) do
    if e and (e.id == nil or not seen[e.id]) then
      if e.id ~= nil then seen[e.id] = true end
      out[#out + 1] = e
    end
  end
  for _, e in ipairs((data and data.entries) or {}) do
    if e and (e.id == nil or not seen[e.id]) then
      if e.id ~= nil then seen[e.id] = true end
      out[#out + 1] = e
    end
  end
  return out
end

local function has_earlier_entries(block, data)
  if block.cache.earlier_more ~= nil then
    return block.cache.earlier_more == true
  end
  return data ~= nil and data.hasEarlier == true
end

local function reconcile_optimistic(block, data)
  local opt = block.cache.optimistic
  if not opt then return end
  local now_ms = os.time() * 1000
  if (now_ms - (opt.sent_at or now_ms)) > 20000 then
    block.cache.optimistic = nil
    return
  end
  if not data then return end
  local entries = data.entries or {}
  for i = #entries, math.max(1, #entries - 6), -1 do
    local e = entries[i]
    if e and e.role == "user" then
      if (opt.baseline_id and e.id and e.id > opt.baseline_id) or (e.text == opt.text) then
        block.cache.optimistic = nil
        return
      end
    end
  end
  local queued = (data.live and data.live.queued) or {}
  for _, q in ipairs(queued) do
    if q and q.text == opt.text then
      block.cache.optimistic = nil
      return
    end
  end
end

local function refresh_transcript(block, force_bottom)
  if block.state.mode ~= "chat" then return end
  local data = block.cache.session_data
  local lines = transcript.build_chat_lines({
    data = data,
    entries = combined_entries(block, data),
    optimistic = block.cache.optimistic,
    detail_level = block.state.detail_level or 2,
    col_width = block.cache.last_width or 76,
    loading_earlier = block.cache.loading_earlier == true,
    has_earlier = has_earlier_entries(block, data),
    spinner_idx = block.cache.spinner_idx or 1,
    busy_started_at = block.cache.busy_started_at,
  })
  block.cache.transcript:set_lines(lines, force_bottom == true)
end

local function sync_spinner_timer(block)
  local data = block.cache.session_data
  local active = (block.state.mode == "chat")
    and (((data and data.live and (data.live.busy == true or data.live.compacting == true)) == true)
      or block.cache.optimistic ~= nil)

  if active then
    if not block.cache.busy_started_at then
      local live_start = data and data.live and data.live.startedAt
      block.cache.busy_started_at = (type(live_start) == "number" and live_start > 0)
        and math.floor(live_start / 1000)
        or os.time()
    end
    if not block.cache.spinner_timer then
      block.cache.spinner_idx = block.cache.spinner_idx or 1
      block.cache.spinner_timer = block:every(0.15, function()
        block.cache.spinner_idx = ((block.cache.spinner_idx or 1) % #ui.SPINNER_FRAMES) + 1
        refresh_transcript(block, false)
        block:redraw()
      end)
    end
  else
    stop_spinner_timer(block)
    block.cache.busy_started_at = nil
  end
end

local function build_thing_switches(data)
  local kind = data and data.kind or ""
  local state = data and data.content and data.content.state or {}
  local rows = {}
  if kind == "pi.tools.coding" then
    local dis = {}
    for _, t in ipairs(state.disabled or {}) do dis[t] = true end
    for _, tool in ipairs(CODING_TOOLS) do
      rows[#rows + 1] = { key = tool, mode = "coding_tool", enabled = not dis[tool], label = tool, desc = (not dis[tool]) and "enabled" or "disabled" }
    end
    rows[#rows + 1] = { key = "maxLines", mode = "readonly", label = "maxLines", desc = tostring(state.maxLines or "") }
    rows[#rows + 1] = { key = "maxBytes", mode = "readonly", label = "maxBytes", desc = tostring(state.maxBytes or "") }
    return rows
  end
  local keys = {}
  for k, v in pairs(state) do
    if type(v) == "boolean" then keys[#keys + 1] = k end
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    rows[#rows + 1] = { key = k, mode = "bool_switch", enabled = state[k] == true, label = k, desc = state[k] and "on" or "off" }
  end
  return rows
end

local function format_thing_body(data)
  if not data then return "Loading Thing…" end
  local kind = data.kind or ""
  local content = data.content or {}
  local row = data.row or {}
  if kind == "pi.markdown-documents.document" then
    if content.error then return "Error: " .. tostring(content.error) end
    local md = content.markdown or ""
    return md ~= "" and md or "(empty document — press a to append or e to edit)"
  end
  if kind == "pi.prompt.instructions" then
    local txt = content.state and content.state.text or ""
    return txt ~= "" and txt or "(empty instructions — press a to append or e to edit)"
  end
  local lines = {
    "Name:       " .. tostring(row.name or ""),
    "Kind:       " .. tostring(kind),
    "Thing ID:   " .. tostring(data.thing or ""),
    "Workspace:  " .. tostring(row.from or data.workspace or "Root"),
  }
  if row.ticks and #row.ticks > 0 then
    lines[#lines + 1] = "Ticks:      " .. table.concat(row.ticks, ", ")
  end
  if content.type == "state" and content.state then
    lines[#lines + 1] = ""
    lines[#lines + 1] = ui.pretty_json(content.state)
  elseif content.type == "error" then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Error: " .. tostring(content.error)
  end
  return table.concat(lines, "\n")
end

local function clear_active_sub(block)
  stop_spinner_timer(block)
  ui.stop_nvim_sync(block)
  ui.stop_nvim_compose(block)
  if block.cache.active_sub then
    bridge.unsubscribe(block.cache.active_sub)
    block.cache.active_sub = nil
  end
end

local navigate_to

local function open_native_modal(block, kind, fallback_target, extra, custom_label)
  local ok, err = hub.open_float(block.id, {
    kind = kind,
    label = custom_label or modal.LABELS[kind] or "Pi Roam",
    extra = extra,
  }, modal.BOUNDS[kind])
  if not ok then
    if fallback_target then
      navigate_to(block, fallback_target)
    else
      set_toast(block, "Could not open floating window: " .. tostring(err), true)
    end
  end
end

navigate_to = function(block, target)
  target = target or { mode = "start" }
  save_current_draft(block)
  clear_active_sub(block)
  block.state.mode = target.mode or "start"
  block.state.session = target.session or ""
  block.state.conversation = target.conversation or "1"
  block.state.workspace = target.workspace or ""
  block.state.thing = target.thing or ""
  block.state.kind = target.kind or ""
  block.state.request = target.request or ""
  block.state.title = target.title or ""

  block.cache.main_list = nil
  block.cache.list_sel = 1
  block.cache.session_data = nil
  block.cache.thing_data = nil
  block.cache.request_data = nil
  block.cache.search_hits = {}
  block.cache.switch_rows = {}
  block.cache.optimistic = nil
  block.cache.earlier_entries = {}
  block.cache.earliest_id = nil
  block.cache.earlier_more = nil
  block.cache.loading_earlier = false
  block.cache.busy_started_at = nil
  block.cache.slash_sel = 1
  block.cache.slash_dismissed = false
  block.cache.mention_sel = 1
  block.cache.mention_dismissed_at = nil
  block.cache.mention_files = nil
  block.cache.mention_searching = false
  block.cache.mention_search_gen = (block.cache.mention_search_gen or 0) + 1
  block.cache.pending_mentions = {}
  block.cache.multiline_text = nil
  block.cache.hist_idx = nil
  block.cache.hist_saved = nil
  block.state.send_to = "agent"
  block.cache.transcript = transcript.new({ follow_tail = true })

  if block.state.mode == "chat" and block.state.session ~= "" then
    block.cache.composing = true
    restore_draft(block)
    block:set_title("Chat · " .. (block.state.title ~= "" and block.state.title or "Pi Roam"))
    local sub_id = "main-sess:" .. block.id
    block.cache.active_sub = sub_id
    bridge.subscribe(sub_id, "session", {
      session = block.state.session,
      conversation = tostring(block.state.conversation or "1"),
    }, function(_, data)
      block.cache.session_data = data
      reconcile_optimistic(block, data)
      local nm = (data and data.info and data.info.name) or block.state.title or "Chat"
      block:set_title("Chat · " .. nm)
      sync_spinner_timer(block)
      refresh_transcript(block, false)
      hub.notify_session_update()
      block:redraw()
    end)
  elseif block.state.mode == "start" then
    block.cache.composing = true
    block.cache.start_project = nil
    block.cache.start_folder = nil
    block.cache.start_machine = nil
    restore_draft(block)
    block:set_title("Pi Roam · New")
  elseif block.state.mode == "home" then
    block.cache.composing = false
    block:set_title("Pi Roam · Home")
  elseif block.state.mode == "settings" then
    block.cache.composing = false
    block:set_title("Pi Roam · " .. (block.state.title ~= "" and block.state.title or "Settings"))
  elseif block.state.mode == "inbox" then
    block.cache.composing = false
    block:set_title("Pi Roam · Inbox")
  elseif block.state.mode == "search" then
    block.cache.composing = true
    block.cache.search_field.text = ""
    block:set_title("Pi Roam · Search")
  elseif block.state.mode == "thing" and block.state.thing ~= "" then
    block.cache.composing = false
    block:set_title("π " .. (block.state.title ~= "" and block.state.title or "Thing"))
    local sub_id = "main-thing:" .. block.id
    block.cache.active_sub = sub_id
    bridge.subscribe(sub_id, "thing", {
      workspace = block.state.workspace or "",
      thing = block.state.thing,
      kind = block.state.kind,
    }, function(_, data)
      block.cache.thing_data = data
      if data and data.kind then block.state.kind = data.kind end
      if data and data.row and data.row.name then
        block.state.title = data.row.name
        block:set_title("π " .. data.row.name)
      end
      if is_defaults_kind(data and data.kind or block.state.kind) then
        block.cache.switch_rows = build_defaults_rows(data)
      else
        block.cache.switch_rows = build_thing_switches(data)
      end
      block.cache.tv.text = format_thing_body(data)
      block:redraw()
    end)
  end

  block:redraw()
end

local function execute_add_pane(block, item)
  if not item then return end
  local data = block.cache.session_data or {}
  local loc = data.location or {}
  local folder = loc.folder or os.getenv("HOME") or "/"

  if item.id == "files" then
    local _, err = ui.open_rex_files(block.id, folder)
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "pi_term" then
    local _, err = ui.open_pi_terminal(block.id, {
      session = block.state.session,
      machine = loc.machine,
      folder = loc.folder,
      label = "Pi Terminal",
    })
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "attach_term" then
    local _, err = ui.open_pi_terminal(block.id, {
      session = block.state.session,
      terminal = item.terminal,
      label = "Pi Term",
    })
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "local_shell" then
    local _, err = ui.open_pi_terminal(block.id, {
      local_shell = true,
      folder = folder,
      label = "Shell",
    })
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "changes" then
    local _, err = ui.open_split(block.id, "com.enkelm.piroam.changes", "Changes", {
      session = block.state.session,
      machine = loc.machine or "",
      folder = loc.folder or "",
    }, { direction = "horizontal", side = "after", ratio = 0.55 })
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "info" then
    local _, err = ui.open_split(block.id, "com.enkelm.piroam.info", "Session Info", {
      session = block.state.session,
      conversation = tostring(block.state.conversation or "1"),
    }, { direction = "horizontal", side = "after", ratio = 0.55 })
    if err then set_toast(block, tostring(err), true) end
  elseif item.id == "new_doc" then
    local name = block:input{ title = "New Markdown Document name" }
    if not name or name == "" then return end
    bridge.request("make_thing", {
      workspace = block.state.session,
      kind = "pi.markdown-documents.document",
      name = name,
      input = { markdown = "# " .. name .. "\n\n" },
    }, function(ok, res)
      if not ok then set_toast(block, tostring(res), true)
      elseif type(res) == "table" and res.thing then
        block:after(0, function()
          ui.open_split(block.id, "com.enkelm.piroam.main", name, {
            mode = "thing",
            workspace = block.state.session,
            thing = res.thing,
            kind = "pi.markdown-documents.document",
            title = name,
          }, { direction = "horizontal", side = "after", ratio = 0.55 })
        end)
      end
    end)
  elseif item.id == "open_thing" and item.thing then
    ui.open_split(block.id, "com.enkelm.piroam.main", item.thing.name or "Thing", {
      mode = "thing",
      workspace = block.state.session,
      thing = item.thing.thing,
      kind = item.thing.kind,
      title = item.thing.name,
    }, { direction = "horizontal", side = "after", ratio = 0.55 })
  end
  block:redraw()
end

local function apply_model_choice(block, choice)
  if not choice then return end
  local payload = {
    provider = choice.provider,
    model = choice.model,
    thinking = choice.thinking or "off",
  }
  local display = choice.name or choice.model or "model"
  if block.state.mode == "start" then
    block.cache.start_model = payload
    block.cache.start_thinking = payload.thinking
    set_toast(block, "Model: " .. display)
  elseif block.state.mode == "chat" and block.state.session ~= "" then
    bridge.request("set_model", {
      session = block.state.session,
      conversation = tostring(block.state.conversation or "1"),
      model = payload,
    }, function(ok, err)
      set_toast(block, ok and ("Model → " .. display .. " · " .. payload.thinking) or ("Model switch failed: " .. tostring(err)), not ok)
    end)
  end
  block:redraw()
end

local function apply_location_choice(block, loc)
  if not loc or not loc.machine or not loc.folder then return end
  if block.state.mode == "start" then
    block.cache.start_machine = loc.machine
    block.cache.start_folder = loc.folder
    set_toast(block, "Folder: " .. ui.short_path(loc.folder))
  elseif block.state.mode == "chat" and block.state.session ~= "" then
    bridge.request("set_location", {
      session = block.state.session,
      conversation = tostring(block.state.conversation or "1"),
      location = { machine = loc.machine, folder = loc.folder },
    }, function(ok, err)
      set_toast(block, ok and ("Folder → " .. ui.short_path(loc.folder)) or ("Move folder failed: " .. tostring(err)), not ok)
    end)
  end
  block:redraw()
end

local function load_earlier_messages(block)
  if block.cache.loading_earlier then return end
  local data = block.cache.session_data
  if not data or not has_earlier_entries(block, data) then
    set_toast(block, "Already at start of conversation")
    return
  end
  local first_id = block.cache.earliest_id or data.firstRawEntryId
  if not first_id then
    local entries = combined_entries(block, data)
    if entries[1] and entries[1].id then first_id = entries[1].id end
  end
  if not first_id or first_id <= 1 then
    block.cache.earlier_more = false
    refresh_transcript(block, false)
    block:redraw()
    return
  end

  block.cache.loading_earlier = true
  block.cache.transcript.follow_tail = false
  refresh_transcript(block, false)
  block:redraw()

  bridge.request("chat_load_earlier", {
    session = block.state.session,
    conversation = tostring(block.state.conversation or "1"),
    maxEntry = first_id - 1,
    limit = 50,
  }, function(ok, res)
    block.cache.loading_earlier = false
    if not ok or type(res) ~= "table" then
      set_toast(block, "Load earlier failed: " .. tostring(res), true)
      refresh_transcript(block, false)
      block:redraw()
      return
    end
    local loaded = res.entries or {}
    local merged = {}
    for _, e in ipairs(loaded) do merged[#merged + 1] = e end
    for _, e in ipairs(block.cache.earlier_entries or {}) do merged[#merged + 1] = e end
    block.cache.earlier_entries = merged
    if res.firstId then block.cache.earliest_id = res.firstId end
    block.cache.earlier_more = res.more == true
    refresh_transcript(block, false)
    set_toast(block, "Loaded " .. tostring(#loaded) .. " earlier message" .. (#loaded == 1 and "" or "s"))
  end)
end

local function run_slash_command(block, text)
  local cmd, rest = text:match("^(/%S+)%s*(.*)$")
  if not cmd then return false end
  local cl = cmd:lower()

  block.cache.slash_sel = 1
  block.cache.slash_dismissed = false

  if cl == "/clear" then
    block.cache.composer.text = ""
    block.cache.multiline_text = nil
    block.cache.hist_idx = nil
    block.cache.hist_saved = nil
    block.cache.pending_mentions = {}
    ui.stop_nvim_compose(block)
    hub.clear_draft(current_draft_key(block))
    block:redraw()
    return true
  elseif cl == "/steps" then
    block.cache.composer.text = ""
    if block.state.mode ~= "chat" then
      set_toast(block, "/steps works inside an active Chat session", true)
      return true
    end
    block:redraw()
    open_native_modal(block, "steps")
    return true
  elseif cl == "/folder" then
    block.cache.composer.text = ""
    block:redraw()
    open_native_modal(block, "location")
    return true
  elseif cl == "/plugins" then
    block.cache.composer.text = ""
    block:redraw()
    open_native_modal(block, "plugins")
    return true
  elseif cl == "/share" then
    block.cache.composer.text = ""
    if block.state.mode ~= "chat" then
      set_toast(block, "/share works inside an active Chat session", true)
      return true
    end
    block:redraw()
    open_native_modal(block, "share")
    return true
  elseif cl == "/compact" then
    if block.state.mode ~= "chat" then
      set_toast(block, "/compact works inside an active Chat session", true)
      return true
    end
    block.cache.composer.text = ""
    bridge.request("chat_compact", {
      session = block.state.session,
      conversation = tostring(block.state.conversation or "1"),
      instructions = (rest and rest ~= "") and rest or nil,
    }, function(ok, err)
      set_toast(block, ok and "Compacting context…" or ("Compact failed: " .. tostring(err)), not ok)
    end)
    block:redraw()
    return true
  elseif cl == "/model" then
    block.cache.composer.text = ""
    block:redraw()
    open_native_modal(block, "model")
    return true
  elseif cl == "/terminal" or cl == "/term" then
    block.cache.composer.text = ""
    if block.state.mode == "chat" then
      execute_add_pane(block, { id = "pi_term" })
    else
      execute_add_pane(block, { id = "local_shell" })
    end
    return true
  elseif cl == "/shell" then
    block.cache.composer.text = ""
    execute_add_pane(block, { id = "local_shell" })
    return true
  elseif cl == "/files" then
    block.cache.composer.text = ""
    execute_add_pane(block, { id = "files" })
    return true
  elseif cl == "/changes" then
    block.cache.composer.text = ""
    if block.state.mode ~= "chat" then
      set_toast(block, "/changes works inside an active Chat session", true)
      return true
    end
    execute_add_pane(block, { id = "changes" })
    return true
  elseif cl == "/info" then
    block.cache.composer.text = ""
    if block.state.mode ~= "chat" then
      set_toast(block, "/info works inside an active Chat session", true)
      return true
    end
    execute_add_pane(block, { id = "info" })
    return true
  elseif cl == "/new" then
    block.cache.composer.text = ""
    navigate_to(block, { mode = "start", title = "New Session" })
    return true
  elseif cl == "/home" then
    block.cache.composer.text = ""
    navigate_to(block, { mode = "home", title = "Home" })
    return true
  elseif cl == "/settings" then
    block.cache.composer.text = ""
    local ws = block.state.session ~= "" and block.state.session or ""
    local ttl = ws ~= "" and ((block.state.title ~= "" and block.state.title or "Session") .. " Settings") or "Global Settings"
    navigate_to(block, { mode = "settings", workspace = ws, title = ttl })
    return true
  elseif cl == "/inbox" then
    block.cache.composer.text = ""
    block:redraw()
    open_native_modal(block, "inbox", { mode = "inbox", title = "Inbox" })
    return true
  elseif cl == "/search" then
    block.cache.composer.text = ""
    block:redraw()
    open_native_modal(block, "search", { mode = "search", title = "Search" })
    return true
  end
  return false
end

local function first_running_terminal(data)
  for _, t in ipairs((data and data.terminals) or {}) do
    if type(t) == "table" and type(t.run) == "table" and t.run.kind == "running" and t.terminal then
      return t
    end
  end
  return nil
end

local function open_or_attach_terminal(block)
  if block.state.mode ~= "chat" then return end
  local running = first_running_terminal(block.cache.session_data)
  if running then
    execute_add_pane(block, { id = "attach_term", terminal = running.terminal })
  else
    execute_add_pane(block, { id = "pi_term" })
  end
end

local function count_multiline_lines(txt)
  local n = 1
  for _ in tostring(txt or ""):gmatch("\n") do n = n + 1 end
  return n
end

local function open_compose_in_nvim(block)
  local m = block.state.mode or "start"
  if m ~= "chat" and m ~= "start" then return end
  local initial = (block.cache.multiline_text and block.cache.multiline_text ~= "")
    and block.cache.multiline_text
    or (block.cache.composer.text or "")
  ui.open_nvim_compose(block, initial, function(new_raw)
    local trimmed = tostring(new_raw or ""):gsub("\r\n", "\n"):gsub("\n+$", "")
    block.cache.hist_idx = nil
    block.cache.hist_saved = nil
    block.cache.composing = true
    if trimmed:find("\n", 1, true) then
      block.cache.multiline_text = trimmed
      block.cache.composer.text = ""
    else
      block.cache.multiline_text = nil
      block.cache.composer.text = trimmed
    end
    block:redraw()
  end, function(msg, is_err)
    set_toast(block, msg, is_err)
  end)
end

local function toggle_chat_mode(block)
  if block.state.mode ~= "chat" then return end
  if block.state.send_to == "people" then
    block.state.send_to = "agent"
    set_toast(block, "Agent mode: messaging Pi (^G for people)")
  else
    block.state.send_to = "people"
    set_toast(block, "Chat mode: messaging people (^G for Pi)")
  end
  block:redraw()
end

local function history_key(block)
  if block.state.mode == "chat" and block.state.session and block.state.session ~= "" then
    return block.state.session
  end
  return "__start__"
end

local function set_composer_value(block, val)
  local s = tostring(val or "")
  if s:find("\n", 1, true) then
    block.cache.multiline_text = s
    block.cache.composer.text = ""
  else
    block.cache.multiline_text = nil
    block.cache.composer.text = s
  end
end

local function cycle_prompt_history(block, dir)
  local key = history_key(block)
  local list = hub.history[key]
  if not list or #list == 0 then return false end

  if dir < 0 then
    if block.cache.hist_idx == nil then
      block.cache.hist_saved = (block.cache.multiline_text and block.cache.multiline_text ~= "")
        and block.cache.multiline_text
        or (block.cache.composer.text or "")
      block.cache.hist_idx = #list
    elseif block.cache.hist_idx > 1 then
      block.cache.hist_idx = block.cache.hist_idx - 1
    end
    set_composer_value(block, list[block.cache.hist_idx])
    block:redraw()
    return true
  else
    if block.cache.hist_idx == nil then return false end
    if block.cache.hist_idx < #list then
      block.cache.hist_idx = block.cache.hist_idx + 1
      set_composer_value(block, list[block.cache.hist_idx])
    else
      block.cache.hist_idx = nil
      set_composer_value(block, block.cache.hist_saved or "")
      block.cache.hist_saved = nil
    end
    block:redraw()
    return true
  end
end

local function submit_chat_or_start(block)
  local is_multiline = (block.cache.multiline_text ~= nil and block.cache.multiline_text ~= "")
  local text = is_multiline and block.cache.multiline_text or (block.cache.composer.text or "")
  if text:match("^%s*$") then return end

  if not is_multiline and text:sub(1, 1) == "/" then
    -- If user typed args (e.g. "/compact keep details"), run full text;
    -- otherwise if slash popup is open with a highlighted command, run that command!
    local has_args = text:find("%s+%S") ~= nil
    if not has_args then
      local matches = match_slash_commands(text, block.cache.slash_dismissed)
      if matches and #matches > 0 then
        local chosen = matches[block.cache.slash_sel or 1] or matches[1]
        if chosen and run_slash_command(block, chosen.cmd) then
          return
        end
      end
    end
    if run_slash_command(block, text) then
      return
    end
  end

  hub.push_history(history_key(block), text)
  block.cache.hist_idx = nil
  block.cache.hist_saved = nil
  block.cache.multiline_text = nil
  ui.stop_nvim_compose(block)

  if block.state.mode == "start" then
    local title = text:gsub("\n.*", ""):sub(1, 48)
    local submit_parts = build_submit_parts(text, block.cache.pending_mentions)
    block.cache.composer.text = ""
    block.cache.pending_mentions = {}
    hub.clear_draft("__start__")
    local parent = block.cache.start_project and block.cache.start_project.workspace or ""
    local input = { nameFromFirstMessage = true }
    if block.cache.start_model then input.model = block.cache.start_model end
    if block.cache.start_folder and block.cache.start_machine then
      input.location = { kind = "folder", location = { machine = block.cache.start_machine, folder = block.cache.start_folder } }
    end
    set_toast(block, "Starting session…")
    bridge.request("make_workspace", {
      parent = parent,
      kind = "pi.sessions.session",
      name = title,
      input = input,
    }, function(ok, res)
      if not ok or type(res) ~= "table" or not res.workspace then
        set_toast(block, "Could not start session: " .. tostring(res), true)
        return
      end
      local sid = res.workspace
      block:after(0, function()
        navigate_to(block, { mode = "chat", session = sid, title = title })
        hub.active_target = { mode = "chat", session = sid, title = title }
        hub.redraw_rails()
        block.cache.optimistic = { text = text, sent_at = os.time() * 1000, baseline_id = 0 }
        sync_spinner_timer(block)
        refresh_transcript(block, true)
        block:redraw()
        bridge.request("chat_submit", {
          session = sid,
          conversation = "1",
          text = text,
          parts = submit_parts,
          whenBusy = "steer",
          to = "agent",
        }, function(ok2, err2)
          if not ok2 then
            block.cache.optimistic = nil
            sync_spinner_timer(block)
            refresh_transcript(block, false)
            set_toast(block, "Send failed: " .. tostring(err2), true)
          end
        end)
      end)
    end)
    block:redraw()
    return
  end

  -- Chat mode submit: optimistic instant display + follow tail + spinner + structured MentionParts
  local data = block.cache.session_data
  local entries = (data and data.entries) or {}
  local last_id = (#entries > 0 and entries[#entries].id) or 0
  local submit_parts = build_submit_parts(text, block.cache.pending_mentions)
  local send_to = block.state.send_to or "agent"
  block.cache.composer.text = ""
  block.cache.pending_mentions = {}
  hub.clear_draft(block.state.session)
  if send_to == "agent" then
    block.cache.optimistic = { text = text, sent_at = os.time() * 1000, baseline_id = last_id }
    sync_spinner_timer(block)
    refresh_transcript(block, true)
  end
  block:redraw()

  bridge.request("chat_submit", {
    session = block.state.session,
    conversation = tostring(block.state.conversation or "1"),
    text = text,
    parts = submit_parts,
    whenBusy = block.state.when_busy or "steer",
    to = send_to,
  }, function(ok, err)
    if not ok then
      block.cache.optimistic = nil
      sync_spinner_timer(block)
      refresh_transcript(block, false)
      set_toast(block, "Send failed: " .. tostring(err), true)
    end
  end)
end

-- Draw bordered interactive `/commands` popup list right above the composer.
local function draw_slash_popup(block, popup_area, matches)
  local st = ui.styles
  local w = popup_area.width
  local h = popup_area.height
  if w < 10 or h < 3 then return end

  local top_row, rest = popup_area:cut_top(1)
  local body_area, bot_row = rest:cut_bottom(1)

  -- Top border: ╭─ Commands ───────── ↑↓ · Tab · ↵ ─╮
  local title_txt = " Commands "
  local hint_txt = w >= 42 and " ↑↓ · Tab · ↵ " or ""
  local inner_w = w - 2
  local left_dashes = 1
  local rem = math.max(1, inner_w - left_dashes - rex.text.width(title_txt) - rex.text.width(hint_txt) - (hint_txt ~= "" and 1 or 0))
  local top_spans = {
    { text = "╭" .. string.rep("─", left_dashes), style = st.border_focus },
    { text = title_txt, style = st.accent },
    { text = string.rep("─", rem), style = st.border_focus },
  }
  if hint_txt ~= "" then
    top_spans[#top_spans + 1] = { text = hint_txt, style = st.dim }
    top_spans[#top_spans + 1] = { text = "─", style = st.border_focus }
  end
  top_spans[#top_spans + 1] = { text = "╮", style = st.border_focus }
  ui.print_spans(top_row, 1, 1, top_spans)

  -- Side borders + inner list
  local left_b, mid_b = body_area:cut_left(2)
  local inner, right_b = mid_b:cut_right(2)
  for r = 1, body_area.height do
    left_b:print(1, r, st.border_focus("│ "))
    right_b:print(1, r, st.border_focus(" │"))
  end

  if #matches == 0 then
    inner:print(1, 1, st.dim("No matching slash command"))
    block.cache.slash_list = nil
  else
    if (block.cache.slash_sel or 1) > #matches then
      block.cache.slash_sel = #matches
    elseif (block.cache.slash_sel or 1) < 1 then
      block.cache.slash_sel = 1
    end
    local litems = {}
    for _, c in ipairs(matches) do
      litems[#litems + 1] = {
        st.cmd_name(c.cmd),
        st.dim(c.args or ""),
        st.plain(c.desc or ""),
      }
    end
    block.cache.slash_list = inner:list{
      items = litems,
      columns = {
        { width = 11 },
        { width = 8 },
        { width = "auto" },
      },
      selected = block.cache.slash_sel or 1,
    }
  end

  -- Bottom border
  bot_row:print(1, 1, st.border_focus("╰" .. string.rep("─", math.max(1, w - 2)) .. "╯"))
end

local function slash_popup_height(matches)
  if not matches then return 0 end
  return math.min(7, math.max(1, #matches)) + 2
end

-- Draw bordered interactive `@mentions` popup list right above the composer.
local function draw_mention_popup(block, popup_area, candidates, loading)
  local st = ui.styles
  local w = popup_area.width
  local h = popup_area.height
  if w < 10 or h < 3 then return end

  local top_row, rest = popup_area:cut_top(1)
  local body_area, bot_row = rest:cut_bottom(1)

  local title_txt = loading and " Mentions · searching… " or " Mentions "
  local hint_txt = w >= 42 and " ↑↓ · Tab · ↵ " or ""
  local inner_w = w - 2
  local left_dashes = 1
  local rem = math.max(1, inner_w - left_dashes - rex.text.width(title_txt) - rex.text.width(hint_txt) - (hint_txt ~= "" and 1 or 0))
  local top_spans = {
    { text = "╭" .. string.rep("─", left_dashes), style = st.border_focus },
    { text = title_txt, style = st.mention },
    { text = string.rep("─", rem), style = st.border_focus },
  }
  if hint_txt ~= "" then
    top_spans[#top_spans + 1] = { text = hint_txt, style = st.dim }
    top_spans[#top_spans + 1] = { text = "─", style = st.border_focus }
  end
  top_spans[#top_spans + 1] = { text = "╮", style = st.border_focus }
  ui.print_spans(top_row, 1, 1, top_spans)

  local left_b, mid_b = body_area:cut_left(2)
  local inner, right_b = mid_b:cut_right(2)
  for r = 1, body_area.height do
    left_b:print(1, r, st.border_focus("│ "))
    right_b:print(1, r, st.border_focus(" │"))
  end

  if #candidates == 0 then
    inner:print(1, 1, st.dim(loading and "Searching files & workspace…" or "No matching mentions"))
    block.cache.mention_list = nil
  else
    if (block.cache.mention_sel or 1) > #candidates then
      block.cache.mention_sel = #candidates
    elseif (block.cache.mention_sel or 1) < 1 then
      block.cache.mention_sel = 1
    end
    local litems = {}
    for _, c in ipairs(candidates) do
      litems[#litems + 1] = {
        (c.badge_st or st.cyan)(c.badge or ""),
        st.bold(c.label or ""),
        st.dim(c.detail or ""),
      }
    end
    block.cache.mention_list = inner:list{
      items = litems,
      columns = {
        { width = 6 },
        { width = "auto" },
        { width = 16 },
      },
      selected = block.cache.mention_sel or 1,
    }
  end

  bot_row:print(1, 1, st.border_focus("╰" .. string.rep("─", math.max(1, w - 2)) .. "╯"))
end

local function mention_popup_height(at_info, candidates)
  if not at_info then return 0 end
  return math.min(7, math.max(1, #(candidates or {}))) + 2
end

local function draw_composer_dock(block, area, opts, start_y)
  local st = ui.styles
  local col = ui.center_column(area, 76)
  local col_x0 = area.width > 76 and math.floor((area.width - 76) / 2) or 0
  local has_warning = opts.no_model == true
  local slash_matches = opts.slash_matches
  local at_info = opts.at_info
  local mention_cands = opts.mention_cands
  local y_area = col
  local cur_y = start_y or 1

  block.cache.hit = block.cache.hit or {}
  block.cache.slash_list = nil
  block.cache.slash_matches = slash_matches
  block.cache.mention_list = nil
  block.cache.mention_cands = mention_cands
  block.cache.mention_at_info = at_info

  -- Dock row above composer (Chat only: Running Term / Subagents / Follow left; Elevations / Share / Detail right)
  if opts.show_dock ~= false then
    local dock_row
    dock_row, y_area = y_area:cut_top(1)
    local lx = 1
    if opts.running_term then
      local tnum = tostring(opts.running_term.number or "1")
      local t_full = "▸ Term #" .. tnum .. " (^T)"
      ui.print_spans(dock_row, lx, 1, {
        { text = "▸ ", style = st.ok_bold },
        { text = "Term #" .. tnum, style = st.cyan },
        { text = " (^T)", style = st.dim },
      })
      local tw = rex.text.width(t_full)
      block.cache.hit.running_term = { y = cur_y, x1 = col_x0 + lx, x2 = col_x0 + lx + tw - 1, terminal = opts.running_term.terminal }
      lx = lx + tw + 2
    end
    if opts.subagent_count and opts.subagent_count > 0 then
      local s_lbl = "▸ Subagents · " .. tostring(opts.subagent_count) .. " (B)"
      dock_row:print(lx, 1, st.accent(s_lbl))
      local sw = rex.text.width(s_lbl)
      block.cache.hit.subagents = { y = cur_y, x1 = col_x0 + lx, x2 = col_x0 + lx + sw - 1 }
      lx = lx + sw + 2
    end
    if opts.follow_paused then
      local f_lbl = "↓ Follow (G)"
      dock_row:print(lx, 1, st.warn_bold(f_lbl))
      local fw = rex.text.width(f_lbl)
      block.cache.hit.follow = { y = cur_y, x1 = col_x0 + lx, x2 = col_x0 + lx + fw - 1 }
    end

    -- Right side: [⚡N]  [👥N / Share]  Detail:Standard · 🔔
    local dname = DETAIL_NAMES[block.state.detail_level or 2] or "Standard"
    local detail_full = "Detail:" .. dname .. " · 🔔"
    local dw = rex.text.width(detail_full)
    local share_lbl = (opts.presence_count and opts.presence_count > 0)
      and ("👥" .. tostring(opts.presence_count))
      or "Share"
    local shw = rex.text.width(share_lbl)
    local elev_lbl = (opts.elevation_count and opts.elevation_count > 0)
      and ("⚡" .. tostring(opts.elevation_count))
      or nil
    local elw = elev_lbl and rex.text.width(elev_lbl) or 0

    local total_rw = dw + 2 + shw + (elev_lbl and (elw + 2) or 0)
    local rx = math.max(1, col.width - total_rw + 1)

    if elev_lbl then
      dock_row:print(rx, 1, st.warn_bold(elev_lbl))
      block.cache.hit.elevations = { y = cur_y, x1 = col_x0 + rx, x2 = col_x0 + rx + elw - 1 }
      rx = rx + elw + 2
    end
    dock_row:print(rx, 1, st.dim(share_lbl))
    block.cache.hit.share = { y = cur_y, x1 = col_x0 + rx, x2 = col_x0 + rx + shw - 1 }
    rx = rx + shw + 2

    ui.print_spans(dock_row, rx, 1, {
      { text = "Detail:", style = st.dim },
      { text = dname, style = st.cyan },
      { text = " · 🔔", style = st.dim },
    })
    block.cache.hit.detail = { y = cur_y, x1 = col_x0 + rx, x2 = col_x0 + col.width }
    cur_y = cur_y + 1
  end

  -- Interactive bordered `/commands` or `@mentions` popup list directly above composer
  if slash_matches then
    local pop_h = slash_popup_height(slash_matches)
    if y_area.height > pop_h + 4 then
      local pop_area
      pop_area, y_area = y_area:cut_top(pop_h)
      draw_slash_popup(block, pop_area, slash_matches)
      cur_y = cur_y + pop_h
    end
  elseif at_info then
    local pop_h = mention_popup_height(at_info, mention_cands)
    if y_area.height > pop_h + 4 then
      local pop_area
      pop_area, y_area = y_area:cut_top(pop_h)
      draw_mention_popup(block, pop_area, mention_cands or {}, block.cache.mention_searching == true)
      cur_y = cur_y + pop_h
    end
  end

  -- Warning banner ("⚠ No model is chosen      Choose model (^P)")
  if has_warning then
    local wrow
    wrow, y_area = y_area:cut_top(1)
    wrow:apply(st.warn_bar)
    wrow:print(2, 1, st.warn_bold("⚠ No model is chosen"))
    wrow:print_right(1, st.warn_bold("Choose model (^P) "))
    block.cache.hit.warn_model = { y = cur_y, x1 = col_x0 + 1, x2 = col_x0 + col.width }
    cur_y = cur_y + 1
  end

  -- Composer Box: top border + input row + bottom action row + bottom border
  local comp_y1 = cur_y
  local b_st = block.cache.composing and st.border_focus or st.border_dim
  local box_top, after_top = y_area:cut_top(1)
  local w = box_top.width
  if w >= 4 then
    box_top:print(1, 1, b_st("╭" .. string.rep("─", w - 2) .. "╮"))
  end
  cur_y = cur_y + 1

  local after_in
  if opts.multiline_text and opts.multiline_text ~= "" then
    local nlines = count_multiline_lines(opts.multiline_text)
    local first_line = opts.multiline_text:match("^([^\n]*)") or ""
    local mrow1, rest_m = after_top:cut_top(1)
    mrow1:print(1, 1, b_st("│ "))
    ui.print_spans(mrow1, 3, 1, {
      { text = "[Multiline · " .. tostring(nlines) .. " lines", style = st.accent },
      { text = " · ↵ send · ^E edit · Esc clear]", style = st.dim },
    }, math.max(3, mrow1.width - 2))
    mrow1:print_right(1, b_st(" │"))
    cur_y = cur_y + 1

    local mrow2
    mrow2, after_in = rest_m:cut_top(1)
    mrow2:print(1, 1, b_st("│ "))
    ui.print_spans(mrow2, 3, 1, {
      { text = first_line ~= "" and first_line or "(blank first line)", style = first_line ~= "" and st.plain or st.dim },
    }, math.max(3, mrow2.width - 2))
    mrow2:print_right(1, b_st(" │"))
    cur_y = cur_y + 1
  else
    local in_row
    in_row, after_in = after_top:cut_top(1)
    in_row:print(1, 1, b_st("│ "))
    local _, inner = in_row:cut_left(2)
    local field_area, right_border = inner:cut_right(2)
    right_border:print(1, 1, b_st(" │"))
    field_area:field(block.cache.composer, {
      focused = block.cache.composing,
      placeholder = opts.placeholder or "Message Pi…",
    })
    if (block.cache.composer.text or "") == "" and opts.placeholder and opts.placeholder ~= "" then
      ui.print_spans(field_area, block.cache.composing and 2 or 1, 1, {
        { text = opts.placeholder, style = st.dim },
      })
    end
    cur_y = cur_y + 1
  end

  local act_row, after_act = after_in:cut_top(1)
  act_row:print(1, 1, b_st("│ "))
  act_row:print(3, 1, st.plus_action("+"))
  local ax = 5
  if opts.chat_mode == true then
    ui.print_spans(act_row, ax, 1, {
      { text = "[Chat · people ", style = st.warn_bold },
      { text = "^G", style = st.dim },
      { text = "]", style = st.warn_bold },
    })
    ax = ax + 20
  end
  local active_m_n = count_active_mentions(block.cache.composer.text or "", block.cache.pending_mentions)
  if active_m_n > 0 then
    local mbadge = "@" .. tostring(active_m_n)
    act_row:print(ax, 1, st.mention(mbadge))
    ax = ax + rex.text.width(mbadge) + 2
  end
  if opts.busy then
    local wb = tostring(block.state.when_busy or "steer")
    ui.print_spans(act_row, ax, 1, {
      { text = "[", style = st.dim },
      { text = wb, style = st.cyan },
      { text = " ^F]", style = st.dim },
    })
  end
  local send_str = opts.busy and "■ Stop (^C)" or "↑"
  local send_st = opts.busy and st.stop_btn or (block.cache.composing and st.send_ok or st.dim)
  local sw = rex.text.width(send_str)
  local sx = math.max(5, act_row.width - sw - 2)
  act_row:print(sx, 1, send_st(send_str))
  act_row:print_right(1, b_st(" │"))
  if opts.busy then
    block.cache.hit.stop_btn = { y = cur_y, x1 = col_x0 + sx, x2 = col_x0 + sx + sw - 1 }
  end
  cur_y = cur_y + 1

  local box_bot, meta_area = after_act:cut_top(1)
  if w >= 4 then
    box_bot:print(1, 1, b_st("╰" .. string.rep("─", w - 2) .. "╯"))
  end
  block.cache.hit.composer = { y1 = comp_y1, y2 = cur_y, x1 = col_x0 + 1, x2 = col_x0 + col.width }
  cur_y = cur_y + 1

  -- Meta footer directly beneath box (multi-colored ANSI spans)
  if meta_area.height >= 1 then
    local mrow = meta_area:row(1)
    local left_spans = {}
    local left_w = 0
    if opts.model_name and opts.model_name ~= "" then
      left_spans[#left_spans + 1] = { text = opts.model_name, style = st.model_name }
      left_w = left_w + rex.text.width(opts.model_name)
      if opts.model_thinking and opts.model_thinking ~= "" and opts.model_thinking ~= "off" then
        left_spans[#left_spans + 1] = { text = " · ", style = st.dim }
        left_spans[#left_spans + 1] = { text = opts.model_thinking, style = st.model_think }
        left_w = left_w + 3 + rex.text.width(opts.model_thinking)
      end
    else
      local ml = opts.model_label or "Choose a model"
      left_spans[#left_spans + 1] = { text = ml, style = opts.no_model and st.warn or st.dim }
      left_w = rex.text.width(ml)
    end
    ui.print_spans(mrow, 1, 1, left_spans)
    block.cache.hit.model_footer = { y = cur_y, x1 = col_x0 + 1, x2 = col_x0 + left_w + 1 }

    -- Right-aligned colored metadata (Location · Context meter · Cache Hit · Cost)
    local rspans = {}
    local rw = 0
    local loc_w = 0
    local function add_r(txt, style)
      rspans[#rspans + 1] = { text = txt, style = style }
      rw = rw + rex.text.width(txt)
    end
    if opts.location_label and opts.location_label ~= "" then
      local lstr = "🖥 " .. opts.location_label
      add_r(lstr, st.location)
      loc_w = rex.text.width(lstr)
    end
    local fig_offset = rw
    if opts.figures then
      local f = opts.figures
      local bar, bar_st = ui.meter(f.contextUsed, f.contextWindow, 5)
      local ctx_str = ui.format_tokens(f.contextUsed) .. "/" .. (f.contextWindow > 0 and ui.format_tokens(f.contextWindow) or "—")
      if rw > 0 then add_r("  ", st.plain) end
      fig_offset = rw
      add_r(bar, bar_st)
      add_r(" " .. ctx_str, st.dim)
      add_r("  ", st.plain)
      if f.cacheHitPct ~= nil then
        add_r("CH " .. tostring(f.cacheHitPct) .. "%", st.cache_hit)
      else
        add_r("CH —", st.dim)
      end
      add_r("  ", st.plain)
      add_r(ui.format_cost(f.totalCost), st.cost)
    end
    if rw > 0 then
      local rx = math.max(left_w + 3, col.width - rw + 1)
      ui.print_spans(mrow, rx, 1, rspans, col.width)
      if loc_w > 0 then
        block.cache.hit.location_footer = { y = cur_y, x1 = col_x0 + rx, x2 = col_x0 + rx + loc_w - 1 }
      end
      if opts.figures then
        block.cache.hit.figures_footer = { y = cur_y, x1 = col_x0 + rx + fig_offset, x2 = col_x0 + col.width }
      end
    end
  end
end

local function draw_chat(block, frame)
  local st = ui.styles
  local data = block.cache.session_data or {}
  local me_name = (hub.rail_data and hub.rail_data.me and hub.rail_data.me.name) or ""
  block.cache.hit = {}
  block.cache.main_list = nil

  -- Top tab strip: [Chat]  [+]                           [Enkelm]
  local top, body = frame:cut_top(2)
  local tbar = top:row(1)
  local conv_suffix = (tostring(block.state.conversation or "1") ~= "1") and (" #" .. tostring(block.state.conversation)) or ""
  local tab_lbl = "Chat" .. conv_suffix
  tbar:print(2, 1, st.tab_active(tab_lbl))
  local plus_x = 2 + rex.text.width(tab_lbl) + 2
  local term_n = #(data.terminals or {})
  tbar:print(plus_x, 1, st.plus_action("+"))
  local plus_end = plus_x + 1
  if term_n > 0 then
    local t_lbl = "  (Term:" .. tostring(term_n) .. ")"
    tbar:print(plus_x + 1, 1, st.cyan(t_lbl))
    plus_end = plus_x + 1 + rex.text.width(t_lbl)
  end
  block.cache.hit.tab_plus = { y = 1, x1 = plus_x - 1, x2 = plus_end }
  if me_name ~= "" then
    tbar:print_right(1, st.dim(me_name .. " "))
  end
  ui.hline(top:row(2), 1, st.divider)

  local no_model = (data.model == nil)
  local has_multiline = (block.cache.multiline_text ~= nil and block.cache.multiline_text ~= "")
  local comp_txt = has_multiline and "" or (block.cache.composer.text or "")
  local slash_matches = (block.cache.composing and not has_multiline) and match_slash_commands(comp_txt, block.cache.slash_dismissed) or nil
  local at_info = (block.cache.composing and not has_multiline and not slash_matches)
    and detect_at_mention(comp_txt, block.cache.mention_dismissed_at, block.cache.pending_mentions)
    or nil
  local mention_cands = at_info and build_mention_candidates(block, at_info.query) or nil
  local pop_h = slash_matches and slash_popup_height(slash_matches) or mention_popup_height(at_info, mention_cands)
  local composer_h = 6 + (no_model and 1 or 0) + (has_multiline and 1 or 0) + pop_h
  local mid, hints_row = body:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end
  local comp_area
  mid, comp_area = mid:cut_bottom(math.min(composer_h, math.max(6, mid.height - 2)))

  -- Centered rich styled transcript column
  local tcol = ui.center_column(mid, 92)
  local tcol_x0 = mid.width > 92 and math.floor((mid.width - 92) / 2) or 0
  block.cache.hit.transcript_area = {
    y1 = 3,
    y2 = 2 + mid.height,
    x1 = tcol_x0 + 1,
    x2 = tcol_x0 + tcol.width,
  }
  if block.cache.last_width ~= tcol.width then
    block.cache.last_width = tcol.width
    if data.entries or block.cache.optimistic then
      refresh_transcript(block, false)
    end
  end
  block.cache.transcript:draw(tcol)

  -- Composer Dock
  local comp_start_y = 2 + mid.height + 1
  local loc_lbl = "This device"
  if data.location and data.location.folder then
    local f = data.location.folder
    if f:find("/Pi/scratch/", 1, true) then
      loc_lbl = "This device"
    else
      local base = f:match("([^/]+)$") or ui.short_path(f)
      if #base > 18 then base = "…" .. base:sub(-17) end
      loc_lbl = base
    end
  end

  local is_chat_mode = (block.state.send_to == "people")
  local comp_placeholder
  if is_chat_mode then
    comp_placeholder = "Message the people here… (^G Pi)"
  elseif block.cache.composing then
    comp_placeholder = "Message Pi… (/command or @mention)"
  else
    comp_placeholder = "Press i to message Pi…"
  end

  draw_composer_dock(block, comp_area, {
    no_model = no_model,
    busy = (data.live and data.live.busy == true) or block.cache.optimistic ~= nil,
    model_name = data.model and data.model.model or nil,
    model_thinking = data.model and data.model.thinking or nil,
    model_label = "Choose a model",
    location_label = loc_lbl,
    figures = data.figures,
    running_term = first_running_terminal(data),
    subagent_count = #(data.subagents or {}),
    elevation_count = #(data.elevations or {}),
    presence_count = (data.presence and tonumber(data.presence.count)) or 0,
    follow_paused = block.cache.transcript.follow_tail == false,
    slash_matches = slash_matches,
    at_info = at_info,
    mention_cands = mention_cands,
    multiline_text = block.cache.multiline_text,
    chat_mode = is_chat_mode,
    placeholder = comp_placeholder,
  }, comp_start_y)

  if toast_row then
    toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast))
  end

  if block.cache.composing then
    hints_row:hints{
      { key = "↵", label = "send" },
      { key = "^E", label = "nvim" },
      { key = "^G", label = is_chat_mode and "to Pi" or "to people" },
      { key = "^P", label = "model" },
      { key = "^T", label = "term" },
      { key = "^N", label = "+ pane" },
      { key = "Esc", label = "normal" },
    }
  else
    local h = {
      { key = "i", label = "compose" },
      { key = "+", label = "pane" },
      { key = "S", label = "steps" },
      { key = "A", label = "share" },
      { key = "m", label = "model" },
      { key = "w", label = "folder" },
      { key = "v", label = "detail" },
      { key = "$", label = "figures" },
    }
    if has_earlier_entries(block, data) then
      h[#h + 1] = { key = "E", label = "earlier" }
    end
    if data.live and data.live.queued and #data.live.queued > 0 then
      h[#h + 1] = { key = "W", label = "withdraw" }
    end
    if block.cache.transcript.follow_tail == false then
      h[#h + 1] = { key = "G", label = "follow" }
    else
      h[#h + 1] = { key = "j/k", label = "scroll" }
    end
    hints_row:hints(h)
  end
end

local function draw_start(block, frame)
  local st = ui.styles
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  ui.print_spans(top:row(1), 2, 1, {
    { text = "π ", style = st.pi_brand },
    { text = "New Session", style = st.bold },
  })
  local me_name = (hub.rail_data and hub.rail_data.me and hub.rail_data.me.name) or ""
  if me_name ~= "" then top:row(1):print_right(1, st.dim(me_name .. " ")) end
  ui.hline(top:row(2), 1, st.divider)

  local mid, hints_row = body:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  local has_multiline = (block.cache.multiline_text ~= nil and block.cache.multiline_text ~= "")
  local comp_txt = has_multiline and "" or (block.cache.composer.text or "")
  local slash_matches = (block.cache.composing and not has_multiline) and match_slash_commands(comp_txt, block.cache.slash_dismissed) or nil
  local at_info = (block.cache.composing and not has_multiline and not slash_matches)
    and detect_at_mention(comp_txt, block.cache.mention_dismissed_at, block.cache.pending_mentions)
    or nil
  local mention_cands = at_info and build_mention_candidates(block, at_info.query) or nil
  local pop_h = slash_matches and slash_popup_height(slash_matches) or mention_popup_height(at_info, mention_cands)
  local col = ui.center_column(mid, 76)
  local needed_h = 12 + (has_multiline and 1 or 0) + pop_h
  local pad_top = math.max(1, math.floor((col.height - needed_h) / 2))
  local _, center = col:cut_top(pad_top)

  local heading = "What do you want to do?"
  local hpad = math.max(1, math.floor((center.width - #heading) / 2))
  center:print(math.max(1, math.floor(center.width / 2)), 1, st.pi_brand("π"))
  center:print(hpad, 3, st.bold(heading))

  local where_spans
  local where_w
  if block.cache.start_project then
    local p_txt = "[" .. block.cache.start_project.name .. "]"
    where_spans = {
      { text = "Work on ", style = st.dim },
      { text = p_txt, style = st.project },
    }
    where_w = 8 + rex.text.width(p_txt)
    if block.cache.start_folder then
      local f_txt = "[" .. ui.short_path(block.cache.start_folder) .. "]"
      where_spans[#where_spans + 1] = { text = " in ", style = st.dim }
      where_spans[#where_spans + 1] = { text = f_txt, style = st.location }
      where_w = where_w + 4 + rex.text.width(f_txt)
    end
  elseif block.cache.start_folder then
    local f_txt = "[" .. ui.short_path(block.cache.start_folder) .. "]"
    where_spans = {
      { text = "Work in ", style = st.dim },
      { text = f_txt, style = st.location },
    }
    where_w = 8 + rex.text.width(f_txt)
  else
    where_spans = { { text = "Work [without a project]", style = st.dim } }
    where_w = 24
  end
  local wpad = math.max(1, math.floor((center.width - where_w) / 2))
  ui.print_spans(center, wpad, 5, where_spans)

  local _, comp_area = center:cut_top(6)
  local comp_start_y = 2 + pad_top + 6 + 1
  local sm = block.cache.start_model
  draw_composer_dock(block, comp_area, {
    show_dock = false,
    no_model = false,
    slash_matches = slash_matches,
    at_info = at_info,
    mention_cands = mention_cands,
    multiline_text = block.cache.multiline_text,
    model_name = sm and sm.model or nil,
    model_thinking = sm and sm.thinking or nil,
    model_label = "Choose a model (^P)",
    location_label = block.cache.start_folder and ui.short_path(block.cache.start_folder) or "This device",
    placeholder = "Message Pi… (/command or @mention)",
  }, comp_start_y)

  if toast_row then
    toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast))
  end

  hints_row:hints{
    { key = "↵", label = "start session" },
    { key = "^P", label = "model" },
    { key = "^W", label = "folder" },
    { key = "^K", label = "project" },
    { key = "/", label = "commands" },
  }
end

local function draw_home(block, frame)
  local st = ui.styles
  local data = hub.rail_data or {}
  local me_name = (data.me and data.me.name) or "there"
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  ui.print_spans(top:row(1), 2, 1, {
    { text = "π ", style = st.pi_brand },
    { text = "Pi Roam  Home", style = st.bold },
  })
  top:row(1):print_right(1, st.dim(me_name .. " "))
  ui.hline(top:row(2), 1, st.divider)

  local mid, hints_row = body:cut_bottom(1)
  local col = ui.center_column(mid, 84)
  local col_x0 = mid.width > 84 and math.floor((mid.width - 84) / 2) or 0
  col:print(2, 2, st.h1("Welcome, " .. me_name))
  col:print(2, 3, st.dim("Craft anything, with anyone, anywhere — natively inside Rex."))

  col:print(2, 5, st.h3("Apps"))
  local x = 4
  local home_chips = {}
  local chip_defs = {
    { id = "start",    label = "[1] New Session", style = st.new_action },
    { id = "inbox",    label = "[2] Inbox (" .. tostring(#(data.inbox or {})) .. ")", style = #(data.inbox or {}) > 0 and st.warn_bold or st.accent },
    { id = "settings", label = "[3] Settings", style = st.thing },
    { id = "search",   label = "[4] Search", style = st.search_action },
    { id = "plugins",  label = "[5] Plugins", style = st.cyan },
  }
  for _, c in ipairs(chip_defs) do
    col:print(x, 6, c.style(c.label))
    local cw = rex.text.width(c.label)
    home_chips[#home_chips + 1] = { id = c.id, y = 2 + 6, x1 = col_x0 + x, x2 = col_x0 + x + cw - 1 }
    x = x + cw + 3
  end
  block.cache.hit.home_chips = home_chips

  col:print(2, 8, st.h3("Model Providers"))
  local y = 9
  local providers = data.models or {}
  if #providers == 0 then
    col:print(4, y, st.dim("Loading providers… (or open Global Settings)"))
    y = y + 1
  else
    for _, p in ipairs(providers) do
      local pname = p.name or p.provider or "Provider"
      col:print(4, y, st.ok("● "))
      col:print(6, y, st.plain(pname))
      col:print(6 + rex.text.width(pname) + 2, y, st.dim(tostring(#(p.models or {})) .. " models"))
      y = y + 1
    end
  end

  local root_ws = data.workspaces and data.workspaces[""]
  local things = root_ws and root_ws.things or {}
  col:print(2, y + 1, st.h3("Global Things (" .. tostring(#things) .. ")"))
  col:print(4, y + 2, st.dim("Press 3 to inspect/edit Global Things, or L in the Rail to toggle inline Things."))

  hints_row:hints{
    { key = "1", label = "new session" },
    { key = "2", label = "inbox" },
    { key = "3", label = "settings" },
    { key = "4", label = "search" },
    { key = "5", label = "plugins" },
  }
end

local function draw_settings(block, frame)
  local st = ui.styles
  local data = hub.rail_data or {}
  local ws_id = block.state.workspace or ""
  local ws = (data.workspaces and data.workspaces[ws_id]) or (data.workspaces and data.workspaces[""]) or {}
  local things = ws.things or {}
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  top:row(1):print(2, 1, st.accent("⚙ " .. (block.state.title ~= "" and block.state.title or "Global Settings")))
  top:row(1):print_right(1, st.dim(tostring(#things) .. " things "))
  ui.hline(top:row(2), 1, st.divider)

  local mid, hints_row = body:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  block.cache.settings_things = things
  if #things == 0 then
    mid:print(2, 2, st.dim("No things in this workspace."))
  else
    local items = {}
    for _, th in ipairs(things) do
      local flags = {}
      if th.fixed then flags[#flags + 1] = "fixed" end
      if th.hidden then flags[#flags + 1] = "disabled" end
      items[#items + 1] = {
        ui.kind_style(th.kind)(ui.kind_badge(th.kind)),
        th.name or "(unnamed)",
        st.dim(ui.short_kind(th.kind)),
        st.dim(table.concat(flags, " ")),
      }
    end
    block.cache.main_list = mid:list{
      items = items,
      columns = {
        { title = "Type", width = 6 },
        { title = "Thing", width = "auto" },
        { title = "Kind", width = 24 },
        { title = "State", width = 12 },
      },
      selected = block.cache.list_sel or 1,
    }
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  hints_row:hints{
    { key = "↵", label = "inspect/edit" },
    { key = "a", label = "add thing" },
    { key = "H", label = "disable/enable" },
    { key = "r", label = "rename" },
    { key = "d", label = "delete" },
  }
end

local function draw_inbox(block, frame)
  local st = ui.styles
  local reqs = (hub.rail_data and hub.rail_data.inbox) or bridge.inbox or {}
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  top:row(1):print(2, 1, (#reqs > 0 and st.warn_bold or st.ok_bold)("📥 Inbox · Waiting for me (" .. tostring(#reqs) .. ")"))
  ui.hline(top:row(2), 1, st.divider)

  local mid, hints_row = body:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  if #reqs == 0 then
    local col = ui.center_column(mid, 60)
    col:print(2, 3, st.ok_bold("✓ All caught up"))
    col:print(2, 4, st.dim("No agent requests are waiting for your response."))
  else
    local items = {}
    for _, req in ipairs(reqs) do
      local title = type(req.title) == "string" and req.title or req.type or req.request
      items[#items + 1] = { st.warn_bold("▲"), title, st.link(req.place or ""), st.dim(req.asker or "") }
    end
    block.cache.main_list = mid:list{
      items = items,
      columns = {
        { width = 2 },
        { title = "Request", width = "auto" },
        { title = "Place", width = 18 },
        { title = "From", width = 14 },
      },
      selected = block.cache.list_sel or 1,
    }
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  hints_row:hints{
    { key = "a", label = "approve" },
    { key = "x", label = "decline" },
    { key = "r", label = "reply" },
    { key = "j/k", label = "move" },
  }
end

local function draw_search(block, frame)
  local st = ui.styles
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  top:row(1):print(2, 1, st.search_action("⌕ Search Pi Roam"))
  ui.hline(top:row(2), 1, st.divider)

  local srow, rest = body:cut_top(2)
  srow:row(1):print(2, 1, st.accent("⌕ "))
  local _, sfield = srow:row(1):cut_left(3)
  sfield:field(block.cache.search_field, { focused = block.cache.composing, placeholder = "Search sessions, transcripts, and things… (Enter to search)" })
  block.cache.hit.search_input = { y = 3, x1 = 1, x2 = frame.width }
  ui.hline(srow:row(2), 1, st.divider)

  local mid, hints_row = rest:cut_bottom(1)
  local hits = block.cache.search_hits or {}
  if #hits == 0 then
    mid:print(2, 2, st.dim("Type a query and press Enter to search across all Pi Roam transcripts."))
  else
    local items = {}
    for _, h in ipairs(hits) do
      local title = (h.place and h.place.title) or h.session or "Session"
      local snip = (h.snippet or ""):gsub("%s+", " ")
      items[#items + 1] = { st.accent(title), snip, st.dim(ui.time_ago(h.messageAt)) }
    end
    block.cache.main_list = mid:list{
      items = items,
      columns = {
        { title = "Session", width = 22 },
        { title = "Match", width = "auto" },
        { title = "When", width = 6 },
      },
      selected = block.cache.list_sel or 1,
    }
  end

  hints_row:hints{
    { key = "↵", label = block.cache.composing and "search" or "open" },
    { key = "Esc/i", label = "toggle list/input" },
    { key = "j/k", label = "move" },
  }
end

local function draw_thing(block, frame)
  local st = ui.styles
  local data = block.cache.thing_data or {}
  local row = data.row or {}
  local kind = data.kind or block.state.kind or ""
  local title = row.name or block.state.title or "Thing"
  block.cache.hit = {}
  block.cache.main_list = nil

  local top, body = frame:cut_top(2)
  ui.print_spans(top:row(1), 2, 1, {
    { text = "π ", style = st.pi_brand },
    { text = title, style = st.bold },
  })
  top:row(1):print_right(1, ui.kind_style(kind)(ui.kind_badge(kind) .. " · " .. ui.short_kind(kind) .. " "))
  ui.hline(top:row(2), 1, st.divider)

  local mid, hints_row = body:cut_bottom(1)
  local toast_row
  if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

  if (is_switch_kind(kind) or is_defaults_kind(kind)) and #(block.cache.switch_rows or {}) > 0 then
    local items = {}
    for _, r in ipairs(block.cache.switch_rows) do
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
      items[#items + 1] = {
        check,
        st.bold(r.label),
        (r.mode == "defaults_model" and st.model_name or r.mode == "defaults_location" and st.location or st.dim)(r.desc),
      }
    end
    block.cache.main_list = mid:list{
      items = items,
      columns = { { title = "State", width = 6 }, { title = "Setting", width = 18 }, { title = "Value", width = "auto" } },
      selected = block.cache.list_sel or 1,
    }
  else
    mid:text_view(block.cache.tv)
  end

  if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
  if is_switch_kind(kind) or is_defaults_kind(kind) then
    hints_row:hints{ { key = "Space/↵", label = is_defaults_kind(kind) and "edit/toggle" or "toggle" }, { key = "j/k", label = "move" }, { key = "H", label = "hide" }, { key = "y", label = "copy" } }
  elseif kind == "pi.markdown-documents.document" or kind == "pi.prompt.instructions" then
    hints_row:hints{ { key = "E", label = "nvim" }, { key = "a", label = "append" }, { key = "e", label = "edit" }, { key = "j/k", label = "scroll" }, { key = "y", label = "copy" } }
  else
    hints_row:hints{ { key = "j/k", label = "scroll" }, { key = "H", label = "hide" }, { key = "y", label = "copy" } }
  end
end

local function toggle_thing_switch_at(block, idx)
  local data = block.cache.thing_data or {}
  local kind = data.kind or block.state.kind or ""
  local ws = (data.row and data.row.from) or block.state.workspace or ""
  local item = (block.cache.switch_rows or {})[idx]
  if not item then return end
  if item.mode == "defaults_shared" then
    local next_val = not (item.enabled == true)
    bridge.request("set_defaults", {
      workspace = ws,
      thing = block.state.thing,
      fields = { shared = next_val },
    }, function(ok, err)
      set_toast(block, ok and ("Shared → " .. tostring(next_val)) or tostring(err), not ok)
    end)
    return
  elseif item.mode == "defaults_model" then
    open_native_modal(block, "model", nil, {
      target = "defaults",
      workspace = ws,
      thing = block.state.thing,
      current_model = item.raw,
      models = data.models,
    }, "Default Model")
    return
  elseif item.mode == "defaults_location" then
    open_native_modal(block, "location", nil, {
      target = "defaults",
      workspace = ws,
      thing = block.state.thing,
      current_location = item.raw,
    }, "Default Working Folder")
    return
  end
  if item.mode == "bool_switch" then
    bridge.request("thing_set", { workspace = ws, thing = block.state.thing, kind = kind, patch = { [item.key] = not item.enabled } }, function(ok, err)
      set_toast(block, ok and (item.key .. " toggled") or tostring(err), not ok)
    end)
  elseif item.mode == "coding_tool" then
    local stt = data.content and data.content.state or {}
    local dis = {}
    for _, t in ipairs(stt.disabled or {}) do dis[t] = true end
    if item.enabled then dis[item.key] = true else dis[item.key] = nil end
    local arr = rex.json.array()
    for _, t in ipairs(CODING_TOOLS) do if dis[t] then arr[#arr + 1] = t end end
    bridge.request("thing_set", { workspace = ws, thing = block.state.thing, kind = kind, patch = { disabled = arr } }, function(ok, err)
      set_toast(block, ok and (item.key .. " updated") or tostring(err), not ok)
    end)
  end
end

local function in_rect(x, y, r)
  if not r then return false end
  if r.y then return y == r.y and x >= r.x1 and x <= r.x2 end
  return y >= r.y1 and y <= r.y2 and x >= r.x1 and x <= r.x2
end

local function move_slash_sel(block, delta)
  local matches = match_slash_commands(block.cache.composer.text or "", block.cache.slash_dismissed)
  if not matches or #matches == 0 then return false end
  local cur = block.cache.slash_sel or 1
  local nxt = cur + delta
  if nxt < 1 then nxt = #matches
  elseif nxt > #matches then nxt = 1 end
  block.cache.slash_sel = nxt
  block:redraw()
  return true
end

local function move_mention_sel(block, delta)
  local txt = block.cache.composer.text or ""
  local at_info = detect_at_mention(txt, block.cache.mention_dismissed_at, block.cache.pending_mentions)
  if not at_info then return false end
  local cands = block.cache.mention_cands or build_mention_candidates(block, at_info.query)
  if not cands or #cands == 0 then return false end
  local cur = block.cache.mention_sel or 1
  local nxt = cur + delta
  if nxt < 1 then nxt = #cands
  elseif nxt > #cands then nxt = 1 end
  block.cache.mention_sel = nxt
  block:redraw()
  return true
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.main",
    title = "Pi Roam Workspace",
    description = "1:1 Pi Roam main workspace (Chat, Start, Home, Settings, Inbox, Search, and Thing Editor).",
    options = {
      type = "object",
      properties = {
        mode = { type = "string", description = "start, chat, home, settings, inbox, search, or thing." },
        session = { type = "string" },
        conversation = { type = "string" },
        workspace = { type = "string" },
        thing = { type = "string" },
        kind = { type = "string" },
        title = { type = "string" },
      },
    },
    create = function(block)
      block.state.detail_level = block.state.detail_level or 2
      block.state.when_busy = block.state.when_busy or "steer"
      block.cache.composer = rex.tui.field()
      block.cache.search_field = rex.tui.field()
      block.cache.tv = rex.tui.text_view()
      block.cache.tv.wrap = true
      block.cache.transcript = transcript.new({ follow_tail = true })

      hub.register_main(block, function(target)
        navigate_to(block, target)
      end, {
        get_session_data = function() return block.cache.session_data end,
        get_entries = function() return combined_entries(block, block.cache.session_data) end,
        get_state = function()
          return {
            mode = block.state.mode,
            session = block.state.session,
            conversation = block.state.conversation,
            title = block.state.title,
            start_model = block.cache.start_model,
            start_thinking = block.cache.start_thinking,
            start_folder = block.cache.start_folder,
            start_machine = block.cache.start_machine,
          }
        end,
        apply_model = function(choice) apply_model_choice(block, choice) end,
        apply_location = function(loc) apply_location_choice(block, loc) end,
        set_start_project = function(proj)
          block.cache.start_project = proj
          block:redraw()
        end,
        execute_add_pane = function(item) execute_add_pane(block, item) end,
        switch_conversation = function(conv_key, name, open_split)
          if open_split then
            ui.open_split(block.id, "com.enkelm.piroam.main", name or "Subagent", {
              mode = "chat",
              session = block.state.session,
              conversation = tostring(conv_key),
              title = name or block.state.title,
            }, { direction = "horizontal", side = "after", ratio = 0.5 })
          else
            navigate_to(block, {
              mode = "chat",
              session = block.state.session,
              conversation = tostring(conv_key),
              title = block.state.title,
            })
          end
        end,
        set_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
      })

      bridge.on_status("main:" .. block.id, function() block:redraw() end)

      local initial = {
        mode = block.state.mode or (block.options and block.options.mode) or "start",
        session = block.state.session or (block.options and block.options.session) or "",
        conversation = block.state.conversation or (block.options and block.options.conversation) or "1",
        workspace = block.state.workspace or (block.options and block.options.workspace) or "",
        thing = block.state.thing or (block.options and block.options.thing) or "",
        kind = block.state.kind or (block.options and block.options.kind) or "",
        title = block.state.title or (block.options and block.options.title) or "",
      }
      navigate_to(block, initial)
    end,
    close = function(block)
      save_current_draft(block)
      clear_active_sub(block)
      hub.unregister_main(block.id)
      bridge.off_status("main:" .. block.id)
    end,
    on = {
      paste = function(block, ev)
        local txt = type(ev) == "table" and (ev.text or ev.data) or (type(ev) == "string" and ev or "")
        if txt == "" then return end
        local mode = block.state.mode or "start"
        if mode == "search" then
          local clean = txt:gsub("[\r\n]+", " ")
          block.cache.composing = true
          pcall(function() block.cache.search_field:insert(clean) end)
          block:redraw()
          return
        end
        if mode == "chat" or mode == "start" then
          block.cache.composing = true
          pcall(function() block.cache.composer:insert(txt) end)
          block.cache.slash_dismissed = false
          block.cache.slash_sel = 1
          block:redraw()
        end
      end,
      mouse = function(block, ev)
        if not ev then return end
        local kind = ev.kind or ev.action or ev.type or ""
        local btn = ev.button
        local mode = block.state.mode or "start"

        -- Mouse wheel scrolling in Chat transcript
        if mode == "chat" and (kind == "scroll" or btn == "wheel_up" or btn == "wheel_down") then
          local delta = tonumber(ev.delta) or (btn == "wheel_up" and -3 or (btn == "wheel_down" and 3 or 0))
          if delta ~= 0 then
            block.cache.transcript:scroll_by(delta)
            block:redraw()
          end
          return
        end

        if kind ~= "press" or (btn ~= nil and btn ~= "left") then return end

        local x = tonumber(ev.x) or 0
        local y = tonumber(ev.y) or 0
        local hit = block.cache.hit or {}

        -- Click on interactive `/commands` popup row executes immediately
        if (mode == "chat" or mode == "start") and block.cache.slash_list then
          local ok, idx = pcall(function() return block.cache.slash_list:at(x, y) end)
          if ok and type(idx) == "number" and idx >= 1 then
            local matches = block.cache.slash_matches or {}
            local chosen = matches[idx]
            if chosen then
              block.cache.slash_sel = idx
              run_slash_command(block, chosen.cmd)
              return
            end
          end
        end

        -- Click on interactive `@mentions` popup row inserts mention immediately
        if (mode == "chat" or mode == "start") and block.cache.mention_list then
          local ok, idx = pcall(function() return block.cache.mention_list:at(x, y) end)
          if ok and type(idx) == "number" and idx >= 1 then
            local cands = block.cache.mention_cands or {}
            local chosen = cands[idx]
            if chosen and block.cache.mention_at_info then
              accept_mention_candidate(block, chosen, block.cache.mention_at_info)
              return
            end
          end
        end

        -- Chat top tab bar '+' button -> native floating Add Pane window
        if mode == "chat" and in_rect(x, y, hit.tab_plus) then
          open_native_modal(block, "add_pane")
          return
        end

        -- Chat & Start interactive dock / warning / composer / footer regions
        if mode == "chat" or mode == "start" then
          if in_rect(x, y, hit.running_term) and mode == "chat" then
            execute_add_pane(block, { id = "attach_term", terminal = hit.running_term.terminal })
            return
          end
          if (in_rect(x, y, hit.elevations) or in_rect(x, y, hit.share)) and mode == "chat" then
            open_native_modal(block, "share")
            return
          end
          if in_rect(x, y, hit.stop_btn) and mode == "chat" then
            bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
              set_toast(block, ok and "Stopped" or tostring(err), not ok)
            end)
            return
          end
          if in_rect(x, y, hit.warn_model) or in_rect(x, y, hit.model_footer) then
            open_native_modal(block, "model")
            return
          end
          if in_rect(x, y, hit.location_footer) then
            open_native_modal(block, "location")
            return
          end
          if in_rect(x, y, hit.figures_footer) and mode == "chat" then
            open_native_modal(block, "figures")
            return
          end
          if in_rect(x, y, hit.follow) and mode == "chat" then
            block.cache.transcript:scroll_bottom()
            block:redraw()
            return
          end
          if in_rect(x, y, hit.subagents) and mode == "chat" then
            open_native_modal(block, "subagents")
            return
          end
          if in_rect(x, y, hit.detail) and mode == "chat" then
            block.state.detail_level = ((block.state.detail_level or 2) % 4) + 1
            refresh_transcript(block, false)
            set_toast(block, "Detail level: " .. DETAIL_NAMES[block.state.detail_level])
            return
          end
          if in_rect(x, y, hit.composer) then
            block.cache.composing = true
            block:redraw()
            return
          end
          if mode == "chat" and in_rect(x, y, hit.transcript_area) then
            local rel_y = y - hit.transcript_area.y1 + 1
            local thit = block.cache.transcript:hit_at(rel_y)
            if thit then
              if thit.kind == "steps" then
                open_native_modal(block, "steps", nil, { initial_sel = thit.step_idx })
                return
              elseif thit.kind == "compaction" then
                open_native_modal(block, "text_popup", nil, {
                  title = "Context Compaction Summary",
                  body = thit.text or "",
                }, "Context Compaction Summary")
                return
              elseif thit.kind == "file" and thit.path then
                local base = thit.path:match("([^/]+)$") or thit.path
                local _, ferr = ui.open_split(block.id, "com.superlogical.viewer.file", base, {
                  path = thit.path,
                }, { direction = "horizontal", side = "after", ratio = 0.55 })
                if ferr then set_toast(block, tostring(ferr), true) end
                return
              end
            end
          end
        end

        -- Home view chip clicks
        if mode == "home" then
          for _, c in ipairs(hit.home_chips or {}) do
            if in_rect(x, y, c) then
              if c.id == "start" then navigate_to(block, { mode = "start" })
              elseif c.id == "inbox" then open_native_modal(block, "inbox", { mode = "inbox", title = "Inbox" })
              elseif c.id == "settings" then navigate_to(block, { mode = "settings", workspace = "", title = "Global Settings" })
              elseif c.id == "search" then open_native_modal(block, "search", { mode = "search", title = "Search" })
              elseif c.id == "plugins" then open_native_modal(block, "plugins") end
              return
            end
          end
          return
        end

        -- Search input click
        if mode == "search" and in_rect(x, y, hit.search_input) then
          block.cache.composing = true
          block:redraw()
          return
        end

        -- List-backed views (Settings, Inbox, Search, Switch Thing)
        if block.cache.main_list then
          local ok, idx = pcall(function() return block.cache.main_list:at(x, y) end)
          if ok and type(idx) == "number" and idx >= 1 then
            block.cache.list_sel = idx
            if mode == "settings" then
              local th = (block.cache.settings_things or {})[idx]
              if th then
                navigate_to(block, { mode = "thing", workspace = block.state.workspace or "", thing = th.thing, kind = th.kind, title = th.name })
              end
            elseif mode == "search" then
              local h = (block.cache.search_hits or {})[idx]
              if h then
                navigate_to(block, { mode = "chat", session = h.session, conversation = tostring(h.conversation or "1"), title = h.place and h.place.title or "Session" })
              end
            elseif mode == "thing" then
              toggle_thing_switch_at(block, idx)
            else
              block:redraw()
            end
          end
        end
      end,
    },
    keys = {
      ["ctrl+p"] = function(block)
        local m = block.state.mode or "start"
        if m == "chat" or m == "start" then open_native_modal(block, "model") end
      end,
      ["ctrl+n"] = function(block)
        if block.state.mode == "chat" then open_native_modal(block, "add_pane") end
      end,
      ["ctrl+t"] = function(block)
        if block.state.mode == "chat" then open_or_attach_terminal(block) end
      end,
      ["ctrl+e"] = function(block)
        local m = block.state.mode or "start"
        if m == "chat" or m == "start" then open_compose_in_nvim(block) end
      end,
      ["ctrl+g"] = function(block)
        if block.state.mode == "chat" then toggle_chat_mode(block) end
      end,
      ["ctrl+c"] = function(block)
        if block.state.mode == "chat" then
          bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
            set_toast(block, ok and "Stopped" or tostring(err), not ok)
          end)
        end
      end,
      ["ctrl+f"] = function(block)
        if block.state.mode == "chat" then
          block.state.when_busy = block.state.when_busy == "steer" and "followUp" or "steer"
          set_toast(block, "When busy: " .. block.state.when_busy)
        end
      end,
      ["ctrl+w"] = function(block)
        local m = block.state.mode or "start"
        if m == "chat" or m == "start" then
          open_native_modal(block, "location")
        end
      end,
      ["ctrl+j"] = function(block)
        local m = block.state.mode or "start"
        if (m == "chat" or m == "start") and block.cache.composing then
          if not move_slash_sel(block, 1) then
            move_mention_sel(block, 1)
          end
        end
      end,
      ["ctrl+k"] = function(block)
        local m = block.state.mode or "start"
        if (m == "chat" or m == "start") and block.cache.composing then
          if move_slash_sel(block, -1) then return end
          if move_mention_sel(block, -1) then return end
        end
        if m == "start" then
          local root = hub.rail_data and hub.rail_data.workspaces and hub.rail_data.workspaces[""]
          local projs = {}
          for _, c in ipairs(root and root.children or {}) do
            if not c.leaf and c.kind ~= "pi.sessions.session" then projs[#projs + 1] = c end
          end
          if #projs == 0 then
            set_toast(block, "No projects yet (press P in Rail to create one)")
          else
            local cur = block.cache.start_project
            local idx = 1
            if cur then
              for i, p in ipairs(projs) do
                if p.workspace == cur.workspace then idx = i + 1 break end
              end
            end
            block.cache.start_project = projs[idx]
            block:redraw()
          end
        end
      end,
    },
    key = function(block, ev)
      local k, ch = ui.key_match(ev)
      local mode = block.state.mode or "start"

      -- Global ctrl shortcuts inside Chat & Start (handles both ev.key == "ctrl+x" and ev.ctrl)
      if mode == "chat" or mode == "start" then
        if k == "ctrl+p" or (ev and ev.ctrl and k == "p") then open_native_modal(block, "model") return end
        if (k == "ctrl+n" or (ev and ev.ctrl and k == "n")) and mode == "chat" then open_native_modal(block, "add_pane") return end
        if (k == "ctrl+t" or (ev and ev.ctrl and k == "t")) and mode == "chat" then open_or_attach_terminal(block) return end
        if k == "ctrl+e" or (ev and ev.ctrl and k == "e") then open_compose_in_nvim(block) return end
        if (k == "ctrl+g" or (ev and ev.ctrl and k == "g")) and mode == "chat" then toggle_chat_mode(block) return end
        if (k == "ctrl+c" or (ev and ev.ctrl and k == "c")) and mode == "chat" then
          bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
            set_toast(block, ok and "Stopped" or tostring(err), not ok)
          end)
          return
        end
        if (k == "ctrl+f" or (ev and ev.ctrl and k == "f")) and mode == "chat" then
          block.state.when_busy = block.state.when_busy == "steer" and "followUp" or "steer"
          set_toast(block, "When busy: " .. block.state.when_busy)
          return
        end
        if (k == "ctrl+w" or (ev and ev.ctrl and k == "w")) then
          open_native_modal(block, "location")
          return
        end
        if (k == "ctrl+j" or (ev and ev.ctrl and k == "j")) and block.cache.composing then
          if move_slash_sel(block, 1) or move_mention_sel(block, 1) then return end
        end
        if (k == "ctrl+k" or (ev and ev.ctrl and k == "k")) then
          if block.cache.composing and (move_slash_sel(block, -1) or move_mention_sel(block, -1)) then return end
          if mode == "start" then
            local root = hub.rail_data and hub.rail_data.workspaces and hub.rail_data.workspaces[""]
            local projs = {}
            for _, c in ipairs(root and root.children or {}) do
              if not c.leaf and c.kind ~= "pi.sessions.session" then projs[#projs + 1] = c end
            end
            if #projs == 0 then
              set_toast(block, "No projects yet (press P in Rail to create one)")
            else
              local cur = block.cache.start_project
              local idx = 1
              if cur then
                for i, p in ipairs(projs) do
                  if p.workspace == cur.workspace then idx = i + 1 break end
                end
              end
              block.cache.start_project = projs[idx]
              block:redraw()
            end
            return
          end
        end
      end

      -- Compose input routing for Chat & Start (with interactive /commands, @mentions, multiline, & history)
      if (mode == "chat" or mode == "start") and block.cache.composing then
        local has_multiline = (block.cache.multiline_text ~= nil and block.cache.multiline_text ~= "")
        local txt = has_multiline and "" or (block.cache.composer.text or "")
        local slash_matches = (not has_multiline) and match_slash_commands(txt, block.cache.slash_dismissed) or nil
        local at_info = (not has_multiline and not slash_matches)
          and detect_at_mention(txt, block.cache.mention_dismissed_at, block.cache.pending_mentions)
          or nil
        local mention_cands = at_info and (block.cache.mention_cands or build_mention_candidates(block, at_info.query)) or nil

        if ui.is_esc(ev) then
          if has_multiline then
            block.cache.multiline_text = nil
            block.cache.hist_idx = nil
            block.cache.hist_saved = nil
            ui.stop_nvim_compose(block)
            set_toast(block, "Cleared multiline draft")
            return
          end
          if slash_matches then
            block.cache.slash_dismissed = true
            block:redraw()
            return
          end
          if at_info then
            block.cache.mention_dismissed_at = at_info.start_pos
            block:redraw()
            return
          end
          if mode == "chat" and txt == "" and block.cache.session_data and block.cache.session_data.live and block.cache.session_data.live.busy then
            bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") })
            set_toast(block, "Stopped")
            return
          end
          block.cache.composing = false
          block:redraw()
          return
        elseif slash_matches and #slash_matches > 0 and k == "down" then
          move_slash_sel(block, 1)
          return
        elseif slash_matches and #slash_matches > 0 and k == "up" then
          move_slash_sel(block, -1)
          return
        elseif at_info and mention_cands and #mention_cands > 0 and k == "down" then
          move_mention_sel(block, 1)
          return
        elseif at_info and mention_cands and #mention_cands > 0 and k == "up" then
          move_mention_sel(block, -1)
          return
        elseif not slash_matches and not at_info and k == "up" and ((txt == "" and not has_multiline) or block.cache.hist_idx ~= nil) then
          if cycle_prompt_history(block, -1) then return end
        elseif not slash_matches and not at_info and k == "down" and block.cache.hist_idx ~= nil then
          if cycle_prompt_history(block, 1) then return end
        elseif k == "tab" then
          if slash_matches and #slash_matches > 0 then
            local chosen = slash_matches[block.cache.slash_sel or 1] or slash_matches[1]
            if chosen then
              block.cache.composer.text = chosen.cmd .. (chosen.takes_args and " " or "")
              block.cache.slash_sel = 1
              block:redraw()
              return
            end
          elseif at_info and mention_cands and #mention_cands > 0 then
            local chosen = mention_cands[block.cache.mention_sel or 1] or mention_cands[1]
            if chosen then
              accept_mention_candidate(block, chosen, at_info)
              return
            end
          end
        elseif k == "enter" then
          if at_info and mention_cands and #mention_cands > 0 then
            local chosen = mention_cands[block.cache.mention_sel or 1] or mention_cands[1]
            if chosen then
              accept_mention_candidate(block, chosen, at_info)
              return
            end
          end
          submit_chat_or_start(block)
          return
        elseif has_multiline then
          -- Multiline draft active: Enter sends, ^E edits in Neovim, Esc clears
          return
        else
          local prev_txt = txt
          block.cache.composer:key(ev)
          local next_txt = block.cache.composer.text or ""
          if next_txt ~= prev_txt then
            block.cache.hist_idx = nil
            block.cache.hist_saved = nil
            block.cache.slash_dismissed = false
            block.cache.slash_sel = 1
            local next_at = detect_at_mention(next_txt, nil, block.cache.pending_mentions)
            if next_at then
              if block.cache.mention_dismissed_at and block.cache.mention_dismissed_at ~= next_at.start_pos then
                block.cache.mention_dismissed_at = nil
              end
              if not block.cache.mention_dismissed_at then
                block.cache.mention_sel = 1
                schedule_mention_files_search(block, next_at.query)
              end
            else
              block.cache.mention_dismissed_at = nil
              block.cache.mention_files = nil
              block.cache.mention_searching = false
              block.cache.mention_search_gen = (block.cache.mention_search_gen or 0) + 1
            end
          end
          block:redraw()
          return
        end
      end

      -- Normal mode per face
      if mode == "chat" then
        if ch == "i" or k == "enter" then
          block.cache.composing = true
          block:redraw()
        elseif ch == "+" then
          open_native_modal(block, "add_pane")
        elseif ch == "m" then
          open_native_modal(block, "model")
        elseif ch == "S" then
          open_native_modal(block, "steps")
        elseif ch == "A" then
          open_native_modal(block, "share")
        elseif ch == "$" then
          open_native_modal(block, "figures")
        elseif ch == "s" then
          open_native_modal(block, "search", { mode = "search", title = "Search" })
        elseif ch == "I" then
          open_native_modal(block, "inbox", { mode = "inbox", title = "Inbox" })
        elseif ch == "B" then
          local data = block.cache.session_data or {}
          local total = #(data.conversations or {}) + #(data.subagents or {})
          if total <= 1 then
            set_toast(block, "No subagents in this session yet")
          else
            open_native_modal(block, "subagents")
          end
        elseif ch == "Q" then
          local entries = combined_entries(block, block.cache.session_data)
          local last_txt = nil
          for idx = #entries, 1, -1 do
            local e = entries[idx]
            if e and e.role == "assistant" and e.text and e.text ~= "" then
              last_txt = e.text
              break
            end
          end
          if not last_txt then
            set_toast(block, "No assistant answer to quote")
          else
            local excerpt = last_txt:gsub("%s+", " "):sub(1, 220)
            if #last_txt > 220 then excerpt = excerpt .. "…" end
            block.cache.composing = true
            pcall(function() block.cache.composer:insert("> " .. excerpt .. " ") end)
            block:redraw()
          end
        elseif ch == "W" then
          local queued = block.cache.session_data and block.cache.session_data.live and block.cache.session_data.live.queued or {}
          local newest = queued[#queued]
          if not newest then
            set_toast(block, "No queued message to withdraw")
          else
            bridge.request("chat_withdraw", {
              session = block.state.session,
              conversation = tostring(block.state.conversation or "1"),
              item = newest.id,
            }, function(ok, res)
              if ok and res == "withdrawn" then
                block.cache.composing = true
                if newest.text and newest.text ~= "" then
                  pcall(function() block.cache.composer:insert(newest.text) end)
                end
                set_toast(block, "Withdrew queued message into composer")
              else
                set_toast(block, ok and "Message already sent" or ("Withdraw failed: " .. tostring(res)), not ok)
              end
            end)
          end
        elseif ch == "E" then
          load_earlier_messages(block)
        elseif ch == "w" then
          open_native_modal(block, "location")
        elseif ch == "v" then
          block.state.detail_level = ((block.state.detail_level or 2) % 4) + 1
          refresh_transcript(block, false)
          set_toast(block, "Detail level: " .. DETAIL_NAMES[block.state.detail_level])
        elseif ch == "x" then
          bridge.request("chat_abort", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
            set_toast(block, ok and "Stopped" or tostring(err), not ok)
          end)
        elseif ch == "c" then
          bridge.request("chat_compact", { session = block.state.session, conversation = tostring(block.state.conversation or "1") }, function(ok, err)
            set_toast(block, ok and "Compacting…" or tostring(err), not ok)
          end)
        elseif k == "tab" then
          local convs = block.cache.session_data and block.cache.session_data.conversations or {}
          if #convs > 1 then
            local idx = 1
            for i, c in ipairs(convs) do
              if tostring(c.conversation) == tostring(block.state.conversation) then idx = i break end
            end
            local nxt = convs[(idx % #convs) + 1]
            navigate_to(block, { mode = "chat", session = block.state.session, conversation = tostring(nxt.conversation), title = block.state.title })
          end
        elseif ch == "y" then
          block:copy(block.cache.transcript:plain_text())
          set_toast(block, "Copied transcript")
        else
          if block.cache.transcript:handle_key(ev) then
            block:redraw()
          end
        end
        return
      end

      if mode == "start" then
        if ch == "i" or k == "enter" then
          block.cache.composing = true
          block:redraw()
        elseif ch == "m" then
          open_native_modal(block, "model")
        elseif ch == "s" then
          open_native_modal(block, "search", { mode = "search", title = "Search" })
        elseif ch == "I" then
          open_native_modal(block, "inbox", { mode = "inbox", title = "Inbox" })
        end
        return
      end

      if mode == "home" then
        if ch == "1" then navigate_to(block, { mode = "start" })
        elseif ch == "2" then open_native_modal(block, "inbox", { mode = "inbox", title = "Inbox" })
        elseif ch == "3" then navigate_to(block, { mode = "settings", workspace = "", title = "Global Settings" })
        elseif ch == "4" then open_native_modal(block, "search", { mode = "search", title = "Search" })
        elseif ch == "5" then open_native_modal(block, "plugins") end
        return
      end

      if mode == "settings" then
        local things = block.cache.settings_things or {}
        if ch == "j" or k == "down" then
          block.cache.list_sel = math.min(#things, (block.cache.list_sel or 1) + 1)
          block:redraw()
        elseif ch == "k" or k == "up" then
          block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1)
          block:redraw()
        elseif k == "enter" and things[block.cache.list_sel or 1] then
          local th = things[block.cache.list_sel or 1]
          navigate_to(block, { mode = "thing", workspace = block.state.workspace or "", thing = th.thing, kind = th.kind, title = th.name })
        elseif ch == "H" and things[block.cache.list_sel or 1] then
          local th = things[block.cache.list_sel or 1]
          bridge.request("hide_thing", { workspace = block.state.workspace or "", thing = th.thing, hidden = not th.hidden }, function(ok, err)
            set_toast(block, ok and (th.hidden and "Enabled here" or "Disabled here") or tostring(err), not ok)
          end)
        elseif ch == "a" then
          local kind_in = block:input{ title = "New Thing kind (doc | instructions | full kind)", value = "doc" }
          if kind_in and kind_in ~= "" then
            local kind, input = kind_in, {}
            if kind_in == "doc" then kind, input = "pi.markdown-documents.document", { markdown = "# New Document\n\n" }
            elseif kind_in == "instructions" then kind, input = "pi.prompt.instructions", { text = "" } end
            local name = block:input{ title = "Name" }
            if name and name ~= "" then
              bridge.request("make_thing", { workspace = block.state.workspace or "", kind = kind, name = name, input = input }, function(ok, res)
                set_toast(block, ok and ("Created " .. name) or tostring(res), not ok)
              end)
            end
          end
        end
        return
      end

      if mode == "inbox" then
        local reqs = (hub.rail_data and hub.rail_data.inbox) or bridge.inbox or {}
        local req = reqs[block.cache.list_sel or 1]
        if ch == "j" or k == "down" then block.cache.list_sel = math.min(#reqs, (block.cache.list_sel or 1) + 1); block:redraw()
        elseif ch == "k" or k == "up" then block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1); block:redraw()
        elseif req and ch == "a" then
          bridge.request("request_answer", { request = req.request, answer = true }, function(ok, err) set_toast(block, ok and "Approved" or tostring(err), not ok) end)
        elseif req and ch == "x" then
          bridge.request("request_answer", { request = req.request, answer = false }, function(ok, err) set_toast(block, ok and "Declined" or tostring(err), not ok) end)
        elseif req and ch == "r" then
          local txt = block:input{ title = "Reply to request" }
          if txt ~= nil then
            bridge.request("request_answer", { request = req.request, answer = txt }, function(ok, err) set_toast(block, ok and "Replied" or tostring(err), not ok) end)
          end
        end
        return
      end

      if mode == "search" then
        if block.cache.composing then
          if ui.is_esc(ev) then
            block.cache.composing = false
            block:redraw()
          elseif k == "enter" then
            local q = block.cache.search_field.text or ""
            if q ~= "" then
              bridge.request("search_sessions", { query = q, limit = 30 }, function(ok, res)
                if ok and res and res.hits then
                  block.cache.search_hits = res.hits
                  block.cache.list_sel = 1
                  block.cache.composing = false
                else
                  set_toast(block, "Search failed: " .. tostring(res), true)
                end
                block:redraw()
              end)
            end
          else
            block.cache.search_field:key(ev)
            block:redraw()
          end
        else
          local hits = block.cache.search_hits or {}
          if ch == "i" or ch == "/" then block.cache.composing = true; block:redraw()
          elseif ch == "j" or k == "down" then block.cache.list_sel = math.min(#hits, (block.cache.list_sel or 1) + 1); block:redraw()
          elseif ch == "k" or k == "up" then block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1); block:redraw()
          elseif k == "enter" and hits[block.cache.list_sel or 1] then
            local h = hits[block.cache.list_sel or 1]
            navigate_to(block, { mode = "chat", session = h.session, conversation = tostring(h.conversation or "1"), title = h.place and h.place.title or "Session" })
          end
        end
        return
      end

      if mode == "thing" then
        local data = block.cache.thing_data or {}
        local kind = data.kind or block.state.kind or ""
        local ws = (data.row and data.row.from) or block.state.workspace or ""
        if is_switch_kind(kind) or is_defaults_kind(kind) then
          local rows = block.cache.switch_rows or {}
          if ch == "j" or k == "down" then block.cache.list_sel = math.min(#rows, (block.cache.list_sel or 1) + 1); block:redraw(); return
          elseif ch == "k" or k == "up" then block.cache.list_sel = math.max(1, (block.cache.list_sel or 1) - 1); block:redraw(); return
          elseif k == "space" or ch == " " or k == "enter" then
            toggle_thing_switch_at(block, block.cache.list_sel or 1)
            return
          end
        end
        if (kind == "pi.markdown-documents.document" or kind == "pi.prompt.instructions") and ch == "E" then
          local cur = kind == "pi.markdown-documents.document"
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
        if (kind == "pi.markdown-documents.document" or kind == "pi.prompt.instructions") and (ch == "a" or ch == "e") then
          local append = (ch == "a")
          local cur = kind == "pi.markdown-documents.document"
            and (data.content and data.content.markdown or "")
            or (data.content and data.content.state and data.content.state.text or "")
          local txt = block:input{ title = append and "Append text" or "Replace text", value = append and "" or cur }
          if txt ~= nil then
            local nxt = append and (cur ~= "" and (cur .. "\n" .. txt) or txt) or txt
            if kind == "pi.markdown-documents.document" then
              bridge.request("doc_write", { workspace = ws, thing = block.state.thing, markdown = nxt }, function(ok, err) set_toast(block, ok and "Saved" or tostring(err), not ok) end)
            else
              bridge.request("instructions_set", { workspace = ws, thing = block.state.thing, text = nxt }, function(ok, err) set_toast(block, ok and "Saved" or tostring(err), not ok) end)
            end
          end
          return
        end
        if ch == "y" then block:copy(block.cache.tv.text or ""); set_toast(block, "Copied")
        elseif ch == "H" then
          local hid = data.row and data.row.hidden == true
          bridge.request("hide_thing", { workspace = block.state.workspace or "", thing = block.state.thing, hidden = not hid }, function(ok, err)
            set_toast(block, ok and (hid and "Enabled" or "Disabled") or tostring(err), not ok)
          end)
        else
          block.cache.tv:key(ev)
          block:redraw()
        end
      end
    end,
    draw = function(block, frame)
      local mode = block.state.mode or "start"
      if mode == "chat" then draw_chat(block, frame)
      elseif mode == "start" then draw_start(block, frame)
      elseif mode == "home" then draw_home(block, frame)
      elseif mode == "settings" then draw_settings(block, frame)
      elseif mode == "inbox" then draw_inbox(block, frame)
      elseif mode == "search" then draw_search(block, frame)
      elseif mode == "thing" then draw_thing(block, frame)
      else draw_start(block, frame) end
    end,
  }
end

return M
