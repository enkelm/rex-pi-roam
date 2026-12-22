-- Panel modals for `com.enkelm.piroam.modal`:
--   search | steps | figures | subagents | inbox | plugins | share | text_popup

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local transcript = require("rex-pi-roam.lib.transcript")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local function plugin_state_pill(entry)
  local st = ui.styles
  local sk = entry and entry.state and entry.state.kind or "off"
  if sk == "loaded" then return "loaded", st.ok
  elseif sk == "off" then return "off", st.dim
  elseif sk == "failed" then return "failed", st.err_bold
  elseif sk == "refused" then return "refused", st.err_bold
  elseif sk == "refused_running" then return "refused*", st.err_bold
  elseif sk == "changed" then return "changed", st.warn_bold
  elseif sk == "needs_install" then return "install", st.warn_bold
  elseif sk == "on_pending" then return "on…", st.warn_bold
  elseif sk == "off_pending" then return "off…", st.warn_bold
  elseif sk == "shadowed" then return "shadowed", st.dim
  end
  return tostring(sk), st.dim
end

local function build_plugins_rows(block)
  local data = block.cache.plugins_data or {}
  local raw = data.plugins or {}
  local q = (block.cache.search_field and block.cache.search_field.text or ""):lower():match("^%s*(.-)%s*$")

  local function matches(entry)
    if q == "" then return true end
    local m = entry.manifest or {}
    local hay = (tostring(m.title or "") .. " " .. tostring(m.name or "") .. " " .. tostring(entry.plugin or "") .. " " .. tostring(m.description or "") .. " " .. tostring(entry.origin or "")):lower()
    for tok in q:gmatch("%S+") do
      if not hay:find(tok, 1, true) then return false end
    end
    return true
  end

  local yours, earendil = {}, {}
  for _, p in ipairs(raw) do
    if matches(p) then
      if p.origin == "earendil" then earendil[#earendil + 1] = p
      else yours[#yours + 1] = p end
    end
  end

  local function sort_plugins(list)
    table.sort(list, function(a, b)
      local na = ((a.manifest and (a.manifest.title or a.manifest.name)) or a.plugin or ""):lower()
      local nb = ((b.manifest and (b.manifest.title or b.manifest.name)) or b.plugin or ""):lower()
      return na < nb
    end)
  end
  sort_plugins(yours)
  sort_plugins(earendil)

  local rows = {}
  if #yours > 0 then
    rows[#rows + 1] = { header = true, label = "Yours (" .. tostring(#yours) .. ")" }
    for _, p in ipairs(yours) do rows[#rows + 1] = { plugin = p } end
  end
  if #earendil > 0 then
    rows[#rows + 1] = { header = true, label = "Earendil (" .. tostring(#earendil) .. ")" }
    for _, p in ipairs(earendil) do rows[#rows + 1] = { plugin = p } end
  end
  return rows
end

local function format_until_remaining(epoch_ms)
  if type(epoch_ms) ~= "number" or epoch_ms <= 0 then return "" end
  local rem = math.floor(epoch_ms / 1000) - os.time()
  if rem <= 0 then return "expiring" end
  if rem < 60 then return tostring(rem) .. "s left" end
  if rem < 3600 then return tostring(math.floor(rem / 60)) .. "m left" end
  return tostring(math.floor(rem / 3600)) .. "h left"
end

function M.new(ctx)
  local set_toast = ctx.set_toast
  local close_self = ctx.close_self
  local close_and_restore = ctx.close_and_restore
  local source_main = ctx.source_main
  local source_session_data = ctx.source_session_data
  local source_state = ctx.source_state
  local source_entries = ctx.source_entries
  local skip_headers = ctx.skip_headers

  -- 1. Global Search ---------------------------------------------------------
  local function build_search_items(block)
    local q = (block.cache.search_field and block.cache.search_field.text or ""):lower():match("^%s*(.-)%s*$")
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

    local items = {}
    local seen_sess = {}
    local data = hub.rail_data or {}

    for _, p in ipairs(data.pinned or {}) do
      local sid = p.row or p.workspace
      if sid and not seen_sess[sid] and matches(p.name) then
        seen_sess[sid] = true
        items[#items + 1] = {
          kind = "session",
          badge = "★CHAT",
          badge_st = ui.styles.warn,
          title = p.name or "(unnamed)",
          detail = "Pinned session",
          when = ui.time_ago((p.presence and p.presence.touchedAt) or p.touchedAt),
          session = sid,
        }
      end
    end

    local workspaces = data.workspaces or {}
    local sessions = {}
    local projects = {}
    local things = {}

    for ws_key, ws in pairs(workspaces) do
      local concrete = (ws.info and ws.info.workspace) or ws_key
      for _, ch in ipairs(ws.children or {}) do
        if ch.leaf == true or ch.kind == "pi.sessions.session" then
          if ch.workspace and not seen_sess[ch.workspace] and matches(ch.name) then
            seen_sess[ch.workspace] = true
            sessions[#sessions + 1] = ch
          end
        else
          if matches(ch.name) then
            projects[#projects + 1] = ch
          end
        end
      end
      if #tokens > 0 then
        for _, th in ipairs(ws.things or {}) do
          if matches((th.name or "") .. " " .. ui.short_kind(th.kind)) then
            things[#things + 1] = { th = th, ws = concrete }
          end
        end
      end
    end

    table.sort(sessions, function(a, b)
      local ta = (a.presence and a.presence.touchedAt) or 0
      local tb = (b.presence and b.presence.touchedAt) or 0
      return ta > tb
    end)

    local max_local_sess = (#tokens == 0) and 12 or 20
    for idx, s in ipairs(sessions) do
      if idx > max_local_sess then break end
      items[#items + 1] = {
        kind = "session",
        badge = "CHAT",
        badge_st = ui.styles.cyan,
        title = s.name or "(unnamed)",
        detail = "Session",
        when = ui.time_ago(s.presence and s.presence.touchedAt),
        session = s.workspace,
      }
    end

    for _, pr in ipairs(projects) do
      items[#items + 1] = {
        kind = "project",
        badge = "PROJ",
        badge_st = ui.styles.project,
        title = pr.name or "(project)",
        detail = "Project settings",
        when = "",
        workspace = pr.workspace,
      }
    end

    for idx, entry in ipairs(things) do
      if idx > 15 then break end
      local th = entry.th
      items[#items + 1] = {
        kind = "thing",
        badge = ui.kind_badge(th.kind),
        badge_st = ui.kind_style(th.kind),
        title = th.name or "(thing)",
        detail = ui.short_kind(th.kind),
        when = "",
        workspace = entry.ws,
        thing = th.thing,
        thing_kind = th.kind,
      }
    end

    if q ~= "" then
      for _, h in ipairs(block.cache.remote_hits or {}) do
        local title = (h.place and h.place.title) or h.session or "Session"
        local snip = (h.snippet or ""):gsub("%s+", " ")
        items[#items + 1] = {
          kind = "transcript",
          badge = "MSG",
          badge_st = ui.styles.warn_bold,
          title = title,
          detail = snip,
          when = ui.time_ago(h.messageAt),
          session = h.session,
          conversation = tostring(h.conversation or "1"),
        }
      end
    end

    return items
  end

  local function trigger_remote_search(block, immediate)
    local q = (block.cache.search_field and block.cache.search_field.text or ""):match("^%s*(.-)%s*$")
    block.cache.search_gen = (block.cache.search_gen or 0) + 1
    local gen = block.cache.search_gen
    if q == "" then
      block.cache.remote_hits = {}
      block.cache.searching_remote = false
      block:redraw()
      return
    end

    local function run()
      if block.cache.search_gen ~= gen then return end
      block.cache.searching_remote = true
      block:redraw()
      bridge.request("search_sessions", { query = q, limit = 25 }, function(ok, res)
        if block.cache.search_gen ~= gen then return end
        block.cache.searching_remote = false
        if ok and res and type(res.hits) == "table" then
          block.cache.remote_hits = res.hits
        end
        block:redraw()
      end)
    end

    if immediate then
      run()
    else
      block:after(0.25, run)
    end
  end

  local function execute_search_item(block, it)
    if not it then return end
    local anchor = block.cache.source_block_id or block.id
    close_self(block)
    hub.defer_on_workspace(function()
      if it.kind == "session" or it.kind == "transcript" then
        hub.navigate(anchor, {
          mode = "chat",
          session = it.session,
          conversation = it.conversation or "1",
          title = it.title,
        })
      elseif it.kind == "project" then
        hub.navigate(anchor, {
          mode = "settings",
          workspace = it.workspace,
          title = (it.title or "Project") .. " Settings",
        })
      elseif it.kind == "thing" then
        hub.navigate(anchor, {
          mode = "thing",
          workspace = it.workspace or "",
          thing = it.thing,
          kind = it.thing_kind,
          title = it.title,
        })
      end
    end)
  end

  local search = {
    move = function(block, delta)
      local count = #build_search_items(block)
      if count <= 0 then return end
      block.cache.sel = math.max(1, math.min(count, (block.cache.sel or 1) + delta))
      block:redraw()
    end,
    paste = function(block, clean)
      pcall(function() block.cache.search_field:insert(clean) end)
      block.cache.sel = 1
      trigger_remote_search(block, false)
    end,
    activate_row = function(block, _, it)
      execute_search_item(block, it)
    end,
    key = function(block, ev, k)
      if k == "down" or k == "ctrl+j" or (ev and ev.ctrl and k == "j") then
        local count = #build_search_items(block)
        if count > 0 then
          block.cache.sel = math.max(1, math.min(count, (block.cache.sel or 1) + 1))
          block:redraw()
        end
      elseif k == "up" or k == "ctrl+k" or (ev and ev.ctrl and k == "k") then
        local count = #build_search_items(block)
        if count > 0 then
          block.cache.sel = math.max(1, math.min(count, (block.cache.sel or 1) - 1))
          block:redraw()
        end
      elseif k == "enter" then
        local items = build_search_items(block)
        local sel_it = items[block.cache.sel or 1]
        if sel_it then
          execute_search_item(block, sel_it)
        else
          trigger_remote_search(block, true)
        end
      else
        local prev = block.cache.search_field.text or ""
        block.cache.search_field:key(ev)
        if (block.cache.search_field.text or "") ~= prev then
          block.cache.sel = 1
          trigger_remote_search(block, false)
        else
          block:redraw()
        end
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local top, rest = frame:cut_top(2)
      top:row(1):print(2, 1, st.search_action("⌕ Global Search"))
      if block.cache.searching_remote then
        top:row(1):print_right(1, st.warn("Searching transcripts… "))
      else
        top:row(1):print_right(1, st.dim("Sessions · Things · Transcripts "))
      end
      ui.hline(top:row(2), 1, st.border_focus)

      local srow, after_s = rest:cut_top(2)
      srow:row(1):print(2, 1, st.accent("⌕ "))
      local _, sfield = srow:row(1):cut_left(3)
      sfield:field(block.cache.search_field, {
        focused = true,
        placeholder = "Jump to session, project, thing, or message…",
      })
      ui.hline(srow:row(2), 1, st.divider)

      local mid, foot = after_s:cut_bottom(1)
      local items = build_search_items(block)
      block.cache.items = items
      if (block.cache.sel or 1) > #items then
        block.cache.sel = math.max(1, #items)
      end

      if #items == 0 then
        mid:print(2, 2, st.dim("No matches yet — press Enter to search transcripts."))
        block.cache.list = nil
      else
        local litems = {}
        for _, it in ipairs(items) do
          litems[#litems + 1] = {
            (it.badge_st or st.cyan)(it.badge),
            st.bold(it.title),
            st.dim(it.detail or ""),
            st.dim(it.when or ""),
          }
        end
        block.cache.list = mid:list{
          items = litems,
          columns = {
            { width = 6 },
            { title = "Name", width = 24 },
            { title = "Detail / Match", width = "auto" },
            { width = 6 },
          },
          selected = block.cache.sel or 1,
        }
      end

      foot:hints{
        { key = "Type", label = "filter" },
        { key = "↑↓/^J^K", label = "move" },
        { key = "↵", label = "jump" },
        { key = "Esc", label = "close" },
      }
    end,
  }

  -- 2. Steps Inspector -------------------------------------------------------
  local function build_steps_list(block)
    local data = source_session_data(block) or {}
    local entries = source_entries(block)
    local live = data.live or {}
    local steps = {}
    local by_id = {}

    for _, e in ipairs(entries) do
      if e and e.role == "assistant" and type(e.toolCalls) == "table" then
        for _, tc in ipairs(e.toolCalls) do
          local cid = tostring(tc.id or "")
          local step = {
            callId = cid,
            name = tc.name or "tool",
            arguments = tc.arguments,
            status = "pending",
            durationMs = 0,
            output = "",
            diagnostics = {},
            nestedCalls = {},
            settled = false,
          }
          steps[#steps + 1] = step
          if cid ~= "" then by_id[cid] = step end
        end
      elseif e and e.role == "tool" then
        local cid = tostring(e.toolCallId or "")
        local step = (cid ~= "" and by_id[cid]) or nil
        if not step then
          step = {
            callId = cid,
            name = e.toolName or "tool",
            arguments = nil,
            nestedCalls = {},
          }
          steps[#steps + 1] = step
          if cid ~= "" then by_id[cid] = step end
        end
        step.name = step.name or e.toolName or "tool"
        step.status = e.status or (e.isError and "error" or "done")
        step.durationMs = tonumber(e.durationMs) or 0
        step.output = e.text or ""
        step.diagnostics = type(e.diagnostics) == "table" and e.diagnostics or {}
        step.nestedCalls = type(e.nestedCalls) == "table" and e.nestedCalls or {}
        step.settled = true
      end
    end

    local live_nested_by_parent = {}
    for _, nt in ipairs(live.nestedTools or {}) do
      local pid = tostring(nt.parentCallId or "")
      if pid ~= "" then
        live_nested_by_parent[pid] = live_nested_by_parent[pid] or {}
        local arr = live_nested_by_parent[pid]
        arr[#arr + 1] = {
          name = nt.name or "tool",
          args = nt.arguments,
          status = nt.status or "running",
          durationMs = nt.summary and nt.summary.durationMs or 0,
          error = nt.summary and nt.summary.error or "",
          output = nt.output or "",
        }
      end
    end

    for _, at in ipairs(live.activeTools or {}) do
      local cid = tostring(at.callId or "")
      local step = (cid ~= "" and by_id[cid]) or nil
      if not step then
        step = {
          callId = cid,
          name = at.name or "tool",
          arguments = at.arguments,
          durationMs = 0,
          output = "",
          diagnostics = {},
          nestedCalls = {},
          settled = false,
        }
        steps[#steps + 1] = step
        if cid ~= "" then by_id[cid] = step end
      end
      if not step.settled then
        step.name = step.name or at.name or "tool"
        if step.arguments == nil and at.arguments ~= nil then step.arguments = at.arguments end
        step.status = (at.status == "sleeping" or at.status == "waiting") and "parked" or "running"
        if at.output and at.output ~= "" then step.output = at.output end
        if cid ~= "" and live_nested_by_parent[cid] then
          step.nestedCalls = live_nested_by_parent[cid]
        end
      end
    end

    local busy = live.busy == true
    for _, s in ipairs(steps) do
      if s.status == "pending" then
        s.status = busy and "running" or "done"
      end
    end

    return steps
  end

  local steps = {
    init = function(block)
      local list = build_steps_list(block)
      local init_sel = tonumber(block.cache.extra and block.cache.extra.initial_sel)
      if init_sel and #list > 0 then
        block.cache.sel = math.max(1, math.min(#list, init_sel))
      elseif #list > 0 then
        block.cache.sel = #list
      end
    end,
    scroll = function(block, delta)
      if block.cache.steps_view then
        block.cache.steps_view:scroll_by(delta)
        block:redraw()
      end
    end,
    move = function(block, delta)
      if block.cache.steps_focus == "detail" then
        if block.cache.steps_view then block.cache.steps_view:scroll_by(delta) end
        block:redraw()
        return
      end
      local list = build_steps_list(block)
      if #list > 0 then
        block.cache.sel = math.max(1, math.min(#list, (block.cache.sel or 1) + delta))
        block.cache.steps_last_key = nil
        block:redraw()
      end
    end,
    mouse = function(block, _, y)
      if block.cache.steps_detail_y and y >= block.cache.steps_detail_y then
        block.cache.steps_focus = "detail"
        block:redraw()
        return true
      end
      return false
    end,
    activate_row = function(block)
      block.cache.steps_focus = "list"
      block.cache.steps_last_key = nil
      block:redraw()
    end,
    key = function(block, ev, k, ch)
      if k == "tab" then
        block.cache.steps_focus = (block.cache.steps_focus == "detail") and "list" or "detail"
        block:redraw()
      elseif ch == "y" then
        if block.cache.steps_view then
          block:copy(block.cache.steps_view:plain_text())
          set_toast(block, "Copied step details")
        end
      elseif block.cache.steps_focus == "detail" then
        if block.cache.steps_view and block.cache.steps_view:handle_key(ev) then
          block:redraw()
        end
      else
        if ch == "j" or k == "down" then
          local list = build_steps_list(block)
          if #list > 0 then
            block.cache.sel = math.max(1, math.min(#list, (block.cache.sel or 1) + 1))
            block.cache.steps_last_key = nil
            block:redraw()
          end
        elseif ch == "k" or k == "up" then
          local list = build_steps_list(block)
          if #list > 0 then
            block.cache.sel = math.max(1, math.min(#list, (block.cache.sel or 1) - 1))
            block.cache.steps_last_key = nil
            block:redraw()
          end
        elseif k == "enter" then
          block.cache.steps_focus = "detail"
          block:redraw()
        elseif k == "ctrl+d" or (ev and ev.ctrl and k == "d")
          or k == "ctrl+u" or (ev and ev.ctrl and k == "u")
          or k == "pagedown" or k == "page_down"
          or k == "pageup" or k == "page_up"
        then
          if block.cache.steps_view and block.cache.steps_view:handle_key(ev) then
            block:redraw()
          end
        end
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local list = build_steps_list(block)
      block.cache.items = list
      if (block.cache.sel or 1) > #list then
        block.cache.sel = math.max(1, #list)
      end

      local top, rest = frame:cut_top(2)
      local focus_lbl = (block.cache.steps_focus == "detail") and "Detail focused" or "List focused"
      top:row(1):print(2, 1, st.accent("⚙ Steps Inspector · " .. tostring(#list) .. " step" .. (#list == 1 and "" or "s")))
      top:row(1):print_right(1, st.dim(focus_lbl .. " · Tab "))
      ui.hline(top:row(2), 1, st.border_focus)

      local mid, foot = rest:cut_bottom(1)
      local toast_row
      if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

      if #list == 0 then
        mid:print(3, 3, st.dim("No tool steps in this conversation yet."))
        block.cache.list = nil
        block.cache.steps_detail_y = nil
      else
        local list_h = math.max(4, math.min(11, math.floor(mid.height * 0.38)))
        local list_area, after_list = mid:cut_top(list_h)
        local div_row, detail_area = after_list:cut_top(1)
        block.cache.steps_detail_y = 2 + list_h + 1

        local litems = {}
        for idx, s in ipairs(list) do
          local status = s.status or "done"
          local ic, ic_st
          if status == "done" then ic, ic_st = "✓", st.tool_ok
          elseif status == "error" then ic, ic_st = "✕", st.tool_err
          elseif status == "interrupted" or status == "cancelled" or status == "parked" then ic, ic_st = "◌", st.warn_bold
          else ic, ic_st = "⠋", st.spinner end
          local ncalls = type(s.nestedCalls) == "table" and #s.nestedCalls or 0
          local nc_str = ncalls > 0 and (tostring(ncalls) .. " call" .. (ncalls == 1 and "" or "s")) or ""
          local dur_str = ui.format_duration(s.durationMs)
          litems[#litems + 1] = {
            ic_st(" " .. ic),
            st.tool_name(tostring(s.name or "tool")),
            st.dim(dur_str),
            ncalls > 0 and st.cyan(nc_str) or st.dim(""),
            st.dim("#" .. tostring(idx)),
          }
        end
        block.cache.list = list_area:list{
          items = litems,
          columns = {
            { width = 3 },
            { title = "Tool", width = "auto" },
            { title = "Time", width = 9 },
            { title = "Nested", width = 10 },
            { width = 4 },
          },
          selected = block.cache.sel or 1,
        }

        local detail_focused = (block.cache.steps_focus == "detail")
        local d_st = detail_focused and st.border_focus or st.divider
        local d_lbl = detail_focused and " Detail (j/k scroll) " or " Detail (Tab to focus) "
        local rem = math.max(2, div_row.width - 2 - rex.text.width(d_lbl))
        ui.print_spans(div_row, 1, 1, {
          { text = "──", style = d_st },
          { text = d_lbl, style = detail_focused and st.accent or st.dim },
          { text = string.rep("─", rem), style = d_st },
        })

        local sel_step = list[block.cache.sel or 1]
        local step_key = tostring(block.cache.sel or 1)
          .. ":" .. tostring(sel_step and sel_step.status or "")
          .. ":" .. tostring(sel_step and #(sel_step.output or "") or 0)
          .. ":" .. tostring(sel_step and #(sel_step.nestedCalls or {}) or 0)
          .. ":" .. tostring(detail_area.width)
        if block.cache.steps_last_key ~= step_key then
          local changed_sel = block.cache.steps_last_sel ~= (block.cache.sel or 1)
          block.cache.steps_last_key = step_key
          block.cache.steps_last_sel = block.cache.sel or 1
          local dlines = transcript.build_step_detail_lines(sel_step, detail_area.width)
          block.cache.steps_view:set_lines(dlines, false)
          if changed_sel then
            block.cache.steps_view:scroll_top()
          end
        end
        block.cache.steps_view:draw(detail_area)
      end

      if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
      foot:hints{
        { key = "j/k", label = (block.cache.steps_focus == "detail") and "scroll" or "select" },
        { key = "Tab", label = "switch pane" },
        { key = "y", label = "copy detail" },
        { key = "Esc/q", label = "close" },
      }
    end,
  }

  -- 3. Figures (Context & Cost) ----------------------------------------------
  local figures = {
    mouse = function(block)
      close_and_restore(block)
      return true
    end,
    key = function(block, _, k, ch)
      if ch == "q" or ch == "$" or k == "enter" then
        close_and_restore(block)
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local data = source_session_data(block) or {}
      local f = data.figures or {}
      local m = data.model or {}
      local used = tonumber(f.contextUsed) or 0
      local win = tonumber(f.contextWindow) or 0
      local free = win > 0 and math.max(0, win - used) or 0
      local pct = win > 0 and math.floor(((used / win) * 100) + 0.5) or 0
      local bar_w = math.max(12, math.min(28, frame.width - 20))
      local bar, bar_st = ui.meter(used, win, bar_w)

      local top, rest = frame:cut_top(2)
      top:row(1):print(2, 1, st.ok_bold("$ Context, Cache & Cost"))
      top:row(1):print_right(1, st.dim("Esc to close "))
      ui.hline(top:row(2), 1, st.border_focus)

      local mid, foot = rest:cut_bottom(1)
      local function print_pairs(y_row, pairs_list)
        local x = 4
        for _, p in ipairs(pairs_list) do
          local lbl, val, vst = p[1], tostring(p[2] or ""), p[3] or st.plain
          mid:print(x, y_row, st.dim(lbl))
          x = x + rex.text.width(lbl)
          mid:print(x, y_row, vst(val))
          x = x + rex.text.width(val) + 3
        end
      end

      local y = 2
      mid:print(2, y, st.h3("Context Window"))
      y = y + 1
      mid:print(4, y, bar_st(bar))
      mid:print(4 + bar_w + 2, y, bar_st(win > 0 and (tostring(pct) .. "% used") or "—"))
      y = y + 1
      print_pairs(y, {
        { "Used: ", ui.format_tokens(used), st.plain },
        { "Free: ", win > 0 and ui.format_tokens(free) or "—", st.ok },
        { "Window: ", win > 0 and ui.format_tokens(win) or "—", st.link },
      })
      y = y + 2

      mid:print(2, y, st.h3("Prompt Cache"))
      y = y + 1
      local ch_pct = tonumber(f.cacheHitPct)
      local ch_str = ch_pct ~= nil and (tostring(ch_pct) .. "%") or "—"
      if ch_pct ~= nil then
        local ch_filled = math.floor(math.max(0, math.min(1, ch_pct / 100)) * bar_w + 0.5)
        local ch_bar = string.rep("━", ch_filled) .. string.rep("─", bar_w - ch_filled)
        mid:print(4, y, st.cache_hit(ch_bar))
        mid:print(4 + bar_w + 2, y, st.cache_hit(ch_str .. " hit"))
        y = y + 1
      else
        print_pairs(y, { { "Cache hit: ", "—", st.dim } })
        y = y + 1
      end
      print_pairs(y, {
        { "Read: ", ui.format_tokens(f.totalCacheRead), st.cache_hit },
        { "Write: ", ui.format_tokens(f.totalCacheWrite), st.plain },
      })
      y = y + 2

      mid:print(2, y, st.h3("Tokens (Session Total)"))
      y = y + 1
      local tot_tok = (tonumber(f.totalInput) or 0) + (tonumber(f.totalOutput) or 0)
        + (tonumber(f.totalCacheRead) or 0) + (tonumber(f.totalCacheWrite) or 0)
      print_pairs(y, {
        { "In: ", ui.format_tokens(f.totalInput), st.plain },
        { "Out: ", ui.format_tokens(f.totalOutput), st.plain },
        { "Total: ", ui.format_tokens(tot_tok), st.bold },
      })
      y = y + 2

      mid:print(2, y, st.h3("Cost & Model"))
      y = y + 1
      print_pairs(y, {
        { "Cost: ", ui.format_cost(f.totalCost), st.ok_bold },
      })
      y = y + 1
      local spans = {
        { text = "Model: ", style = st.dim },
        { text = tostring(m.model or "(none)"), style = m.model and st.model_name or st.dim },
      }
      if m.thinking and m.thinking ~= "off" then
        spans[#spans + 1] = { text = " · ", style = st.dim }
        spans[#spans + 1] = { text = tostring(m.thinking), style = st.model_think }
      end
      ui.print_spans(mid, 4, y, spans)

      foot:hints{
        { key = "Esc/q/$", label = "close" },
      }
    end,
  }

  -- 4. Subagents -------------------------------------------------------------
  local function build_subagent_items(block)
    local data = source_session_data(block) or {}
    local sstate = source_state(block)
    local cur_conv = tostring(sstate.conversation or "1")
    local items = {}
    local seen = {}

    local function add_conv(c, is_sub)
      local key = tostring(c.conversation or c.key or "")
      if key == "" or seen[key] then return end
      seen[key] = true
      local rk = (type(c.run) == "table" and c.run.kind) or c.status or "idle"
      local status_str = (rk == "busy" or rk == "running") and "running"
        or (rk == "failed" and "failed")
        or ((rk == "idle" or rk == "stopped") and (is_sub and "done" or "idle"))
        or tostring(rk)
      local model_str = (type(c.model) == "table" and c.model.model) or ""
      items[#items + 1] = {
        conversation = key,
        name = c.name or (key == "1" and "Main" or ("Subagent #" .. key)),
        status = status_str,
        model = model_str,
        current = cur_conv == key,
        is_sub = is_sub,
      }
    end

    for _, c in ipairs(data.conversations or {}) do
      add_conv(c, tostring(c.conversation or "1") ~= "1")
    end
    for _, s in ipairs(data.subagents or {}) do
      add_conv(s, true)
    end
    return items
  end

  local function execute_subagent_choice(block, item, open_split)
    if not item then return end
    local main_entry = source_main(block)
    close_self(block)
    if main_entry and main_entry.actions and main_entry.actions.switch_conversation then
      hub.defer_on_workspace(function()
        main_entry.actions.switch_conversation(item.conversation, item.name, open_split == true)
      end)
    end
  end

  local subagents = {
    move = function(block, delta)
      local count = #build_subagent_items(block)
      if count <= 0 then return end
      block.cache.sel = math.max(1, math.min(count, (block.cache.sel or 1) + delta))
      block:redraw()
    end,
    activate_row = function(block, _, it)
      execute_subagent_choice(block, it, false)
    end,
    key = function(block, _, k, ch)
      local items = build_subagent_items(block)
      if ch == "j" or k == "down" then
        if #items > 0 then
          block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) + 1))
          block:redraw()
        end
      elseif ch == "k" or k == "up" then
        if #items > 0 then
          block.cache.sel = math.max(1, math.min(#items, (block.cache.sel or 1) - 1))
          block:redraw()
        end
      elseif k == "enter" then
        execute_subagent_choice(block, items[block.cache.sel or 1], false)
      elseif ch == "o" then
        execute_subagent_choice(block, items[block.cache.sel or 1], true)
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local top, rest = frame:cut_top(2)
      top:row(1):print(2, 1, st.accent("▸ Conversations & Subagents"))
      top:row(1):print_right(1, st.dim("Esc to close "))
      ui.hline(top:row(2), 1, st.border_focus)

      local mid, foot = rest:cut_bottom(1)
      local items = build_subagent_items(block)
      block.cache.items = items
      if (block.cache.sel or 1) > #items then
        block.cache.sel = math.max(1, #items)
      end

      if #items == 0 then
        mid:print(2, 2, st.dim("No subagents in this session."))
        block.cache.list = nil
      else
        local litems = {}
        for _, it in ipairs(items) do
          local badge, bst
          if it.status == "running" then badge, bst = "● running", st.warn_bold
          elseif it.status == "failed" then badge, bst = "✕ failed", st.err_bold
          elseif it.status == "done" then badge, bst = "✓ done", st.ok
          else badge, bst = "○ idle", st.dim end
          local nm = (it.current and "▸ " or "  ") .. it.name
          litems[#litems + 1] = {
            it.current and st.session_active(nm) or st.plain(nm),
            bst(badge),
            st.model_name(it.model),
            st.dim("#" .. it.conversation),
          }
        end
        block.cache.list = mid:list{
          items = litems,
          columns = {
            { title = "Conversation", width = "auto" },
            { title = "Status", width = 11 },
            { title = "Model", width = 20 },
            { title = "Key", width = 5 },
          },
          selected = block.cache.sel or 1,
        }
      end

      foot:hints{
        { key = "↵", label = "switch" },
        { key = "o", label = "open split" },
        { key = "j/k", label = "move" },
        { key = "Esc", label = "close" },
      }
    end,
  }

  -- 5. Inbox -----------------------------------------------------------------
  local inbox = {
    init = function(block)
      bridge.on_inbox("modal:" .. block.id, function()
        block:redraw()
      end)
    end,
    move = function(block, delta)
      local reqs = (hub.rail_data and hub.rail_data.inbox) or bridge.inbox or {}
      if #reqs <= 0 then return end
      block.cache.sel = math.max(1, math.min(#reqs, (block.cache.sel or 1) + delta))
      block:redraw()
    end,
    key = function(block, _, k, ch)
      local reqs = (hub.rail_data and hub.rail_data.inbox) or bridge.inbox or {}
      local req = reqs[block.cache.sel or 1]
      if ch == "j" or k == "down" then
        if #reqs > 0 then
          block.cache.sel = math.max(1, math.min(#reqs, (block.cache.sel or 1) + 1))
          block:redraw()
        end
      elseif ch == "k" or k == "up" then
        if #reqs > 0 then
          block.cache.sel = math.max(1, math.min(#reqs, (block.cache.sel or 1) - 1))
          block:redraw()
        end
      elseif req and ch == "a" then
        bridge.request("request_answer", { request = req.request, answer = true }, function(ok, err)
          set_toast(block, ok and "Approved" or tostring(err), not ok)
        end)
      elseif req and ch == "x" then
        bridge.request("request_answer", { request = req.request, answer = false }, function(ok, err)
          set_toast(block, ok and "Declined" or tostring(err), not ok)
        end)
      elseif req and ch == "r" then
        local txt = block:input{ title = "Reply to request" }
        if txt ~= nil then
          bridge.request("request_answer", { request = req.request, answer = txt }, function(ok, err)
            set_toast(block, ok and "Replied" or tostring(err), not ok)
          end)
        end
      elseif req and (ch == "o" or k == "enter") then
        local ws = req.workspace or req.session
        if ws and ws ~= "" then
          local anchor = block.cache.source_block_id or block.id
          close_self(block)
          hub.defer_on_workspace(function()
            hub.navigate(anchor, { mode = "chat", session = ws, title = req.place or "Session" })
          end)
        end
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local reqs = (hub.rail_data and hub.rail_data.inbox) or bridge.inbox or {}

      local top, rest = frame:cut_top(2)
      local hdr_st = #reqs > 0 and st.warn_bold or st.ok_bold
      top:row(1):print(2, 1, hdr_st("📥 Inbox · " .. tostring(#reqs) .. " waiting"))
      top:row(1):print_right(1, st.dim("Esc to close "))
      ui.hline(top:row(2), 1, st.border_focus)

      local mid, foot = rest:cut_bottom(1)
      local toast_row
      if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

      block.cache.items = reqs
      if (block.cache.sel or 1) > #reqs then
        block.cache.sel = math.max(1, #reqs)
      end

      if #reqs == 0 then
        mid:print(3, 3, st.ok_bold("✓ All caught up"))
        mid:print(3, 4, st.dim("No agent requests are waiting for your response."))
        block.cache.list = nil
      else
        local detail_h = mid.height >= 10 and 4 or 0
        local list_area, preview_area = mid, nil
        if detail_h > 0 then
          list_area, preview_area = mid:cut_bottom(detail_h)
        end
        local litems = {}
        for _, req in ipairs(reqs) do
          local title = type(req.title) == "string" and req.title or req.type or req.request
          litems[#litems + 1] = {
            st.warn_bold("▲"),
            st.bold(title),
            st.link(req.place or ""),
            st.dim(req.asker or ""),
          }
        end
        block.cache.list = list_area:list{
          items = litems,
          columns = {
            { width = 2 },
            { title = "Request", width = "auto" },
            { title = "Place", width = 18 },
            { title = "From", width = 12 },
          },
          selected = block.cache.sel or 1,
        }
        if preview_area then
          ui.hline(preview_area:row(1), 1, st.divider)
          local cur = reqs[block.cache.sel or 1]
          if cur then
            local desc = tostring(cur.why or cur.description or "(no extra details)")
            local wrapped = ui.wrap_lines(desc, math.max(20, preview_area.width - 4))
            for i = 1, math.min(3, #wrapped) do
              preview_area:print(2, i + 1, st.dim(wrapped[i]))
            end
          end
        end
      end

      if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
      foot:hints{
        { key = "a", label = "approve" },
        { key = "x", label = "decline" },
        { key = "r", label = "reply" },
        { key = "o", label = "open session" },
        { key = "Esc", label = "close" },
      }
    end,
  }

  -- 6. Plugins manager -------------------------------------------------------
  local function toggle_selected_plugin(block)
    local rows = build_plugins_rows(block)
    local row = rows[block.cache.sel or 1]
    if not row or row.header or not row.plugin then return end
    local p = row.plugin
    local sw = p.switch
    local name = (p.manifest and p.manifest.name) or p.plugin
    if not sw then
      set_toast(block, tostring(name) .. " cannot be switched (" .. tostring(p.state and p.state.kind or "unavailable") .. ")", true)
      return
    end
    if sw.kind == "required" then
      set_toast(block, tostring(name) .. " is required and cannot be turned off", true)
      return
    end
    if sw.kind == "locked" then
      set_toast(block, tostring(name) .. " is locked by policy", true)
      return
    end
    local target_on = not (sw.on == true)
    set_toast(block, (target_on and "Enabling " or "Disabling ") .. tostring(name) .. "…")
    bridge.request("plugin_switch", {
      plugin = name,
      on = target_on,
      others = "ask",
    }, function(ok, res)
      if not ok then
        set_toast(block, "Switch failed: " .. tostring(res), true)
      elseif type(res) == "table" and res.kind == "refused" then
        local first = res.refusals and res.refusals[1]
        local reason = first and (first.why or first.kind) or "refused"
        set_toast(block, "Refused: " .. tostring(reason), true)
      elseif type(res) == "table" and res.kind == "owed" then
        set_toast(block, tostring(name) .. " queued — press A to apply")
      else
        set_toast(block, tostring(name) .. (target_on and " enabled" or " disabled"))
      end
    end)
  end

  local plugins = {
    init = function(block)
      local sub_id = "modal-plugins:" .. block.id
      block.cache.plugins_sub = sub_id
      bridge.subscribe(sub_id, "plugins", {}, function(_, data)
        block.cache.plugins_data = data
        block:redraw()
      end)
    end,
    esc = function(block)
      if block.cache.filtering then
        block.cache.filtering = false
        block.cache.search_field.text = ""
        block.cache.sel = 1
        block:redraw()
        return true
      end
      return false
    end,
    move = function(block, delta)
      local items = build_plugins_rows(block)
      block.cache.sel = skip_headers(items, block.cache.sel or 1, delta)
      block:redraw()
    end,
    paste = function(block, clean)
      block.cache.filtering = true
      pcall(function() block.cache.search_field:insert(clean) end)
      block.cache.sel = 1
      block:redraw()
    end,
    activate_row = function(block)
      toggle_selected_plugin(block)
    end,
    key = function(block, ev, k, ch)
      if block.cache.filtering then
        if k == "down" or k == "ctrl+j" or (ev and ev.ctrl and k == "j") then
          local items = build_plugins_rows(block)
          block.cache.sel = skip_headers(items, block.cache.sel or 1, 1)
          block:redraw()
        elseif k == "up" or k == "ctrl+k" or (ev and ev.ctrl and k == "k") then
          local items = build_plugins_rows(block)
          block.cache.sel = skip_headers(items, block.cache.sel or 1, -1)
          block:redraw()
        elseif k == "enter" then
          block.cache.filtering = false
          block:redraw()
        else
          local prev = block.cache.search_field.text or ""
          block.cache.search_field:key(ev)
          if (block.cache.search_field.text or "") ~= prev then
            block.cache.sel = 1
          end
          block:redraw()
        end
        return
      end

      if ch == "q" then
        close_and_restore(block)
        return
      elseif ch == "j" or k == "down" then
        local items = build_plugins_rows(block)
        block.cache.sel = skip_headers(items, block.cache.sel or 1, 1)
        block:redraw()
      elseif ch == "k" or k == "up" then
        local items = build_plugins_rows(block)
        block.cache.sel = skip_headers(items, block.cache.sel or 1, -1)
        block:redraw()
      elseif ch == "/" then
        block.cache.filtering = true
        block:redraw()
      elseif k == "space" or ch == " " or k == "enter" then
        toggle_selected_plugin(block)
      elseif ch == "A" then
        set_toast(block, "Applying plugin changes…")
        bridge.request("plugin_apply", {}, function(ok, res)
          set_toast(block, ok and "Applied plugin changes" or ("Apply failed: " .. tostring(res)), not ok)
        end)
      elseif ch == "U" then
        set_toast(block, "Checking for plugin updates…")
        bridge.request("plugin_check_updates", {}, function(ok, res)
          set_toast(block, ok and "Checked for updates" or ("Update check failed: " .. tostring(res)), not ok)
        end)
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local data = block.cache.plugins_data or {}
      local to_apply = tonumber(data.toApply) or 0
      local failing_n = type(data.failing) == "table" and #data.failing or 0

      local top, rest = frame:cut_top(2)
      top:row(1):print(2, 1, st.accent("🧩 Plugins"))
      local right_parts = {}
      if failing_n > 0 then
        right_parts[#right_parts + 1] = { text = tostring(failing_n) .. " failing  ", style = st.err_bold }
      end
      if to_apply > 0 then
        right_parts[#right_parts + 1] = { text = tostring(to_apply) .. " to apply (A) ", style = st.warn_bold }
      else
        right_parts[#right_parts + 1] = { text = "Up to date ", style = st.ok }
      end
      local rw = 0
      for _, rp in ipairs(right_parts) do rw = rw + rex.text.width(rp.text) end
      ui.print_spans(top:row(1), math.max(14, frame.width - rw + 1), 1, right_parts)
      ui.hline(top:row(2), 1, st.border_focus)

      if block.cache.filtering or (block.cache.search_field and block.cache.search_field.text ~= "") then
        local frow
        frow, rest = rest:cut_top(2)
        frow:row(1):print(2, 1, st.accent("/ "))
        local _, ffield = frow:row(1):cut_left(3)
        ffield:field(block.cache.search_field, {
          focused = block.cache.filtering == true,
          placeholder = "Filter plugins…",
        })
        ui.hline(frow:row(2), 1, st.divider)
      end

      local mid, foot = rest:cut_bottom(1)
      local toast_row
      if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

      local rows = build_plugins_rows(block)
      block.cache.items = rows
      if (block.cache.sel or 1) > #rows then block.cache.sel = math.max(1, #rows) end
      if rows[block.cache.sel or 1] and rows[block.cache.sel or 1].header then
        block.cache.sel = skip_headers(rows, block.cache.sel or 1, 1)
      end

      if not block.cache.plugins_data then
        mid:print(2, 2, st.warn("⠋ Loading plugins…"))
        block.cache.list = nil
      elseif #rows == 0 then
        mid:print(2, 2, st.dim("No matching plugins."))
        block.cache.list = nil
      else
        local litems = {}
        for _, r in ipairs(rows) do
          if r.header then
            litems[#litems + 1] = {
              st.dim("──"),
              st.h3(r.label),
              st.dim(""),
              st.dim(""),
            }
          else
            local p = r.plugin
            local m = p.manifest or {}
            local title = (m.title and m.title ~= "" and m.title) or m.name or p.plugin or "(plugin)"
            local pill, pill_st = plugin_state_pill(p)
            local sw = p.switch
            local sw_str, sw_st
            if not sw then sw_str, sw_st = " · ", st.dim
            elseif sw.kind == "required" then sw_str, sw_st = "REQ", st.dim
            elseif sw.kind == "locked" then sw_str, sw_st = sw.on and "LCK" or "OFF", st.dim
            elseif sw.on then sw_str, sw_st = "[✓]", st.ok_bold
            else sw_str, sw_st = "[ ]", st.dim end
            local desc = (m.description and m.description ~= "" and m.description) or (m.name or p.plugin or "")
            litems[#litems + 1] = {
              sw_st(sw_str),
              st.bold(title),
              pill_st(pill),
              st.dim(desc),
            }
          end
        end
        block.cache.list = mid:list{
          items = litems,
          columns = {
            { width = 4 },
            { title = "Plugin", width = 22 },
            { title = "Status", width = 10 },
            { title = "Description", width = "auto" },
          },
          selected = block.cache.sel or 1,
        }
      end

      if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
      foot:hints{
        { key = "Space/↵", label = "toggle" },
        { key = "A", label = "apply" },
        { key = "U", label = "updates" },
        { key = "/", label = "filter" },
        { key = "Esc/q", label = "close" },
      }
    end,
  }

  -- 7. Share, Presence & Elevations ------------------------------------------
  local function load_share_data(block)
    local sstate = source_state(block)
    local ws = (block.cache.extra and block.cache.extra.workspace) or sstate.session or ""
    block.cache.share_loading = true
    block:redraw()
    bridge.request("share_list", { workspace = ws, thing = "" }, function(ok, res)
      block.cache.share_loading = false
      if ok and type(res) == "table" then
        block.cache.share_rows = res.rows or {}
        block.cache.share_here = res.here
      else
        set_toast(block, "Could not load access list: " .. tostring(res), true)
      end
      block:redraw()
    end)
  end

  local share = {
    init = load_share_data,
    move = function(block, delta)
      local sdata = source_session_data(block) or {}
      local count = #(sdata.elevations or {})
      if count <= 0 then return end
      block.cache.sel = math.max(1, math.min(count, (block.cache.sel or 1) + delta))
      block:redraw()
    end,
    key = function(block, _, k, ch)
      local sdata = source_session_data(block) or {}
      local elevs = sdata.elevations or {}
      if ch == "j" or k == "down" then
        if #elevs > 0 then
          block.cache.sel = math.max(1, math.min(#elevs, (block.cache.sel or 1) + 1))
          block:redraw()
        end
      elseif ch == "k" or k == "up" then
        if #elevs > 0 then
          block.cache.sel = math.max(1, math.min(#elevs, (block.cache.sel or 1) - 1))
          block:redraw()
        end
      elseif ch == "r" then
        load_share_data(block)
      elseif ch == "t" then
        local sel_ev = elevs[block.cache.sel or 1]
        if not sel_ev then
          set_toast(block, "No active elevation selected", true)
        elseif sel_ev.takeBack == false then
          set_toast(block, "You cannot revoke this elevation", true)
        else
          local sstate = source_state(block)
          bridge.request("take_back_elevation", {
            session = sstate.session,
            targetWorkspace = sel_ev.at,
          }, function(ok, err)
            set_toast(block, ok and ("Revoked elevation for " .. tostring(sel_ev.place or sel_ev.at)) or ("Revoke failed: " .. tostring(err)), not ok)
          end)
        end
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local sdata = source_session_data(block) or {}
      local presence = sdata.presence or {}
      local elevations = sdata.elevations or {}
      local share_rows = block.cache.share_rows or {}

      local top, rest = frame:cut_top(2)
      top:row(1):print(2, 1, st.accent("👥 Share, Presence & Elevations"))
      top:row(1):print_right(1, st.dim("Esc to close "))
      ui.hline(top:row(2), 1, st.border_focus)

      local mid, foot = rest:cut_bottom(1)
      local toast_row
      if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

      local here_h = 3
      local here_area, after_here = mid:cut_top(here_h)
      local p_list = (type(block.cache.share_here) == "table" and #block.cache.share_here > 0)
        and block.cache.share_here
        or (presence.first or {})
      local p_count = math.max(tonumber(presence.count) or 0, #p_list)
      here_area:print(2, 1, st.h3("Who is here (" .. tostring(p_count) .. ")"))
      if #p_list == 0 then
        here_area:print(4, 2, st.dim(p_count > 0 and (tostring(p_count) .. " active") or "Just you"))
      else
        local names = {}
        for _, p in ipairs(p_list) do
          if p and p.name and p.name ~= "" then names[#names + 1] = p.name end
        end
        local more = p_count > #names and (" +" .. tostring(p_count - #names) .. " more") or ""
        ui.print_spans(here_area, 4, 2, {
          { text = "● ", style = st.ok },
          { text = table.concat(names, ", "), style = st.plain },
          { text = more, style = st.dim },
        }, here_area.width - 1)
      end

      local elev_h = (#elevations > 0) and math.min(6, #elevations + 3) or 3
      local elev_area, roles_area = after_here:cut_top(elev_h)
      elev_area:print(2, 1, (#elevations > 0 and st.warn_bold or st.h3)("⚡ Active Admin Elevations (" .. tostring(#elevations) .. ")"))
      block.cache.items = elevations
      if #elevations == 0 then
        elev_area:print(4, 2, st.dim("None — agent has standard workspace permissions."))
        block.cache.list = nil
      else
        if (block.cache.sel or 1) > #elevations then block.cache.sel = math.max(1, #elevations) end
        local _, elev_list_area = elev_area:cut_top(1)
        local eitems = {}
        for _, ev in ipairs(elevations) do
          local place = (ev.place and ev.place ~= "" and ev.place) or tostring(ev.at or "workspace")
          local rem = format_until_remaining(ev.until_ms or ev["until"])
          eitems[#eitems + 1] = {
            st.warn_bold("⚡"),
            st.bold(place),
            st.dim("by " .. tostring(ev.by or "—")),
            st.warn(rem),
            ev.takeBack and st.err("[t] revoke") or st.dim(""),
          }
        end
        block.cache.list = elev_list_area:list{
          items = eitems,
          columns = {
            { width = 3 },
            { width = "auto" },
            { width = 14 },
            { width = 10 },
            { width = 11 },
          },
          selected = block.cache.sel or 1,
        }
      end

      if roles_area.height >= 2 then
        roles_area:print(2, 1, st.h3("Access & Roles (" .. tostring(#share_rows) .. ")"))
        local _, rbody = roles_area:cut_top(1)
        if block.cache.share_loading then
          rbody:print(4, 1, st.warn("⠋ Loading access list…"))
        elseif #share_rows == 0 then
          rbody:print(4, 1, st.dim("No shared roles listed."))
        else
          local ritems = {}
          for _, r in ipairs(share_rows) do
            local nm = (r.name and r.name ~= "" and r.name) or tostring(r.partyKey or "Party")
            local role = tostring(r.role or "—")
            local role_st = (role == "admin" and st.warn_bold) or (role == "editor" and st.ok) or st.cyan
            local origin = r.owner and "owner" or (r.rowHere and "here" or "inherited")
            ritems[#ritems + 1] = {
              st.plain("  " .. nm),
              role_st(role),
              st.dim(origin),
            }
          end
          rbody:list{
            items = ritems,
            columns = {
              { title = "Party", width = "auto" },
              { title = "Role", width = 12 },
              { title = "Scope", width = 12 },
            },
            selected = 0,
          }
        end
      end

      if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
      local h = {
        { key = "r", label = "refresh" },
        { key = "Esc/q", label = "close" },
      }
      if #elevations > 0 then
        table.insert(h, 1, { key = "t", label = "take back" })
        table.insert(h, 1, { key = "j/k", label = "select" })
      end
      foot:hints(h)
    end,
  }

  -- 8. Text Popup (Compaction summary, etc.) ---------------------------------
  local text_popup = {
    scroll = function(block, delta)
      if block.cache.popup_view then
        block.cache.popup_view:scroll_by(delta)
        block:redraw()
      end
    end,
    move = function(block, delta)
      if block.cache.popup_view then
        block.cache.popup_view:scroll_by(delta)
        block:redraw()
      end
    end,
    key = function(block, ev, _, ch)
      if ch == "y" then
        if block.cache.popup_view then
          block:copy(block.cache.popup_view:plain_text())
          set_toast(block, "Copied text")
        end
      elseif block.cache.popup_view and block.cache.popup_view:handle_key(ev) then
        block:redraw()
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local extra = block.cache.extra or {}
      local title = tostring(extra.title or "Summary")
      local body = tostring(extra.body or "")
      if body == "" then
        body = "(No summary text recorded.)"
      end

      local top, rest = frame:cut_top(2)
      top:row(1):print(2, 1, st.accent("≡ " .. title))
      top:row(1):print_right(1, st.dim("Esc to close "))
      ui.hline(top:row(2), 1, st.border_focus)

      local mid, foot = rest:cut_bottom(1)
      local toast_row
      if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

      local key = tostring(mid.width) .. ":" .. tostring(#body)
      if block.cache.popup_last_key ~= key then
        block.cache.popup_last_key = key
        local lines = transcript.render_markdown(body, math.max(24, mid.width - 2))
        block.cache.popup_view:set_lines(lines, false)
        block.cache.popup_view:scroll_top()
      end
      block.cache.popup_view:draw(mid)

      if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
      foot:hints{
        { key = "j/k", label = "scroll" },
        { key = "y", label = "copy" },
        { key = "Esc/q", label = "close" },
      }
    end,
  }

  return {
    search = search,
    steps = steps,
    figures = figures,
    subagents = subagents,
    inbox = inbox,
    plugins = plugins,
    share = share,
    text_popup = text_popup,
  }
end

return M
