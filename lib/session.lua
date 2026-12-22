-- Pi Roam Session Chat custom Lua block (com.enkelm.piroam.session)
-- Live streaming Agent transcript + inline composer + steer/follow-up/abort/compact + subagent switcher.

local bridge = require("rex-pi-roam.lib.bridge")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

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

local function active_conversation_meta(data)
  if not data or type(data.conversations) ~= "table" then return nil end
  local cur = tostring(data.conversation or "1")
  for _, c in ipairs(data.conversations) do
    if tostring(c.conversation) == cur then
      return c
    end
  end
  return data.conversations[1]
end

local function format_transcript(data)
  if not data then
    return "Connecting to session…"
  end
  local lines = {}
  local entries = data.entries or {}

  if #entries == 0 then
    lines[#lines + 1] = "No messages yet. Type below and press Enter to start talking to Pi."
  else
    for _, e in ipairs(entries) do
      local role = tostring(e.role or e.kind or "entry")
      local header
      if role == "user" or role == "person" then
        header = "━━ You ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
      elseif role == "assistant" or role == "agent" then
        header = "━━ Pi ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
      else
        header = "── " .. role .. " ──"
      end
      lines[#lines + 1] = header
      local txt = e.text or ""
      if txt ~= "" then
        lines[#lines + 1] = txt
      else
        lines[#lines + 1] = "(" .. role .. ")"
      end
      lines[#lines + 1] = ""
    end
  end

  -- Append live streaming / in-flight view text if present
  local v = data.view
  if type(v) == "table" then
    local live_text = v.streamingText or v.text or v.output
    if type(live_text) == "string" and live_text ~= "" then
      lines[#lines + 1] = "━━ Pi (live) ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
      lines[#lines + 1] = live_text
      lines[#lines + 1] = ""
    elseif type(v.run) == "table" and v.run.kind == "busy" then
      local step = v.run.work and v.run.work.step
      local detail = step and step.kind or "working"
      lines[#lines + 1] = "… Pi is " .. tostring(detail) .. " …"
    end
  end

  -- Queued / returned messages
  local ret = data.returned or {}
  if #ret > 0 then
    lines[#lines + 1] = "── Queued ──"
    for _, item in ipairs(ret) do
      lines[#lines + 1] = "  • " .. tostring(item.said or "")
    end
  end

  return table.concat(lines, "\n")
end

local function subscribe_session(block)
  local session = block.state.session
  if not session or session == "" then return end
  local conv = tostring(block.state.conversation or "1")
  bridge.subscribe("sess:" .. block.id, "session", {
    session = session,
    conversation = conv,
  }, function(_, data)
    block.cache.data = data
    block.cache.tv.text = format_transcript(data)
    local title = (data and data.info and data.info.name) or block.state.title or "Pi Session"
    block:set_title("π " .. title)
    block:redraw()
  end)
end

local function submit_prompt(block)
  local text = block.cache.composer.text or ""
  if text:match("^%s*$") then return end
  local session = block.state.session
  if not session or session == "" then
    set_toast(block, "No session attached", true)
    return
  end
  block.cache.composer.text = ""
  set_toast(block, "Sending…")
  bridge.request("chat_submit", {
    session = session,
    conversation = tostring(block.state.conversation or "1"),
    text = text,
    whenBusy = block.state.when_busy or "steer",
    to = "agent",
  }, function(ok, err)
    if ok then
      set_toast(block, "Sent")
    else
      set_toast(block, "Send failed: " .. tostring(err), true)
    end
  end)
  block:redraw()
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.session",
    title = "Pi Roam Session",
    description = "Live streaming Pi Roam agent conversation with composer, steer/follow-up, abort, and subagents.",
    options = {
      type = "object",
      properties = {
        session = { type = "string", description = "Session workspace ID." },
        conversation = { type = "string", description = "Conversation key (default '1')." },
        title = { type = "string", description = "Optional display title." },
      },
    },
    create = function(block)
      block.state.session = block.state.session or (block.options and block.options.session) or ""
      block.state.conversation = block.state.conversation or (block.options and block.options.conversation) or "1"
      block.state.title = block.state.title or (block.options and block.options.title) or "Pi Session"
      block.state.when_busy = block.state.when_busy or "steer"

      block.cache.composing = true
      block.cache.composer = rex.tui.field()
      block.cache.tv = rex.tui.text_view()
      block.cache.tv.wrap = true
      block.cache.tv.text = "Loading session…"

      block:set_title("π " .. block.state.title)

      bridge.on_status("sess:" .. block.id, function()
        block:redraw()
      end)
      subscribe_session(block)
    end,
    close = function(block)
      bridge.unsubscribe("sess:" .. block.id)
      bridge.off_status("sess:" .. block.id)
    end,
    key = function(block, ev)
      local k = ev and ev.key or ""

      if ev and ev.ctrl and k == "c" then
        bridge.request("chat_abort", {
          session = block.state.session,
          conversation = tostring(block.state.conversation or "1"),
        }, function(ok, err)
          set_toast(block, ok and "Abort requested" or ("Abort failed: " .. tostring(err)), not ok)
        end)
        return
      end

      if ev and ev.ctrl and k == "f" then
        block.state.when_busy = (block.state.when_busy == "steer") and "followUp" or "steer"
        set_toast(block, "When busy: " .. block.state.when_busy)
        return
      end

      if block.cache.composing then
        if k == "escape" then
          block.cache.composing = false
          block:redraw()
          return
        elseif k == "enter" then
          submit_prompt(block)
          return
        else
          block.cache.composer:key(ev)
          block:redraw()
          return
        end
      end

      -- Normal / scroll mode
      if k == "i" or k == "enter" then
        block.cache.composing = true
        block:redraw()
      elseif k == "x" then
        bridge.request("chat_abort", {
          session = block.state.session,
          conversation = tostring(block.state.conversation or "1"),
        }, function(ok, err)
          set_toast(block, ok and "Abort requested" or ("Abort failed: " .. tostring(err)), not ok)
        end)
      elseif k == "c" then
        bridge.request("chat_compact", {
          session = block.state.session,
          conversation = tostring(block.state.conversation or "1"),
        }, function(ok, err)
          set_toast(block, ok and "Compaction started" or ("Compact failed: " .. tostring(err)), not ok)
        end)
      elseif k == "tab" then
        local convs = block.cache.data and block.cache.data.conversations or {}
        if #convs > 1 then
          local cur_idx = 1
          for i, c in ipairs(convs) do
            if tostring(c.conversation) == tostring(block.state.conversation) then
              cur_idx = i
              break
            end
          end
          local next_c = convs[(cur_idx % #convs) + 1]
          block.state.conversation = tostring(next_c.conversation)
          subscribe_session(block)
          set_toast(block, "Switched to conversation: " .. tostring(next_c.name or next_c.conversation))
        end
      elseif k == "T" then
        ui.open_split(block.id, "com.enkelm.piroam.explorer", "Session Things", {
          workspace = block.state.session,
          tab = "things",
        }, 0.62)
      elseif k == "q" then
        block:close()
      else
        block.cache.tv:key(ev)
        block:redraw()
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local data = block.cache.data or {}
      local title = (data.info and data.info.name) or block.state.title or "Pi Session"
      local meta = active_conversation_meta(data)

      local run_kind = meta and meta.run and meta.run.kind or "idle"
      local status_span
      if not bridge.status.connected then
        status_span = st.err("○ offline")
      elseif run_kind == "busy" then
        local step = meta.run.work and meta.run.work.step and meta.run.work.step.kind or "working"
        status_span = st.warn_bold("● " .. tostring(step))
      elseif run_kind == "failed" then
        status_span = st.err_bold("✕ failed")
      else
        status_span = st.ok("● ready")
      end

      local conv_label = ""
      if meta and meta.name and meta.name ~= "" then
        conv_label = " · " .. meta.name
      elseif tostring(block.state.conversation) ~= "1" then
        conv_label = " · #" .. tostring(block.state.conversation)
      end

      local model_label = ""
      if meta and meta.model and meta.model.model then
        model_label = " [" .. tostring(meta.model.model) .. "]"
      end

      local body = ui.header(
        frame,
        st.title("π " .. title .. conv_label .. model_label),
        status_span
      )

      -- Reserve bottom: divider + composer + optional toast + hints
      local mid, hints_area = body:cut_bottom(1)
      local toast_area
      if block.cache.toast then
        mid, toast_area = mid:cut_bottom(1)
      end
      local comp_area
      mid, comp_area = mid:cut_bottom(2)

      -- Transcript
      mid:text_view(block.cache.tv)

      -- Composer
      ui.hline(comp_area:row(1), 1, st.divider)
      local crow = comp_area:row(2)
      local mode_tag = block.cache.composing and st.prompt_lbl("▶ ") or st.dim("▷ ")
      crow:print(1, 1, mode_tag)
      local _, field_area = crow:cut_left(2)
      field_area:field(block.cache.composer, {
        focused = block.cache.composing,
        placeholder = block.cache.composing
          and ("Message Pi (" .. (block.state.when_busy or "steer") .. ")… [Esc: scroll]")
          or "Press i to compose…",
      })

      if toast_area then
        local style = block.cache.toast_err and st.err or st.ok
        toast_area:print(1, 1, style(block.cache.toast))
      end

      if block.cache.composing then
        hints_area:hints{
          { key = "↵", label = "send" },
          { key = "Esc", label = "scroll mode" },
          { key = "^F", label = block.state.when_busy or "steer" },
          { key = "^C", label = "abort" },
        }
      else
        hints_area:hints{
          { key = "i", label = "compose" },
          { key = "j/k", label = "scroll" },
          { key = "x", label = "abort" },
          { key = "c", label = "compact" },
          { key = "Tab", label = "subagent" },
          { key = "T", label = "things" },
          { key = "q", label = "close" },
        }
      end
    end,
  }
end

return M
