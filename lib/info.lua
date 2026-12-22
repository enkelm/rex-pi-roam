-- Pi Roam Session Info / Debug custom Lua block (com.enkelm.piroam.info)
-- Renders Overview, Trace, Usage, and raw Durable Data tabs for any Pi Roam session.

local bridge = require("rex-pi-roam.lib.bridge")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local TABS = { "overview", "trace", "usage", "data" }
local TAB_LABELS = { overview = "1:Overview", trace = "2:Trace", usage = "3:Usage", data = "4:Data" }

local function render_tab_text(tab, data)
  if not data then return "Loading session info…" end
  local f = data.figures or {}
  local m = data.model or {}
  local loc = data.location or {}

  if tab == "overview" then
    local lines = {
      "Session",
      "  Name:          " .. tostring(data.info and data.info.name or ""),
      "  Session ID:    " .. tostring(data.session or ""),
      "  Conversation:  #" .. tostring(data.conversation or "1"),
      "  Model:         " .. tostring(m.model or "(none)") .. (m.thinking and (" · " .. m.thinking) or ""),
      "  Provider:      " .. tostring(m.provider or "(none)"),
      "  Location:      " .. tostring(loc.folder or "(none)"),
      "",
      "Conversations (" .. tostring(#(data.conversations or {})) .. ")",
    }
    for _, c in ipairs(data.conversations or {}) do
      local rk = c.run and c.run.kind or "idle"
      lines[#lines + 1] = "  #" .. tostring(c.conversation) .. "  " .. tostring(c.name or "Main") .. "  [" .. rk .. "]  " .. tostring(c.model and c.model.model or "no model")
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Session Things (" .. tostring(#(data.things or {})) .. ")"
    for _, th in ipairs(data.things or {}) do
      lines[#lines + 1] = "  " .. ui.kind_badge(th.kind) .. "  " .. tostring(th.name) .. "  (" .. ui.short_kind(th.kind) .. ")"
    end
    return table.concat(lines, "\n")
  end

  if tab == "trace" then
    local entries = data.entries or {}
    local model_calls, tool_calls, errors = 0, 0, 0
    local lines = {}
    for _, e in ipairs(entries) do
      if e.role == "assistant" then
        model_calls = model_calls + 1
        if e.errorMessage and e.errorMessage ~= "" then errors = errors + 1 end
        local tc = #(e.toolCalls or {})
        tool_calls = tool_calls + tc
        lines[#lines + 1] = string.format("#%-4s  MODEL  %-20s  stop=%-8s  tools=%d  %dms",
          tostring(e.id or ""), tostring(e.model or ""), tostring(e.stopReason or ""), tc, tonumber(e.durationMs or 0))
      elseif e.role == "tool" then
        if e.isError then errors = errors + 1 end
        lines[#lines + 1] = string.format("#%-4s  TOOL   %-20s  %s  %dms",
          tostring(e.id or ""), tostring(e.toolName or ""), e.isError and "ERROR" or "OK", tonumber(e.durationMs or 0))
      elseif e.role == "marker" then
        lines[#lines + 1] = string.format("#%-4s  MARK   %s", tostring(e.id or ""), tostring(e.label or ""))
      end
    end
    local hdr = string.format("Model calls: %d   Tool calls: %d   Errors: %d   Cache hit: %s",
      model_calls, tool_calls, errors, f.cacheHitPct ~= nil and (tostring(f.cacheHitPct) .. "%") or "—")
    table.insert(lines, 1, "")
    table.insert(lines, 1, hdr)
    return table.concat(lines, "\n")
  end

  if tab == "usage" then
    local pct = (f.contextWindow and f.contextWindow > 0)
      and string.format("%.1f%%", ((f.contextUsed or 0) / f.contextWindow) * 100)
      or "—"
    return table.concat({
      "Context",
      "  Used:          " .. ui.format_tokens(f.contextUsed) .. " / " .. (f.contextWindow and f.contextWindow > 0 and ui.format_tokens(f.contextWindow) or "—") .. " (" .. pct .. ")",
      "  Cache hit:     " .. (f.cacheHitPct ~= nil and (tostring(f.cacheHitPct) .. "%") or "—"),
      "",
      "Totals (this conversation)",
      "  Input tokens:  " .. ui.format_tokens(f.totalInput),
      "  Output tokens: " .. ui.format_tokens(f.totalOutput),
      "  Cache read:    " .. ui.format_tokens(f.totalCacheRead),
      "  Cache write:   " .. ui.format_tokens(f.totalCacheWrite),
      "  Total cost:    " .. ui.format_cost(f.totalCost),
    }, "\n")
  end

  return ui.pretty_json(data.rawDocs or {})
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.info",
    title = "Pi Roam Session Info",
    description = "Inspect session overview, model/tool trace, token & cost usage, and Durable documents.",
    options = {
      type = "object",
      properties = {
        session = { type = "string" },
        conversation = { type = "string" },
      },
    },
    create = function(block)
      block.state.session = block.state.session or (block.options and block.options.session) or ""
      block.state.conversation = block.state.conversation or (block.options and block.options.conversation) or "1"
      block.state.tab = block.state.tab or "overview"
      block.cache.tv = rex.tui.text_view()
      block.cache.tv.wrap = true
      block.cache.tv.text = "Loading session info…"
      block:set_title("Session Info")

      if block.state.session ~= "" then
        bridge.subscribe("info:" .. block.id, "session", {
          session = block.state.session,
          conversation = tostring(block.state.conversation),
        }, function(_, data)
          block.cache.data = data
          block.cache.tv.text = render_tab_text(block.state.tab, data)
          block:redraw()
        end)
      end
    end,
    close = function(block)
      bridge.unsubscribe("info:" .. block.id)
    end,
    key = function(block, ev)
      local k = ev and ev.key or ""
      if k == "1" or k == "2" or k == "3" or k == "4" then
        block.state.tab = TABS[tonumber(k)] or "overview"
        block.cache.tv.text = render_tab_text(block.state.tab, block.cache.data)
        block:redraw()
      elseif k == "tab" then
        local idx = 1
        for i, t in ipairs(TABS) do if t == block.state.tab then idx = i break end end
        block.state.tab = TABS[(idx % #TABS) + 1]
        block.cache.tv.text = render_tab_text(block.state.tab, block.cache.data)
        block:redraw()
      elseif k == "y" then
        block:copy(block.cache.tv.text or "")
      elseif k == "q" then
        block:close()
      else
        block.cache.tv:key(ev)
        block:redraw()
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local top, body = frame:cut_top(2)
      local x = 2
      for _, t in ipairs(TABS) do
        local lbl = TAB_LABELS[t]
        top:row(1):print(x, 1, (block.state.tab == t) and st.tab_active(lbl) or st.tab_dim(lbl))
        x = x + #lbl + 3
      end
      ui.hline(top:row(2), 1, st.divider)

      local mid, hints_row = body:cut_bottom(1)
      mid:text_view(block.cache.tv)
      hints_row:hints{
        { key = "1-4/Tab", label = "section" },
        { key = "j/k", label = "scroll" },
        { key = "y", label = "copy" },
        { key = "q", label = "close" },
      }
    end,
  }
end

return M
