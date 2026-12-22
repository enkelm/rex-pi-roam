-- Native Rex Interactive TUI Widget custom Lua block (com.enkelm.piroam.widget)
-- Renders declarative ```rex-widget v1 JSON specs stored inside Pi Roam Markdown Documents
-- with sliders, toggles, selects, text inputs, gauges, sparklines, tables, markdown notes,
-- and action buttons. 100% 16-ANSI terminal-themed (zero hardcoded RGB/hex colors).

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local SPARK_BLOCKS = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

local INTERACTIVE_TYPES = {
  slider = true,
  toggle = true,
  select = true,
  input = true,
  buttons = true,
}

local function set_toast(block, msg, is_err)
  block.cache.toast = msg
  block.cache.toast_err = is_err == true
  block.cache.toast_gen = (block.cache.toast_gen or 0) + 1
  local gen = block.cache.toast_gen
  block:redraw()
  block:after(3.5, function()
    if block.cache.toast_gen == gen then
      block.cache.toast = nil
      block:redraw()
    end
  end)
end

local function shallow_copy(tbl)
  local out = {}
  if type(tbl) == "table" then
    for k, v in pairs(tbl) do
      out[k] = v
    end
  end
  return out
end

local function step_decimals(step)
  local s = tonumber(step)
  if not s or s <= 0 then return 2 end
  if math.floor(s) == s then return 0 end
  local str = string.format("%.6f", s):gsub("0+$", "")
  local dot = str:find(".", 1, true)
  if not dot then return 0 end
  return math.min(6, #str - dot)
end

local function round_to_step(val, min_v, max_v, step)
  local v = tonumber(val) or min_v
  if step and step > 0 then
    v = min_v + math.floor((v - min_v) / step + 0.5) * step
  end
  v = math.max(min_v, math.min(max_v, v))
  local dec = step_decimals(step)
  local mult = 10 ^ dec
  v = math.floor(v * mult + 0.5) / mult
  if math.abs(v) < 1e-12 then v = 0 end
  return v
end

local function format_num(val, step)
  local n = tonumber(val)
  if not n then return tostring(val or "") end
  local dec = step_decimals(step)
  if dec == 0 then
    return tostring(math.floor(n + (n >= 0 and 0.5 or -0.5)))
  end
  return string.format("%." .. tostring(dec) .. "f", n)
end

local function format_compact_num(n)
  n = tonumber(n)
  if not n then return "" end
  if math.floor(n) == n then return tostring(math.floor(n)) end
  local s = string.format("%.2f", n):gsub("0+$", ""):gsub("%.$", "")
  return s
end

local function pad_or_trunc(str, width)
  str = tostring(str or "")
  local w = rex.text.width(str)
  if w > width then
    if width <= 1 then return str:sub(1, width) end
    local ok, tr = pcall(rex.text.truncate, str, width - 1)
    if ok and tr then
      str = tr .. "…"
    else
      str = str:sub(1, width - 1) .. "…"
    end
    w = rex.text.width(str)
  end
  if w < width then
    return str .. string.rep(" ", width - w)
  end
  return str
end

local function slider_bounds(item)
  local min_v = tonumber(item.min)
  if min_v == nil then min_v = 0 end
  local max_v = tonumber(item.max)
  if max_v == nil then max_v = 1 end
  if max_v <= min_v then max_v = min_v + 1 end
  local step = tonumber(item.step)
  if not step or step <= 0 then
    step = (max_v - min_v) / 20
  end
  return min_v, max_v, step
end

local function resolve_notify_session(block)
  if block.state.session and block.state.session ~= "" then
    return block.state.session, tostring(block.state.conversation or "1")
  end
  if hub.active_target and hub.active_target.session and hub.active_target.session ~= "" then
    return hub.active_target.session, tostring(hub.active_target.conversation or "1")
  end
  if block.state.workspace and block.state.workspace ~= "" then
    return block.state.workspace, tostring(block.state.conversation or "1")
  end
  return nil, "1"
end

local function get_interactive_controls(spec)
  local ctrls = {}
  if type(spec) ~= "table" or type(spec.items) ~= "table" then return ctrls end
  for idx, item in ipairs(spec.items) do
    if type(item) == "table" and INTERACTIVE_TYPES[item.type] then
      ctrls[#ctrls + 1] = {
        ctrl_idx = #ctrls + 1,
        item_idx = idx,
        item = item,
      }
    end
  end
  return ctrls
end

local function get_value(block, id, fallback)
  local vals = block.cache.values or {}
  if id and vals[id] ~= nil then
    return vals[id]
  end
  local spec = block.cache.spec
  if id and spec and type(spec.values) == "table" and spec.values[id] ~= nil then
    return spec.values[id]
  end
  if id and spec and type(spec.defaults) == "table" and spec.defaults[id] ~= nil then
    return spec.defaults[id]
  end
  return fallback
end

local function flush_values(block, opts)
  opts = opts or {}
  local spec = block.cache.spec
  if not spec or not block.state.thing or block.state.thing == "" then return end

  local data = block.cache.data or {}
  local ws = (data.row and data.row.from and data.row.from ~= "" and data.row.from)
    or block.state.workspace
    or ""

  local gen = block.cache.write_gen or 0
  block.cache.syncing = true
  block.cache.sync_err = nil
  block:redraw()

  local payload = {
    workspace = ws,
    thing = block.state.thing,
    values = shallow_copy(block.cache.values),
  }

  local should_notify = opts.notify == true or (opts.notify == nil and spec.notify_on_change == true)
  if should_notify then
    local sess, conv = resolve_notify_session(block)
    if sess and sess ~= "" then
      payload.notifySession = sess
      payload.notifyConversation = conv
      payload.actionId = opts.action_id or "update"
      payload.actionLabel = opts.action_label
    end
  end

  bridge.request("rex_widget_set_values", payload, function(ok, res)
    if not ok then
      block.cache.syncing = false
      block.cache.sync_err = tostring(res)
      set_toast(block, "Widget save failed: " .. tostring(res), true)
      return
    end
    if (block.cache.write_gen or 0) == gen then
      block.cache.syncing = false
      block.cache.dirty = false
      block.cache.dirty_keys = {}
    end
    if opts.toast_ok then
      set_toast(block, opts.toast_ok, false)
    else
      block:redraw()
    end
  end)
end

local function schedule_debounced_flush(block)
  block.cache.write_gen = (block.cache.write_gen or 0) + 1
  local gen = block.cache.write_gen
  block.cache.dirty = true
  block:redraw()
  block:after(0.25, function()
    if (block.cache.write_gen or 0) == gen then
      flush_values(block, { notify = nil })
    end
  end)
end

local function set_local_value(block, id, val, immediate, opts)
  if not id or id == "" then return end
  block.cache.values = block.cache.values or {}
  block.cache.dirty_keys = block.cache.dirty_keys or {}
  block.cache.values[id] = val
  block.cache.dirty_keys[id] = true
  if immediate then
    block.cache.write_gen = (block.cache.write_gen or 0) + 1
    block.cache.dirty = true
    flush_values(block, opts)
  else
    schedule_debounced_flush(block)
  end
end

local function execute_button(block, btn)
  if type(btn) ~= "table" then return end
  local spec = block.cache.spec
  if not spec then return end

  if btn.action == "reset" then
    local src = (type(spec.defaults) == "table" and spec.defaults) or block.cache.initial_values or {}
    block.cache.values = shallow_copy(src)
    block.cache.dirty_keys = {}
    for k in pairs(block.cache.values) do
      block.cache.dirty_keys[k] = true
    end
    block.cache.write_gen = (block.cache.write_gen or 0) + 1
    block.cache.dirty = true
    flush_values(block, {
      notify = btn.notify == true,
      action_id = btn.id or "reset",
      action_label = btn.label or "Reset Defaults",
      toast_ok = btn.notify == true and "Reset defaults & notified Pi" or "Reset to defaults",
    })
    return
  end

  local want_notify = btn.notify == true
  block.cache.write_gen = (block.cache.write_gen or 0) + 1
  block.cache.dirty = true
  flush_values(block, {
    notify = want_notify,
    action_id = btn.id or "apply",
    action_label = btn.label or btn.id or "Action",
    toast_ok = want_notify
      and ("Sent to Pi: " .. tostring(btn.label or btn.id or "Apply"))
      or ("Applied: " .. tostring(btn.label or btn.id or "Saved")),
  })
end

local function open_raw_thing_split(block)
  local data = block.cache.data or {}
  local ws = (data.row and data.row.from and data.row.from ~= "" and data.row.from)
    or block.state.workspace
    or ""
  local ttl = (data.row and data.row.name) or block.state.title or "Widget Doc"
  local _, err = ui.open_split(block.id, "com.enkelm.piroam.thing", ttl, {
    workspace = ws,
    thing = block.state.thing,
    kind = "pi.markdown-documents.document",
    title = ttl,
  }, { direction = "horizontal", side = "after", ratio = 0.50 })
  if err then set_toast(block, tostring(err), true) end
end

local function open_nvim_split(block)
  local data = block.cache.data or {}
  local ws = (data.row and data.row.from and data.row.from ~= "" and data.row.from)
    or block.state.workspace
    or ""
  local ttl = (data.row and data.row.name) or block.state.title or "widget"
  ui.open_nvim_editor(block, {
    thing = block.state.thing,
    kind = "pi.markdown-documents.document",
    workspace = ws,
    content = block.cache.raw_markdown or "",
    title = ttl,
    on_toast = function(msg, is_err) set_toast(block, msg, is_err) end,
  })
end

local function notify_pi_now(block)
  local sess = resolve_notify_session(block)
  if not sess or sess == "" then
    set_toast(block, "No active Pi session to notify", true)
    return
  end
  block.cache.write_gen = (block.cache.write_gen or 0) + 1
  block.cache.dirty = true
  flush_values(block, {
    notify = true,
    action_id = "apply",
    action_label = "Send values",
    toast_ok = "Sent values to Pi",
  })
end

local function gauge_tone_style(tone)
  local st = ui.styles
  local t = tostring(tone or ""):lower()
  if t == "ok" or t == "green" or t == "success" then return st.ok end
  if t == "warn" or t == "yellow" or t == "warning" then return st.warn end
  if t == "err" or t == "error" or t == "red" or t == "danger" then return st.err end
  return st.cyan
end

-- Build flat visual lines + per-line hit metadata for scrolling and mouse clicks.
local function build_visual_lines(block, inner_w)
  local st = ui.styles
  local spec = block.cache.spec
  local lines = {}
  local ctrl_line_map = {} -- ctrl_idx -> 1-based line index
  local is_focused = (block.cache.focused ~= false)
  local focus_idx = block.cache.focus_idx or 1
  local label_w = math.min(22, math.max(12, math.floor(inner_w * 0.28)))

  if type(spec) ~= "table" then
    return lines, ctrl_line_map
  end

  if type(spec.subtitle) == "string" and spec.subtitle ~= "" then
    for _, wl in ipairs(ui.wrap_lines(spec.subtitle, math.max(16, inner_w - 2))) do
      lines[#lines + 1] = {
        spans = { { text = "  " .. wl, style = st.dim } },
      }
    end
    lines[#lines + 1] = { spans = {} }
  end

  local ctrl_counter = 0
  for item_idx, item in ipairs(spec.items or {}) do
    if type(item) == "table" then
      local itype = item.type

      if itype == "section" then
        if #lines > 0 and #(lines[#lines].spans or {}) > 0 then
          lines[#lines + 1] = { spans = {} }
        end
        local lbl = tostring(item.label or "")
        local prefix = "── "
        local title_part = lbl ~= "" and (lbl .. " ") or ""
        local dash_n = math.max(3, inner_w - rex.text.width(prefix) - rex.text.width(title_part) - 2)
        lines[#lines + 1] = {
          spans = {
            { text = " " .. prefix, style = st.divider },
            { text = title_part, style = st.h2 },
            { text = string.rep("─", dash_n), style = st.divider },
          },
        }

      elseif itype == "slider" then
        ctrl_counter = ctrl_counter + 1
        local cidx = ctrl_counter
        local sel = is_focused and (focus_idx == cidx)
        local min_v, max_v, step = slider_bounds(item)
        local cur = tonumber(get_value(block, item.id, min_v)) or min_v
        cur = round_to_step(cur, min_v, max_v, step)
        local pct = math.max(0, math.min(1, (cur - min_v) / (max_v - min_v)))

        local unit = (type(item.unit) == "string" and item.unit ~= "") and (" " .. item.unit) or ""
        local val_str = format_num(cur, step)
        local val_col_w = math.max(9, rex.text.width(val_str .. unit) + 1)
        local track_w = math.max(8, inner_w - 2 - label_w - 2 - val_col_w - 2)
        local thumb_pos = math.floor(pct * (track_w - 1) + 0.5)
        local filled = string.rep("━", thumb_pos)
        local unfilled = string.rep("─", math.max(0, track_w - 1 - thumb_pos))

        local track_x1 = 1 + 2 + label_w + 1
        local track_x2 = track_x1 + track_w - 1

        local spans = {
          { text = sel and "▸ " or "  ", style = sel and st.accent or st.plain },
          { text = pad_or_trunc(item.label or item.id or "Slider", label_w) .. " ", style = sel and st.accent or st.plain },
          { text = filled, style = sel and st.accent or st.cyan },
          { text = "●", style = sel and st.warn_bold or st.accent },
          { text = unfilled, style = st.dim },
          { text = "  ", style = st.plain },
          { text = val_str, style = sel and st.bold or st.plain },
          { text = unit, style = st.dim },
        }
        lines[#lines + 1] = {
          spans = spans,
          ctrl_idx = cidx,
          hits = {
            {
              kind = "slider_track",
              ctrl_idx = cidx,
              id = item.id,
              min = min_v,
              max = max_v,
              step = step,
              x1 = track_x1,
              x2 = track_x2,
            },
            {
              kind = "focus_ctrl",
              ctrl_idx = cidx,
              x1 = 1,
              x2 = inner_w,
            },
          },
        }
        ctrl_line_map[cidx] = #lines

      elseif itype == "toggle" then
        ctrl_counter = ctrl_counter + 1
        local cidx = ctrl_counter
        local sel = is_focused and (focus_idx == cidx)
        local on = get_value(block, item.id, false) == true
        local pill = on and "[● ON ]" or "[○ OFF]"
        local pill_st = on and st.ok_bold or st.dim
        if sel then
          pill_st = on and st.ok_bold or st.warn_bold
        end

        lines[#lines + 1] = {
          spans = {
            { text = sel and "▸ " or "  ", style = sel and st.accent or st.plain },
            { text = pill, style = pill_st },
            { text = "  ", style = st.plain },
            { text = tostring(item.label or item.id or "Toggle"), style = sel and st.accent or st.plain },
          },
          ctrl_idx = cidx,
          hits = {
            {
              kind = "toggle",
              ctrl_idx = cidx,
              id = item.id,
              x1 = 1,
              x2 = inner_w,
            },
          },
        }
        ctrl_line_map[cidx] = #lines

      elseif itype == "select" then
        ctrl_counter = ctrl_counter + 1
        local cidx = ctrl_counter
        local sel = is_focused and (focus_idx == cidx)
        local opts_list = type(item.options) == "table" and item.options or {}
        local cur = get_value(block, item.id, opts_list[1])
        local spans = {
          { text = sel and "▸ " or "  ", style = sel and st.accent or st.plain },
          { text = pad_or_trunc(item.label or item.id or "Select", label_w) .. " ", style = sel and st.accent or st.plain },
        }
        local cx = 1 + 2 + label_w + 1
        local hits = {}
        for oi, opt in ipairs(opts_list) do
          local opt_val = type(opt) == "table" and (opt.value or opt.id or opt.label) or opt
          local opt_lbl = type(opt) == "table" and (opt.label or tostring(opt_val)) or tostring(opt_val)
          local active = (cur == opt_val)
          local chip = (active and "(● " or "(○ ") .. opt_lbl .. ")"
          local cw = rex.text.width(chip)
          local chip_st = active and (sel and st.selected or st.accent) or st.dim
          spans[#spans + 1] = { text = chip, style = chip_st }
          hits[#hits + 1] = {
            kind = "select_opt",
            ctrl_idx = cidx,
            id = item.id,
            value = opt_val,
            x1 = cx,
            x2 = cx + cw - 1,
          }
          cx = cx + cw
          if oi < #opts_list then
            spans[#spans + 1] = { text = "  ", style = st.plain }
            cx = cx + 2
          end
        end
        hits[#hits + 1] = { kind = "focus_ctrl", ctrl_idx = cidx, x1 = 1, x2 = inner_w }
        lines[#lines + 1] = {
          spans = spans,
          ctrl_idx = cidx,
          hits = hits,
        }
        ctrl_line_map[cidx] = #lines

      elseif itype == "input" then
        ctrl_counter = ctrl_counter + 1
        local cidx = ctrl_counter
        local sel = is_focused and (focus_idx == cidx)
        local cur = get_value(block, item.id, "")
        local cur_s = tostring(cur or "")
        local is_empty = (cur_s == "")
        local box_inner_w = math.max(12, inner_w - 2 - label_w - 5)
        local display_val = is_empty and (item.placeholder or "(empty — Enter to edit)") or cur_s
        local clipped = pad_or_trunc(display_val, box_inner_w)
        local br_st = sel and st.border_focus or st.border_dim

        lines[#lines + 1] = {
          spans = {
            { text = sel and "▸ " or "  ", style = sel and st.accent or st.plain },
            { text = pad_or_trunc(item.label or item.id or "Input", label_w) .. " ", style = sel and st.accent or st.plain },
            { text = "[ ", style = br_st },
            { text = clipped, style = is_empty and st.dim or (sel and st.bold or st.plain) },
            { text = " ]", style = br_st },
          },
          ctrl_idx = cidx,
          hits = {
            {
              kind = "input",
              ctrl_idx = cidx,
              id = item.id,
              item = item,
              x1 = 1,
              x2 = inner_w,
            },
          },
        }
        ctrl_line_map[cidx] = #lines

      elseif itype == "buttons" then
        ctrl_counter = ctrl_counter + 1
        local cidx = ctrl_counter
        local sel = is_focused and (focus_idx == cidx)
        local btn_items = type(item.items) == "table" and item.items or {}
        local active_b = (block.cache.button_idx and block.cache.button_idx[cidx]) or 1
        if active_b < 1 or active_b > #btn_items then active_b = 1 end

        if #lines > 0 and #(lines[#lines].spans or {}) > 0 then
          lines[#lines + 1] = { spans = {} }
        end
        local spans = {
          { text = sel and "▸ " or "  ", style = sel and st.accent or st.plain },
        }
        local cx = 3
        local hits = {}
        for bi, b in ipairs(btn_items) do
          if type(b) == "table" then
            local blbl = "[ " .. tostring(b.label or b.id or "Action") .. " ]"
            local bw = rex.text.width(blbl)
            local bst
            if sel and bi == active_b then
              bst = st.selected
            elseif b.style == "primary" then
              bst = st.send_ok
            elseif b.style == "danger" then
              bst = st.err_bold
            else
              bst = st.cyan
            end
            spans[#spans + 1] = { text = blbl, style = bst }
            hits[#hits + 1] = {
              kind = "button",
              ctrl_idx = cidx,
              btn_idx = bi,
              btn = b,
              x1 = cx,
              x2 = cx + bw - 1,
            }
            cx = cx + bw
            if bi < #btn_items then
              spans[#spans + 1] = { text = "  ", style = st.plain }
              cx = cx + 2
            end
          end
        end
        hits[#hits + 1] = { kind = "focus_ctrl", ctrl_idx = cidx, x1 = 1, x2 = inner_w }
        lines[#lines + 1] = {
          spans = spans,
          ctrl_idx = cidx,
          hits = hits,
        }
        ctrl_line_map[cidx] = #lines

      elseif itype == "gauge" then
        local val = tonumber(item.value) or 0
        if val > 1 and val <= 100 and item.max == nil then
          val = val / 100
        elseif type(item.max) == "number" and item.max > 0 then
          val = val / item.max
        end
        val = math.max(0, math.min(1, val))
        local text_lbl = (type(item.text) == "string" and item.text ~= "")
          and item.text
          or (tostring(math.floor(val * 100 + 0.5)) .. "%")
        local bar_w = math.max(8, math.min(28, inner_w - 2 - label_w - rex.text.width(text_lbl) - 6))
        local filled_n = math.floor(val * bar_w + 0.5)
        local tone_st = gauge_tone_style(item.tone)

        lines[#lines + 1] = {
          spans = {
            { text = "  ", style = st.plain },
            { text = pad_or_trunc(item.label or "Gauge", label_w) .. " ", style = st.dim },
            { text = string.rep("█", filled_n), style = tone_st },
            { text = string.rep("░", math.max(0, bar_w - filled_n)), style = st.dim },
            { text = "  " .. text_lbl, style = st.bold },
          },
        }

      elseif itype == "sparkline" then
        local vals = type(item.values) == "table" and item.values or {}
        local unit = (type(item.unit) == "string" and item.unit ~= "") and item.unit or ""
        local min_v, max_v, latest = nil, nil, nil
        for _, v in ipairs(vals) do
          local n = tonumber(v)
          if n then
            if not min_v or n < min_v then min_v = n end
            if not max_v or n > max_v then max_v = n end
            latest = n
          end
        end
        local glyphs = {}
        if min_v and max_v then
          local span = max_v - min_v
          for _, v in ipairs(vals) do
            local n = tonumber(v)
            if n then
              local norm = span > 0 and ((n - min_v) / span) or 0.5
              local idx = math.max(1, math.min(#SPARK_BLOCKS, math.floor(norm * (#SPARK_BLOCKS - 1) + 0.5) + 1))
              glyphs[#glyphs + 1] = SPARK_BLOCKS[idx]
            end
          end
        end
        local spark_str = #glyphs > 0 and table.concat(glyphs) or "—"
        local latest_str = latest and (format_compact_num(latest) .. unit) or ""
        local range_str = (min_v and max_v)
          and ("  (" .. format_compact_num(min_v) .. "–" .. format_compact_num(max_v) .. unit .. ")")
          or ""
        local spark_st = (tostring(item.tone or ""):lower() == "ok") and st.ok or st.cyan

        lines[#lines + 1] = {
          spans = {
            { text = "  ", style = st.plain },
            { text = pad_or_trunc(item.label or "Series", label_w) .. " ", style = st.dim },
            { text = spark_str, style = spark_st },
            { text = latest_str ~= "" and ("  " .. latest_str) or "", style = st.bold },
            { text = range_str, style = st.dim },
          },
        }

      elseif itype == "table" then
        local headers = type(item.headers) == "table" and item.headers or {}
        local rows = type(item.rows) == "table" and item.rows or {}
        local ncols = #headers
        for _, r in ipairs(rows) do
          if type(r) == "table" and #r > ncols then ncols = #r end
        end
        if ncols > 0 then
          local col_w = {}
          for c = 1, ncols do
            col_w[c] = math.max(4, rex.text.width(tostring(headers[c] or "")))
          end
          for _, r in ipairs(rows) do
            if type(r) == "table" then
              for c = 1, ncols do
                local cw = rex.text.width(tostring(r[c] or ""))
                if cw > col_w[c] then col_w[c] = cw end
              end
            end
          end
          local avail = math.max(12, inner_w - 4 - (ncols - 1) * 2)
          local total = 0
          for c = 1, ncols do total = total + col_w[c] end
          if total > avail then
            local scale = avail / total
            for c = 1, ncols do
              col_w[c] = math.max(4, math.floor(col_w[c] * scale))
            end
          end

          if #headers > 0 then
            local hspans = { { text = "  ", style = st.plain } }
            local div_len = 0
            for c = 1, ncols do
              hspans[#hspans + 1] = { text = pad_or_trunc(headers[c] or "", col_w[c]), style = st.bold }
              div_len = div_len + col_w[c]
              if c < ncols then
                hspans[#hspans + 1] = { text = "  ", style = st.plain }
                div_len = div_len + 2
              end
            end
            lines[#lines + 1] = { spans = hspans }
            lines[#lines + 1] = {
              spans = {
                { text = "  " .. string.rep("─", math.min(inner_w - 3, div_len)), style = st.divider },
              },
            }
          end

          for _, r in ipairs(rows) do
            if type(r) == "table" then
              local rspans = { { text = "  ", style = st.plain } }
              for c = 1, ncols do
                rspans[#rspans + 1] = {
                  text = pad_or_trunc(r[c] or "", col_w[c]),
                  style = c == 1 and st.cyan or st.plain,
                }
                if c < ncols then
                  rspans[#rspans + 1] = { text = "  ", style = st.plain }
                end
              end
              lines[#lines + 1] = { spans = rspans }
            end
          end
        end

      elseif itype == "markdown" then
        local md_txt = tostring(item.text or "")
        for _, wl in ipairs(ui.wrap_lines(md_txt, math.max(16, inner_w - 4))) do
          local lst = st.plain
          if wl:sub(1, 2) == "# " then lst = st.h1
          elseif wl:sub(1, 3) == "## " then lst = st.h2
          elseif wl:sub(1, 2) == "> " then lst = st.quote_text end
          lines[#lines + 1] = {
            spans = { { text = "  " .. wl, style = lst } },
          }
        end
      end
    end
  end

  return lines, ctrl_line_map
end

local function ensure_focus_visible(block, line_idx, view_h, total_lines)
  if not line_idx or view_h <= 0 then return end
  local scroll = block.cache.scroll or 0
  if line_idx <= scroll then
    scroll = math.max(0, line_idx - 1)
  elseif line_idx > scroll + view_h then
    scroll = math.max(0, line_idx - view_h)
  end
  local max_scroll = math.max(0, total_lines - view_h)
  block.cache.scroll = math.max(0, math.min(max_scroll, scroll))
end

local function move_focus(block, delta)
  local ctrls = get_interactive_controls(block.cache.spec)
  if #ctrls == 0 then
    block.cache.scroll = math.max(0, (block.cache.scroll or 0) + delta)
    block:redraw()
    return
  end
  local cur = block.cache.focus_idx or 1
  local nxt = math.max(1, math.min(#ctrls, cur + delta))
  block.cache.focus_idx = nxt
  block.cache.keep_focus_visible = true
  block:redraw()
end

local function adjust_focused_control(block, dir, big)
  local ctrls = get_interactive_controls(block.cache.spec)
  local entry = ctrls[block.cache.focus_idx or 1]
  if not entry then return end
  local item = entry.item
  local itype = item.type

  if itype == "slider" then
    local min_v, max_v, step = slider_bounds(item)
    local cur = tonumber(get_value(block, item.id, min_v)) or min_v
    local delta = dir * step * (big and 5 or 1)
    local nxt = round_to_step(cur + delta, min_v, max_v, step)
    if nxt ~= cur then
      set_local_value(block, item.id, nxt, false)
    end
  elseif itype == "toggle" then
    local cur = get_value(block, item.id, false) == true
    set_local_value(block, item.id, not cur, false)
  elseif itype == "select" then
    local opts = type(item.options) == "table" and item.options or {}
    if #opts == 0 then return end
    local cur = get_value(block, item.id, nil)
    local idx = 1
    for i, opt in ipairs(opts) do
      local ov = type(opt) == "table" and (opt.value or opt.id or opt.label) or opt
      if ov == cur then idx = i break end
    end
    local nxt_i = ((idx - 1 + dir) % #opts) + 1
    local nxt_opt = opts[nxt_i]
    local nxt_val = type(nxt_opt) == "table" and (nxt_opt.value or nxt_opt.id or nxt_opt.label) or nxt_opt
    set_local_value(block, item.id, nxt_val, false)
  elseif itype == "buttons" then
    local btn_items = type(item.items) == "table" and item.items or {}
    if #btn_items == 0 then return end
    block.cache.button_idx = block.cache.button_idx or {}
    local cur_b = block.cache.button_idx[entry.ctrl_idx] or 1
    local nxt_b = ((cur_b - 1 + dir) % #btn_items) + 1
    block.cache.button_idx[entry.ctrl_idx] = nxt_b
    block:redraw()
  end
end

local function activate_focused_control(block, is_space)
  local ctrls = get_interactive_controls(block.cache.spec)
  local entry = ctrls[block.cache.focus_idx or 1]
  if not entry then return end
  local item = entry.item
  local itype = item.type

  if itype == "toggle" then
    local cur = get_value(block, item.id, false) == true
    set_local_value(block, item.id, not cur, false)
  elseif itype == "select" then
    adjust_focused_control(block, 1, false)
  elseif itype == "input" and not is_space then
    local cur = get_value(block, item.id, "")
    local txt = block:input{
      title = tostring(item.label or item.id or "Edit value"),
      value = tostring(cur or ""),
    }
    if txt ~= nil then
      set_local_value(block, item.id, txt, true, { toast_ok = "Updated " .. tostring(item.label or item.id) })
    end
  elseif itype == "buttons" then
    local btn_items = type(item.items) == "table" and item.items or {}
    local bi = (block.cache.button_idx and block.cache.button_idx[entry.ctrl_idx]) or 1
    local btn = btn_items[bi] or btn_items[1]
    if btn then execute_button(block, btn) end
  end
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.widget",
    title = "Pi Roam TUI Widget",
    description = "Interactive terminal-themed Rex TUI Widget backed by a Pi Roam ```rex-widget Markdown Document.",
    options = {
      type = "object",
      properties = {
        workspace = { type = "string", description = "Workspace ID owning the widget document." },
        thing = { type = "string", description = "Markdown Document Thing ID." },
        title = { type = "string", description = "Display title." },
        session = { type = "string", description = "Pi Roam session ID to notify on actions." },
        conversation = { type = "string", description = "Conversation key (default '1')." },
      },
    },
    create = function(block)
      local opts = block.options or {}
      block.state.workspace = block.state.workspace or opts.workspace or ""
      block.state.thing = block.state.thing or opts.thing or ""
      block.state.title = block.state.title or opts.title or "TUI Widget"
      block.state.session = block.state.session or opts.session or block.state.workspace or ""
      block.state.conversation = tostring(block.state.conversation or opts.conversation or "1")

      block.cache.focused = true
      block.cache.loading = true
      block.cache.spec = nil
      block.cache.values = {}
      block.cache.initial_values = nil
      block.cache.dirty = false
      block.cache.dirty_keys = {}
      block.cache.syncing = false
      block.cache.write_gen = 0
      block.cache.focus_idx = 1
      block.cache.button_idx = {}
      block.cache.scroll = 0
      block.cache.hits = {}
      block.cache.header_hits = {}

      block:set_title("⊞ " .. block.state.title)

      bridge.on_status("wgt:" .. block.id, function()
        block:redraw()
      end)

      if block.state.thing ~= "" then
        bridge.subscribe("wgt:" .. block.id, "thing", {
          workspace = block.state.workspace,
          thing = block.state.thing,
          kind = "pi.markdown-documents.document",
        }, function(_, data)
          block.cache.loading = false
          block.cache.data = data
          local content = (data and data.content) or {}
          block.cache.raw_markdown = content.markdown or ""
          local incoming_spec = content.rexWidget

          if type(incoming_spec) == "table" then
            block.cache.spec = incoming_spec
            local title = incoming_spec.title or (data and data.row and data.row.name) or block.state.title
            block.state.title = title
            block:set_title("⊞ " .. title)

            -- Seed initial_values once for reset fallback
            if not block.cache.initial_values then
              local seed = shallow_copy(incoming_spec.defaults)
              if type(incoming_spec.values) == "table" then
                for k, v in pairs(incoming_spec.values) do
                  if seed[k] == nil then seed[k] = v end
                end
              end
              block.cache.initial_values = seed
            end

            -- Merge remote values without clobbering active local edits
            local remote_vals = shallow_copy(incoming_spec.defaults)
            if type(incoming_spec.values) == "table" then
              for k, v in pairs(incoming_spec.values) do
                remote_vals[k] = v
              end
            end
            if block.cache.dirty or block.cache.syncing then
              local dk = block.cache.dirty_keys or {}
              local cur_vals = block.cache.values or {}
              for k, v in pairs(remote_vals) do
                if not dk[k] then
                  cur_vals[k] = v
                end
              end
              block.cache.values = cur_vals
            else
              block.cache.values = remote_vals
            end
          else
            block.cache.spec = nil
          end

          block:redraw()
        end)
      else
        block.cache.loading = false
      end
    end,
    close = function(block)
      ui.stop_nvim_sync(block)
      bridge.unsubscribe("wgt:" .. block.id)
      bridge.off_status("wgt:" .. block.id)
    end,
    on = {
      focus = ui.handle_focus,
      mouse = function(block, ev)
        if not ev then return end
        local kind = ev.kind or ev.action or ev.type or ""
        local btn = ev.button

        if kind == "scroll" or btn == "wheel_up" or btn == "wheel_down" then
          local delta = tonumber(ev.delta) or (btn == "wheel_up" and -3 or (btn == "wheel_down" and 3 or 0))
          if delta ~= 0 then
            local max_s = math.max(0, (block.cache.last_total_lines or 0) - (block.cache.last_view_h or 1))
            block.cache.scroll = math.max(0, math.min(max_s, (block.cache.scroll or 0) + delta))
            block:redraw()
          end
          return
        end

        if ui.is_right_click(ev) then
          local x = tonumber(ev.x) or 0
          local y = tonumber(ev.y) or 0
          local rel_x = x / math.max(1, block.cache.frame_w or 80)
          local rel_y = y / math.max(1, block.cache.frame_h or 30)
          hub.open_float(block.id, {
            kind = "context_menu",
            label = "⊞ " .. tostring(block.state.title or "TUI Widget"),
            extra = {
              mode = "widget",
              block_id = block.id,
              workspace = block.state.workspace,
              thing = block.state.thing,
              title = block.state.title,
              source_block = block,
              actions = {
                send = function() notify_pi_now(block) end,
                edit_nvim = function() open_nvim_split(block) end,
                open_raw = function() open_raw_thing_split(block) end,
                close = function() block:close() end,
              },
            },
          }, ui.context_menu_bounds("main", rel_y, 0.34, 0.36, rel_x))
          return
        end

        if not ui.is_left_click(ev) then return end
        local x, y = tonumber(ev.x) or 0, tonumber(ev.y) or 0

        -- Header chips
        for _, hh in ipairs(block.cache.header_hits or {}) do
          if y == hh.y and x >= hh.x1 and x <= hh.x2 then
            if hh.id == "send" then
              notify_pi_now(block)
            elseif hh.id == "nvim" then
              open_nvim_split(block)
            elseif hh.id == "raw" then
              open_raw_thing_split(block)
            elseif hh.id == "close" then
              block:close()
            end
            return
          end
        end

        -- Body interactive hits (most specific first)
        for _, h in ipairs(block.cache.hits or {}) do
          if y == h.y and x >= h.x1 and x <= h.x2 then
            if h.ctrl_idx then
              block.cache.focus_idx = h.ctrl_idx
            end
            if h.kind == "slider_track" then
              local span = math.max(1, h.x2 - h.x1)
              local ratio = math.max(0, math.min(1, (x - h.x1) / span))
              local raw = h.min + ratio * (h.max - h.min)
              local snapped = round_to_step(raw, h.min, h.max, h.step)
              set_local_value(block, h.id, snapped, false)
              return
            elseif h.kind == "toggle" then
              local cur = get_value(block, h.id, false) == true
              set_local_value(block, h.id, not cur, false)
              return
            elseif h.kind == "select_opt" then
              set_local_value(block, h.id, h.value, false)
              return
            elseif h.kind == "input" then
              local cur = get_value(block, h.id, "")
              local txt = block:input{
                title = tostring((h.item and h.item.label) or h.id or "Edit value"),
                value = tostring(cur or ""),
              }
              if txt ~= nil then
                set_local_value(block, h.id, txt, true, { toast_ok = "Updated " .. tostring((h.item and h.item.label) or h.id) })
              else
                block:redraw()
              end
              return
            elseif h.kind == "button" then
              block.cache.button_idx = block.cache.button_idx or {}
              block.cache.button_idx[h.ctrl_idx] = h.btn_idx
              execute_button(block, h.btn)
              return
            elseif h.kind == "focus_ctrl" then
              block:redraw()
              return
            end
          end
        end
      end,
    },
    keys = {
      ["ctrl+b"] = function() hub.focus_rail() end,
    },
    key = function(block, ev)
      local k, ch = ui.key_match(ev)
      if k == "ctrl+b" or (ev and ev.ctrl and k == "b") then
        hub.focus_rail()
        return
      end

      if ch == "q" or ui.is_esc(ev) then
        block:close()
        return
      elseif ch == "S" then
        notify_pi_now(block)
        return
      elseif ch == "E" then
        open_nvim_split(block)
        return
      elseif ch == "M" then
        open_raw_thing_split(block)
        return
      elseif ch == "j" or k == "down" then
        move_focus(block, 1)
        return
      elseif ch == "k" or k == "up" then
        move_focus(block, -1)
        return
      elseif ch == "h" or k == "left" then
        adjust_focused_control(block, -1, false)
        return
      elseif ch == "l" or k == "right" then
        adjust_focused_control(block, 1, false)
        return
      elseif ch == "H" then
        adjust_focused_control(block, -1, true)
        return
      elseif ch == "L" then
        adjust_focused_control(block, 1, true)
        return
      elseif k == "space" or ch == " " then
        activate_focused_control(block, true)
        return
      elseif k == "enter" then
        activate_focused_control(block, false)
        return
      elseif ch == "g" then
        block.cache.focus_idx = 1
        block.cache.scroll = 0
        block:redraw()
        return
      elseif ch == "G" then
        local ctrls = get_interactive_controls(block.cache.spec)
        if #ctrls > 0 then block.cache.focus_idx = #ctrls end
        block.cache.keep_focus_visible = true
        block:redraw()
        return
      elseif k == "pageup" or k == "page_up" then
        block.cache.scroll = math.max(0, (block.cache.scroll or 0) - math.max(4, (block.cache.last_view_h or 10) - 2))
        block:redraw()
        return
      elseif k == "pagedown" or k == "page_down" then
        local max_s = math.max(0, (block.cache.last_total_lines or 0) - (block.cache.last_view_h or 1))
        block.cache.scroll = math.min(max_s, (block.cache.scroll or 0) + math.max(4, (block.cache.last_view_h or 10) - 2))
        block:redraw()
        return
      end
    end,
    draw = function(block, frame)
      block.cache.frame_w = frame.width
      block.cache.frame_h = frame.height
      local st = ui.styles
      local is_focused = (block.cache.focused ~= false)
      block.cache.hits = {}
      block.cache.header_hits = {}

      local top, body = frame:cut_top(2)
      local hdr = top:row(1)
      local title = (block.cache.spec and block.cache.spec.title) or block.state.title or "TUI Widget"

      -- Build right-side header chips + live sync status
      local sync_txt, sync_st
      if block.cache.syncing then
        sync_txt, sync_st = "syncing…", st.warn
      elseif block.cache.dirty then
        sync_txt, sync_st = "dirty", st.warn_bold
      elseif block.cache.spec then
        sync_txt, sync_st = "saved", st.ok
      else
        sync_txt, sync_st = "", st.dim
      end

      local chips = {
        { id = "send",  text = "[S] Send",  style = st.send_ok },
        { id = "nvim",  text = "[E] nvim",  style = st.cyan },
        { id = "raw",   text = "[M] Raw",   style = st.dim },
        { id = "close", text = "[q] Close", style = st.dim },
      }
      local right_items = {}
      if sync_txt ~= "" then
        right_items[#right_items + 1] = { id = nil, text = sync_txt, style = sync_st }
      end
      for _, c in ipairs(chips) do right_items[#right_items + 1] = c end

      -- Compute how many right items fit alongside title
      local left_min_w = math.min(24, rex.text.width("⊞ " .. title) + 4)
      local right_total = 0
      local visible_right = {}
      for i = #right_items, 1, -1 do
        local it = right_items[i]
        local iw = rex.text.width(it.text) + 2
        if right_total + iw + left_min_w <= hdr.width then
          table.insert(visible_right, 1, it)
          right_total = right_total + iw
        end
      end

      local title_max_x = math.max(8, hdr.width - right_total - 1)
      ui.print_spans(hdr, 2, 1, {
        { text = "⊞ ", style = st.accent },
        { text = title, style = st.title },
      }, title_max_x)

      local rx = hdr.width - right_total + 2
      for _, it in ipairs(visible_right) do
        local iw = rex.text.width(it.text)
        hdr:print(rx, 1, it.style(it.text))
        if it.id then
          block.cache.header_hits[#block.cache.header_hits + 1] = {
            id = it.id,
            y = 1,
            x1 = rx,
            x2 = rx + iw - 1,
          }
        end
        rx = rx + iw + 2
      end

      ui.hline(top:row(2), 1, is_focused and st.border_focus or st.divider)

      local mid, hints_area = body:cut_bottom(1)
      local toast_area
      if block.cache.toast then
        mid, toast_area = mid:cut_bottom(1)
      end

      if block.cache.loading then
        mid:print(3, 2, st.warn("⠋ Loading widget…"))
      elseif not block.cache.spec then
        mid:print(3, 2, st.warn_bold("No valid ```rex-widget v1 block found in this document."))
        mid:print(3, 4, st.dim("Press E to edit in Neovim or M to inspect the raw Markdown document."))
      else
        local ctrls = get_interactive_controls(block.cache.spec)
        if #ctrls > 0 then
          block.cache.focus_idx = math.max(1, math.min(#ctrls, block.cache.focus_idx or 1))
        end

        local inner_w = math.max(20, mid.width - 2)
        local vlines, ctrl_line_map = build_visual_lines(block, inner_w)
        local view_h = math.max(1, mid.height)
        local total_lines = #vlines
        block.cache.last_total_lines = total_lines
        block.cache.last_view_h = view_h

        if block.cache.keep_focus_visible then
          block.cache.keep_focus_visible = false
          ensure_focus_visible(block, ctrl_line_map[block.cache.focus_idx or 1], view_h, total_lines)
        else
          local max_scroll = math.max(0, total_lines - view_h)
          block.cache.scroll = math.max(0, math.min(max_scroll, block.cache.scroll or 0))
        end

        local scroll = block.cache.scroll or 0
        local body_y0 = 3 -- top header occupies rows 1..2

        for row_i = 1, view_h do
          local li = scroll + row_i
          local line = vlines[li]
          if line then
            if line.spans and #line.spans > 0 then
              ui.print_spans(mid, 1, row_i, line.spans, inner_w)
            end
            if line.hits then
              local screen_y = body_y0 + row_i - 1
              for _, h in ipairs(line.hits) do
                local copy_h = shallow_copy(h)
                copy_h.y = screen_y
                block.cache.hits[#block.cache.hits + 1] = copy_h
              end
            end
          end
        end

        -- Subtle vertical scrollbar when content overflows
        if total_lines > view_h and mid.width >= 10 then
          local bar_x = mid.width
          local thumb_h = math.max(1, math.floor((view_h / total_lines) * view_h + 0.5))
          local max_s = math.max(1, total_lines - view_h)
          local thumb_top = 1 + math.floor((scroll / max_s) * math.max(0, view_h - thumb_h) + 0.5)
          for r = 1, view_h do
            local is_thumb = (r >= thumb_top and r < thumb_top + thumb_h)
            mid:print(bar_x, r, is_thumb and st.scrollbar_thumb("┃") or st.scrollbar("│"))
          end
        end
      end

      if toast_area then
        toast_area:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast))
      end

      hints_area:hints{
        { key = "j/k", label = "move" },
        { key = "←/→", label = "adjust" },
        { key = "Space", label = "toggle" },
        { key = "↵", label = "act" },
        { key = "S", label = "notify Pi" },
        { key = "E", label = "nvim" },
        { key = "^B", label = "rail" },
      }
    end,
  }
end

return M
