-- Rich ANSI-styled scrollable transcript & diff renderer for rex-pi-roam.
-- Uses ONLY semantic Rex terminal-theme styles from lib/ui.lua (zero hardcoded RGB).

local ui = require("rex-pi-roam.lib.ui")

local M = {}

local function seg(text, style)
  return { text = text, style = style or ui.styles.plain }
end

local function empty_line()
  return {}
end

local function span_width(spans)
  local w = 0
  for _, s in ipairs(spans or {}) do
    if s.text and s.text ~= "" then
      w = w + rex.text.width(s.text)
    end
  end
  return w
end

-- Split an overlong UTF-8 string into chunks fitting max_w display columns.
local function split_long_token(token, max_w)
  if rex.text.width(token) <= max_w then return { token } end
  local ok, wrapped = pcall(rex.text.wrap, token, max_w)
  if ok and type(wrapped) == "table" and #wrapped > 0 then
    -- Ensure no wrapped piece still exceeds max_w
    local out = {}
    for _, piece in ipairs(wrapped) do
      if rex.text.width(piece) <= max_w then
        out[#out + 1] = piece
      else
        -- UTF-8 character-level fallback
        local cur = ""
        local cur_w = 0
        for ch in piece:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
          local cw = rex.text.width(ch)
          if cur_w + cw > max_w and cur ~= "" then
            out[#out + 1] = cur
            cur = ch
            cur_w = cw
          else
            cur = cur .. ch
            cur_w = cur_w + cw
          end
        end
        if cur ~= "" then out[#out + 1] = cur end
      end
    end
    return out
  end
  return { token }
end

-- Parse inline Markdown (`code`, **bold**, __bold__, *italic*, [label](url)) into styled segments.
local function parse_inline_md(line, base_style)
  local st = ui.styles
  base_style = base_style or st.plain
  local out = {}
  if not line or line == "" then return out end

  local function emit(txt, style)
    if txt == "" then return end
    local last = out[#out]
    if last and last.style == style then
      last.text = last.text .. txt
    else
      out[#out + 1] = seg(txt, style)
    end
  end

  local n = #line
  local pos = 1
  while pos <= n do
    local ch = line:sub(pos, pos)

    -- Inline `code`
    if ch == "`" then
      local close = line:find("`", pos + 1, true)
      if close and close > pos + 1 then
        emit(line:sub(pos + 1, close - 1), st.code_inline)
        pos = close + 1
      else
        emit("`", base_style)
        pos = pos + 1
      end

    -- Markdown link [label](url)
    elseif ch == "[" then
      local rb = line:find("]", pos + 1, true)
      if rb and line:sub(rb + 1, rb + 1) == "(" then
        local rp = line:find(")", rb + 2, true)
        if rp then
          local label = line:sub(pos + 1, rb - 1)
          local url = line:sub(rb + 2, rp - 1)
          if label ~= "" then emit(label, base_style) end
          if url ~= "" then
            emit(" (", st.dim)
            emit(url, st.link_url)
            emit(")", st.dim)
          end
          pos = rp + 1
        else
          emit("[", base_style)
          pos = pos + 1
        end
      else
        emit("[", base_style)
        pos = pos + 1
      end

    -- Bold **...**
    elseif ch == "*" and line:sub(pos, pos + 1) == "**" then
      local close = line:find("**", pos + 2, true)
      if close and close > pos + 2 then
        emit(line:sub(pos + 2, close - 1), st.bold)
        pos = close + 2
      else
        emit("**", base_style)
        pos = pos + 2
      end

    -- Bold __...__
    elseif ch == "_" and line:sub(pos, pos + 1) == "__" then
      local close = line:find("__", pos + 2, true)
      if close and close > pos + 2 then
        emit(line:sub(pos + 2, close - 1), st.bold)
        pos = close + 2
      else
        emit("__", base_style)
        pos = pos + 2
      end

    -- Italic *...* (must not have space right after opening * or right before closing *)
    elseif ch == "*" and pos < n and line:sub(pos + 1, pos + 1) ~= " " and line:sub(pos + 1, pos + 1) ~= "*" then
      local close = line:find("*", pos + 1, true)
      if close and close > pos + 1 and line:sub(close - 1, close - 1) ~= " " then
        emit(line:sub(pos + 1, close - 1), st.italic)
        pos = close + 1
      else
        emit("*", base_style)
        pos = pos + 1
      end

    else
      -- Advance up to next special delimiter
      local nxt = line:find("[`%*_[]", pos + 1)
      if nxt then
        emit(line:sub(pos, nxt - 1), base_style)
        pos = nxt
      else
        emit(line:sub(pos), base_style)
        break
      end
    end
  end

  return out
end

-- Wrap a styled segment list to max_w columns, prepending first_prefix on line 1
-- and cont_prefix on wrapped continuation lines.
local function wrap_spans(spans, max_w, first_prefix, cont_prefix)
  first_prefix = first_prefix or {}
  cont_prefix = cont_prefix or {}
  local first_w = span_width(first_prefix)
  local cont_w = span_width(cont_prefix)
  local limit1 = math.max(8, max_w - first_w)
  local limitN = math.max(8, max_w - cont_w)

  local lines = {}
  local cur_segs = {}
  local cur_w = 0
  local is_first = true

  local function clone_prefix(pref)
    local dst = {}
    for _, s in ipairs(pref) do dst[#dst + 1] = seg(s.text, s.style) end
    return dst
  end

  local function flush()
    local line = clone_prefix(is_first and first_prefix or cont_prefix)
    for _, s in ipairs(cur_segs) do line[#line + 1] = s end
    lines[#lines + 1] = line
    cur_segs = {}
    cur_w = 0
    is_first = false
  end

  local function append_seg(txt, style)
    if txt == "" then return end
    local last = cur_segs[#cur_segs]
    if last and last.style == style then
      last.text = last.text .. txt
    else
      cur_segs[#cur_segs + 1] = seg(txt, style)
    end
    cur_w = cur_w + rex.text.width(txt)
  end

  -- Tokenize into alternating non-space words and whitespace runs
  for _, sp in ipairs(spans or {}) do
    local txt = sp.text or ""
    local style = sp.style or ui.styles.plain
    local i = 1
    local len = #txt
    while i <= len do
      local ws_s, ws_e = txt:find("^%s+", i)
      local tok, is_ws
      if ws_s then
        tok = txt:sub(ws_s, ws_e)
        is_ws = true
        i = ws_e + 1
      else
        local nw_s, nw_e = txt:find("^%S+", i)
        tok = txt:sub(nw_s, nw_e)
        is_ws = false
        i = nw_e + 1
      end

      local lim = is_first and limit1 or limitN
      local tw = rex.text.width(tok)

      if is_ws then
        -- Drop leading whitespace on freshly wrapped continuation lines
        if cur_w > 0 then
          if cur_w + tw <= lim then
            append_seg(tok, style)
          else
            flush()
          end
        end
      else
        if cur_w > 0 and cur_w + tw > lim then
          flush()
          lim = limitN
        end
        if tw <= lim then
          append_seg(tok, style)
        else
          -- Break overlong word cleanly
          local chunks = split_long_token(tok, lim)
          for ci, chunk in ipairs(chunks) do
            if ci > 1 then flush() end
            append_seg(chunk, style)
          end
        end
      end
    end
  end

  if cur_w > 0 or #lines == 0 then
    flush()
  end
  return lines
end

-- Parse a plain line for @mentions inside user bubbles.
local function style_bubble_line(line)
  local st = ui.styles
  local out = {}
  local pos = 1
  local n = #line
  while pos <= n do
    local s, e = line:find("@[%w%._%-/]+", pos)
    if not s then
      out[#out + 1] = seg(line:sub(pos), st.plain)
      break
    end
    if s > pos then
      out[#out + 1] = seg(line:sub(pos, s - 1), st.plain)
    end
    out[#out + 1] = seg(line:sub(s, e), st.mention)
    pos = e + 1
  end
  if #out == 0 then out[1] = seg("", st.plain) end
  return out
end

-- Render a rounded styled chat bubble (right-aligned for "You", left-aligned for others).
function M.render_bubble(opts)
  local st = ui.styles
  local cw = math.max(28, math.floor(opts.col_width or 76))
  local right_align = opts.right_align == true
  local max_box_w
  if right_align then
    max_box_w = math.min(84, math.max(36, math.floor(cw * 0.65)))
  else
    max_box_w = math.min(96, math.max(36, math.floor(cw * 0.75)))
  end
  max_box_w = math.min(max_box_w, cw - 1)
  local inner_max = math.max(16, max_box_w - 4)

  local border_st = opts.border_style or (right_align and st.user_border or st.other_border)
  local title_st = opts.title_style or (right_align and st.user_hdr or st.other_hdr)
  local sub_st = opts.sub_style or st.timestamp
  local title_txt = opts.title or "You"
  local sub_txt = opts.sub or ""
  local full_hdr_txt = sub_txt ~= "" and (title_txt .. " · " .. sub_txt) or title_txt

  local raw_lines = ui.wrap_lines(opts.text or "", inner_max)
  local mention_lines = {}
  if opts.mentions and #opts.mentions > 0 then
    local mline = "@" .. table.concat(opts.mentions, " @")
    for _, wl in ipairs(ui.wrap_lines(mline, inner_max)) do
      mention_lines[#mention_lines + 1] = wl
    end
  end
  if #raw_lines == 0 and #mention_lines == 0 then raw_lines[1] = "" end

  local hdr_w = rex.text.width(full_hdr_txt)
  local content_w = hdr_w + 2
  for _, l in ipairs(raw_lines) do
    local lw = rex.text.width(l)
    if lw > content_w then content_w = lw end
  end
  for _, l in ipairs(mention_lines) do
    local lw = rex.text.width(l)
    if lw > content_w then content_w = lw end
  end

  local inner_w = math.min(inner_max, math.max(16, content_w))
  local box_w = inner_w + 4
  local pad = right_align and string.rep(" ", math.max(0, cw - box_w)) or ""
  local top_dashes = math.max(1, box_w - 4 - hdr_w - 1)

  local out = {}
  -- Top border: ╭─ You · 14:22 ───╮
  local top_line = {}
  if pad ~= "" then top_line[#top_line + 1] = seg(pad, st.plain) end
  top_line[#top_line + 1] = seg("╭─ ", border_st)
  top_line[#top_line + 1] = seg(title_txt, title_st)
  if sub_txt ~= "" then
    top_line[#top_line + 1] = seg(" · ", st.dim)
    top_line[#top_line + 1] = seg(sub_txt, sub_st)
  end
  top_line[#top_line + 1] = seg(" " .. string.rep("─", top_dashes) .. "╮", border_st)
  out[#out + 1] = top_line

  -- Body lines
  for _, l in ipairs(raw_lines) do
    local lw = rex.text.width(l)
    local rpad = string.rep(" ", math.max(0, inner_w - lw))
    local row = {}
    if pad ~= "" then row[#row + 1] = seg(pad, st.plain) end
    row[#row + 1] = seg("│ ", border_st)
    for _, sp in ipairs(style_bubble_line(l)) do row[#row + 1] = sp end
    if rpad ~= "" then row[#row + 1] = seg(rpad, st.plain) end
    row[#row + 1] = seg(" │", border_st)
    out[#out + 1] = row
  end

  -- Mentions footer inside bubble
  for _, l in ipairs(mention_lines) do
    local lw = rex.text.width(l)
    local rpad = string.rep(" ", math.max(0, inner_w - lw))
    local row = {}
    if pad ~= "" then row[#row + 1] = seg(pad, st.plain) end
    row[#row + 1] = seg("│ ", border_st)
    row[#row + 1] = seg(l, st.mention)
    if rpad ~= "" then row[#row + 1] = seg(rpad, st.plain) end
    row[#row + 1] = seg(" │", border_st)
    out[#out + 1] = row
  end

  -- Bottom border
  local bot = {}
  if pad ~= "" then bot[#bot + 1] = seg(pad, st.plain) end
  bot[#bot + 1] = seg("╰" .. string.rep("─", box_w - 2) .. "╯", border_st)
  out[#out + 1] = bot

  return out
end

-- Render Markdown text into styled segment lines wrapped to col_width.
function M.render_markdown(text, col_width)
  local st = ui.styles
  local cw = math.max(24, math.floor(col_width or 76))
  local out = {}
  if not text or text == "" then return out end
  local s = tostring(text):gsub("\r\n", "\n"):gsub("\r", "\n")

  local in_code = false
  local code_w = math.max(18, cw - 3)
  local box_w = math.min(cw - 2, 112)
  local rule_w = math.min(cw - 2, 96)

  local start = 1
  while true do
    local nl = s:find("\n", start, true)
    local line = nl and s:sub(start, nl - 1) or s:sub(start)

    local fence_lang = line:match("^%s*```(.*)$")
    if fence_lang ~= nil then
      if not in_code then
        in_code = true
        local lang = fence_lang:match("^%s*(.-)%s*$")
        if lang ~= "" then
          local used = 3 + rex.text.width(lang) + 1
          local dashes = math.max(2, box_w - used)
          out[#out + 1] = {
            seg("┌─ ", st.code_fence),
            seg(lang, st.code_lang),
            seg(" " .. string.rep("─", dashes), st.code_fence),
          }
        else
          out[#out + 1] = { seg("┌" .. string.rep("─", math.max(4, box_w - 1)), st.code_fence) }
        end
      else
        in_code = false
        out[#out + 1] = { seg("└" .. string.rep("─", math.max(4, box_w - 1)), st.code_fence) }
      end
    elseif in_code then
      if line == "" then
        out[#out + 1] = { seg("│", st.code_fence) }
      else
        for _, wl in ipairs(ui.wrap_lines(line, code_w)) do
          out[#out + 1] = {
            seg("│ ", st.code_fence),
            seg(wl, st.code_body),
          }
        end
      end
    elseif line:match("^%s*$") then
      out[#out + 1] = empty_line()
    elseif line:match("^%s*[%-%*_=][%-%*_=][%-%*_=]+%s*$") then
      out[#out + 1] = { seg(string.rep("─", rule_w), st.divider) }
    else
      local hashes, htext = line:match("^%s*(#+)%s+(.*)$")
      if hashes then
        local lvl = #hashes
        local hst = (lvl == 1 and st.h1) or (lvl == 2 and st.h2) or st.h3
        local prefix_txt = (lvl == 1 and "━━ ") or (lvl == 2 and "▸ ") or "▪ "
        local clean = htext:gsub("%*%*([^%*]+)%*%*", "%1"):gsub("__([^_]+)__", "%1")
        local wrapped = wrap_spans({ seg(clean, hst) }, cw, { seg(prefix_txt, hst) }, { seg(string.rep(" ", rex.text.width(prefix_txt)), hst) })
        for _, wl in ipairs(wrapped) do out[#out + 1] = wl end
      else
        local qtext = line:match("^%s*>%s?(.*)$")
        if qtext then
          local spans = parse_inline_md(qtext, st.quote_text)
          local wrapped = wrap_spans(spans, cw, { seg("▎ ", st.quote_bar) }, { seg("▎ ", st.quote_bar) })
          for _, wl in ipairs(wrapped) do out[#out + 1] = wl end
        else
          local bindent, btext = line:match("^(%s*)[%-%*%+]%s+(.*)$")
          if btext then
            local pad = string.rep(" ", math.min(8, #bindent))
            local spans = parse_inline_md(btext, st.plain)
            local wrapped = wrap_spans(spans, cw, { seg(pad, st.plain), seg("• ", st.bullet) }, { seg(pad .. "  ", st.plain) })
            for _, wl in ipairs(wrapped) do out[#out + 1] = wl end
          else
            local nindent, num, ntext = line:match("^(%s*)(%d+[%.%)])%s+(.*)$")
            if ntext then
              local pad = string.rep(" ", math.min(8, #nindent))
              local ptxt = num .. " "
              local spans = parse_inline_md(ntext, st.plain)
              local wrapped = wrap_spans(spans, cw, { seg(pad, st.plain), seg(ptxt, st.bullet) }, { seg(pad .. string.rep(" ", #ptxt), st.plain) })
              for _, wl in ipairs(wrapped) do out[#out + 1] = wl end
            else
              local spans = parse_inline_md(line, st.plain)
              local wrapped = wrap_spans(spans, cw)
              for _, wl in ipairs(wrapped) do out[#out + 1] = wl end
            end
          end
        end
      end
    end

    if not nl then break end
    start = nl + 1
  end

  if in_code then
    out[#out + 1] = { seg("└" .. string.rep("─", math.max(4, box_w - 1)), st.code_fence) }
  end
  return out
end

-- Build a styled compact tool-run ticker line.
local function build_tool_ticker_lines(tool_names, total_ms, has_error, col_width)
  local st = ui.styles
  local count = #tool_names
  if count == 0 then return {} end

  local shown = {}
  local seen = {}
  local unique_count = 0
  for _, n in ipairs(tool_names) do
    if not seen[n] then
      seen[n] = true
      unique_count = unique_count + 1
      if #shown < 4 then shown[#shown + 1] = n end
    end
  end

  local spans = {
    seg(has_error and "✕ " or "✓ ", has_error and st.tool_err or st.tool_ok),
    seg(string.format("Ran %d tool%s (", count, count == 1 and "" or "s"), st.tool_dim),
  }
  for idx, nm in ipairs(shown) do
    if idx > 1 then spans[#spans + 1] = seg(", ", st.tool_dim) end
    spans[#spans + 1] = seg(nm, st.tool_name)
  end
  if unique_count > 4 then
    spans[#spans + 1] = seg(", …", st.tool_dim)
  end
  local dur = ui.format_duration(total_ms)
  spans[#spans + 1] = seg(")" .. (dur ~= "" and (" · " .. dur) or ""), st.tool_dim)

  return wrap_spans(spans, col_width, { seg("  ", st.plain) }, { seg("    ", st.plain) })
end

local function push_all(dst, src, hit)
  for _, item in ipairs(src) do
    if hit and item.hit == nil then
      item.hit = hit
    end
    dst[#dst + 1] = item
  end
end

local function centered_marker(text, style, col_width, hit)
  local w = rex.text.width(text)
  local pad = math.max(0, math.floor((col_width - w) / 2))
  local line
  if pad > 0 then
    line = { seg(string.rep(" ", pad), ui.styles.plain), seg(text, style) }
  else
    line = { seg(text, style) }
  end
  if hit then line.hit = hit end
  return line
end

local function line_plain_text(line)
  local parts = {}
  for _, sp in ipairs(line or {}) do
    if sp.text then parts[#parts + 1] = sp.text end
  end
  return table.concat(parts)
end

local function join_local_path(folder, rel)
  if not rel or rel == "" then return "" end
  if rel:sub(1, 1) == "/" then return rel end
  if not folder or folder == "" then return rel end
  if folder:sub(-1) == "/" then return folder .. rel end
  return folder .. "/" .. rel
end

local function make_path_checker()
  local cache = {}
  local home = os.getenv("HOME") or ""
  return function(raw_path)
    if not raw_path or raw_path == "" then return nil end
    local p = raw_path
    -- Strip trailing punctuation and line/col suffixes (:123, #L10-L20)
    p = p:gsub("[,;:%.%)%]`\"']+$", "")
    p = p:gsub("#L%d+.*$", "")
    p = p:gsub(":%d+:%d+$", "")
    p = p:gsub(":%d+$", "")
    p = p:gsub("[,;:%.%)%]`\"']+$", "")
    if p:sub(1, 2) == "~/" and home ~= "" then
      p = home .. p:sub(2)
    end
    if p:sub(1, 1) ~= "/" or #p < 3 then return nil end
    if cache[p] ~= nil then
      return cache[p] and p or nil
    end
    local f = io.open(p, "r")
    if f then
      -- Reject directories if read(0) or heuristic? In macOS/Linux io.open succeeds on dirs too;
      -- quick check: f:read(0) returns "" on regular files and nil on directories.
      local is_file = (f:read(0) ~= nil)
      f:close()
      cache[p] = is_file
      return is_file and p or nil
    end
    cache[p] = false
    return nil
  end
end

local function attach_file_hits(lines_slice, check_file, mention_paths, base_folder)
  for _, line in ipairs(lines_slice) do
    if line.hit == nil and #line > 0 then
      local txt = line_plain_text(line)
      local found_path = nil

      -- 1. Check explicit @mentioned file targets first
      if mention_paths then
        for _, mt in ipairs(mention_paths) do
          if mt.label and txt:find("@" .. mt.label, 1, true) then
            local cand = mt.path or join_local_path(base_folder, mt.label)
            local okp = check_file(cand)
            if okp then
              found_path = okp
              break
            end
          end
        end
      end

      -- 2. Scan for absolute local paths (/Users/..., /tmp/..., /opt/..., /var/..., /etc/..., ~/...)
      if not found_path then
        for cand in txt:gmatch("([~/][%w%._%-%+/]+)") do
          if cand:sub(1, 2) == "~/" or cand:find("^/Users/") or cand:find("^/tmp/") or cand:find("^/opt/") or cand:find("^/var/") or cand:find("^/etc/") or cand:find("^/private/") then
            local okp = check_file(cand)
            if okp then
              found_path = okp
              break
            end
          end
        end
      end

      if found_path then
        line.hit = { kind = "file", path = found_path }
      end
    end
  end
end

-- Build the complete styled line array for Chat mode.
function M.build_chat_lines(opts)
  local st = ui.styles
  local data = opts.data
  local entries = opts.entries or {}
  local optimistic = opts.optimistic
  local detail_level = opts.detail_level or 2
  local col_width = math.max(32, math.min(144, (opts.col_width or 76) - 2))

  if not data and not optimistic then return {} end
  data = data or {}
  local live = data.live or {}
  local lines = {}
  local check_file = make_path_checker()
  local base_folder = data.location and data.location.folder or nil

  -- Track step indices matching lib/modal.lua's build_steps_list()
  local step_count = 0
  local seen_call_ids = {}
  local function note_assistant_calls(ent)
    local first_idx = nil
    if type(ent.toolCalls) == "table" then
      for _, tc in ipairs(ent.toolCalls) do
        step_count = step_count + 1
        if not first_idx then first_idx = step_count end
        local cid = tostring(tc.id or "")
        if cid ~= "" then seen_call_ids[cid] = step_count end
      end
    end
    return first_idx
  end
  local function note_tool_result(ent)
    local cid = tostring(ent.toolCallId or "")
    if cid ~= "" and seen_call_ids[cid] then
      return seen_call_ids[cid]
    end
    step_count = step_count + 1
    if cid ~= "" then seen_call_ids[cid] = step_count end
    return step_count
  end

  -- Top edge marker
  local edge
  if opts.loading_earlier then
    edge = "Loading earlier messages…"
  elseif opts.has_earlier then
    edge = "↑ Earlier messages (press E to load)"
  else
    edge = "Start of conversation"
  end
  lines[#lines + 1] = centered_marker(edge, st.marker, col_width)
  lines[#lines + 1] = empty_line()

  local function push_assistant_text_and_err(e)
    if e.text and e.text ~= "" then
      local md_lines = M.render_markdown(e.text, col_width)
      attach_file_hits(md_lines, check_file, nil, base_folder)
      push_all(lines, md_lines)
      local ts = ui.format_clock(e.timestamp)
      local foot_parts = {}
      if ts ~= "" then foot_parts[#foot_parts + 1] = ts end
      if detail_level >= 3 and e.durationMs and e.durationMs > 0 then
        foot_parts[#foot_parts + 1] = ui.format_duration(e.durationMs)
      end
      if detail_level >= 4 and e.model and e.model ~= "" then
        foot_parts[#foot_parts + 1] = e.model
      end
      if #foot_parts > 0 then
        lines[#lines + 1] = { seg("  " .. table.concat(foot_parts, " · "), st.timestamp) }
      end
      lines[#lines + 1] = empty_line()
    end
    if e.errorMessage and e.errorMessage ~= "" then
      for _, wl in ipairs(ui.wrap_lines("⚠ Error: " .. e.errorMessage, col_width)) do
        lines[#lines + 1] = { seg(wl, st.error_banner) }
      end
      lines[#lines + 1] = empty_line()
    end
  end

  local function build_entry_mention_paths(e)
    local mpaths = {}
    for _, mt in ipairs(e.mentionTargets or {}) do
      if mt and mt.label then
        mpaths[#mpaths + 1] = { label = mt.label, path = mt.path }
      end
    end
    for _, lbl in ipairs(e.mentions or {}) do
      if type(lbl) == "string" and lbl ~= "" then
        mpaths[#mpaths + 1] = { label = lbl, path = nil }
      end
    end
    return #mpaths > 0 and mpaths or nil
  end

  local i = 1
  while i <= #entries do
    local e = entries[i]
    if e.role == "user" then
      local blines = M.render_bubble({
        title = "You",
        sub = ui.format_clock(e.timestamp),
        text = e.text or "",
        mentions = e.mentions,
        col_width = col_width,
        right_align = true,
      })
      attach_file_hits(blines, check_file, build_entry_mention_paths(e), base_folder)
      push_all(lines, blines)
      lines[#lines + 1] = empty_line()
      i = i + 1

    elseif e.role == "chat" or e.role == "subagent" then
      local tag = (e.role == "chat")
        and ("Chat · " .. (e.authorName or ""))
        or ("Subagent · " .. (e.authorName or ""))
      local blines = M.render_bubble({
        title = tag,
        sub = ui.format_clock(e.timestamp),
        text = e.text or "",
        mentions = e.mentions,
        col_width = col_width,
        right_align = false,
      })
      attach_file_hits(blines, check_file, build_entry_mention_paths(e), base_folder)
      push_all(lines, blines)
      lines[#lines + 1] = empty_line()
      i = i + 1

    elseif e.role == "marker" then
      local mhit = nil
      if e.kind == "pi.compaction" or e.kind == "pi.reset" then
        mhit = {
          kind = "compaction",
          entry_id = e.id,
          label = e.label or "Context compacted",
          text = (e.text and e.text ~= "" and e.text) or (e.reason and e.reason ~= "" and e.reason) or "",
        }
      end
      lines[#lines + 1] = centered_marker("── " .. (e.label or "Marker") .. " ──", st.marker, col_width, mhit)
      lines[#lines + 1] = empty_line()
      i = i + 1

    elseif (detail_level == 2 or detail_level == 3)
      and ((e.role == "assistant" and e.toolCalls and #e.toolCalls > 0 and (not e.text or e.text == "") and (not e.errorMessage or e.errorMessage == "") and (detail_level < 3 or not e.thinking or e.thinking == ""))
        or e.role == "tool")
    then
      local tool_names = {}
      local total_ms = 0
      local tool_errors = {}
      local run_step_idx = nil
      while i <= #entries do
        local cur = entries[i]
        if cur.role == "assistant"
          and cur.toolCalls and #cur.toolCalls > 0
          and (not cur.text or cur.text == "")
          and (not cur.errorMessage or cur.errorMessage == "")
          and (detail_level < 3 or not cur.thinking or cur.thinking == "")
        then
          local first_s = note_assistant_calls(cur)
          if not run_step_idx then run_step_idx = first_s end
          for _, tc in ipairs(cur.toolCalls) do
            tool_names[#tool_names + 1] = tc.name or "tool"
          end
          i = i + 1
        elseif cur.role == "tool" then
          local s_idx = note_tool_result(cur)
          if not run_step_idx then run_step_idx = s_idx end
          if #tool_names == 0 then
            tool_names[#tool_names + 1] = cur.toolName or "tool"
          end
          total_ms = total_ms + (tonumber(cur.durationMs) or 0)
          if cur.isError then
            local msg = (cur.text or ""):gsub("%s+", " "):sub(1, math.max(20, col_width - 16))
            tool_errors[#tool_errors + 1] = { name = cur.toolName or "tool", msg = msg, step_idx = s_idx }
          end
          i = i + 1
        else
          break
        end
      end
      local steps_hit = { kind = "steps", step_idx = run_step_idx or math.max(1, step_count) }
      push_all(lines, build_tool_ticker_lines(tool_names, total_ms, #tool_errors > 0, col_width), steps_hit)
      for _, te in ipairs(tool_errors) do
        local err_line = {
          seg("  ✕ ", st.tool_err),
          seg(te.name, st.tool_name),
          seg(": " .. te.msg, st.err),
        }
        err_line.hit = { kind = "steps", step_idx = te.step_idx or steps_hit.step_idx }
        lines[#lines + 1] = err_line
      end
      lines[#lines + 1] = empty_line()

    elseif e.role == "assistant" then
      local first_s = note_assistant_calls(e)
      if detail_level >= 3 and e.thinking and e.thinking ~= "" then
        lines[#lines + 1] = { seg("  ┄ Thought ┄", st.thinking_hdr) }
        for _, wl in ipairs(ui.wrap_lines(e.thinking, col_width - 4)) do
          lines[#lines + 1] = { seg("  " .. wl, st.thinking) }
        end
        lines[#lines + 1] = empty_line()
      end

      if e.toolCalls and #e.toolCalls > 0 and detail_level >= 2 then
        if detail_level >= 4 then
          for tc_i, tc in ipairs(e.toolCalls) do
            local tc_step = (first_s or 1) + tc_i - 1
            local hdr_l = {
              seg("  ▸ ", st.tool_dim),
              seg(tostring(tc.name or "tool"), st.tool_name),
            }
            hdr_l.hit = { kind = "steps", step_idx = tc_step }
            lines[#lines + 1] = hdr_l
            if tc.arguments then
              local encoded = tostring(rex.json.encode(tc.arguments) or "")
              for _, wl in ipairs(ui.wrap_lines(encoded:sub(1, 400), col_width - 6)) do
                lines[#lines + 1] = { seg("    " .. wl, st.dim) }
              end
            end
          end
          lines[#lines + 1] = empty_line()
          push_assistant_text_and_err(e)
          i = i + 1
        else
          local tool_names = {}
          local total_ms = 0
          local tool_errors = {}
          for _, tc in ipairs(e.toolCalls) do
            tool_names[#tool_names + 1] = tc.name or "tool"
          end
          local j = i + 1
          while j <= #entries and entries[j].role == "tool" do
            local tr = entries[j]
            local s_idx = note_tool_result(tr)
            total_ms = total_ms + (tonumber(tr.durationMs) or 0)
            if tr.isError then
              local msg = (tr.text or ""):gsub("%s+", " "):sub(1, math.max(20, col_width - 16))
              tool_errors[#tool_errors + 1] = { name = tr.toolName or "tool", msg = msg, step_idx = s_idx }
            end
            j = j + 1
          end
          local steps_hit = { kind = "steps", step_idx = first_s or math.max(1, step_count) }
          push_all(lines, build_tool_ticker_lines(tool_names, total_ms, #tool_errors > 0, col_width), steps_hit)
          for _, te in ipairs(tool_errors) do
            local err_line = {
              seg("  ✕ ", st.tool_err),
              seg(te.name, st.tool_name),
              seg(": " .. te.msg, st.err),
            }
            err_line.hit = { kind = "steps", step_idx = te.step_idx or steps_hit.step_idx }
            lines[#lines + 1] = err_line
          end
          lines[#lines + 1] = empty_line()
          push_assistant_text_and_err(e)
          i = j
        end
      else
        push_assistant_text_and_err(e)
        i = i + 1
      end

    elseif e.role == "tool" then
      local s_idx = note_tool_result(e)
      if detail_level >= 4 then
        local status = e.status or (e.isError and "error" or "done")
        local icon = (status == "error" and "✕")
          or ((status == "interrupted" or status == "cancelled") and "◌")
          or "✓"
        local icon_st = (status == "error" and st.tool_err)
          or ((status == "interrupted" or status == "cancelled") and st.warn)
          or st.tool_ok
        local dur = ui.format_duration(e.durationMs)
        local ncalls = type(e.nestedCalls) == "table" and #e.nestedCalls or 0
        local meta = {}
        if dur ~= "" then meta[#meta + 1] = dur end
        if ncalls > 0 then meta[#meta + 1] = tostring(ncalls) .. " call" .. (ncalls == 1 and "" or "s") end
        if status == "interrupted" or status == "cancelled" then meta[#meta + 1] = status end
        local tool_hdr = {
          seg("  " .. icon .. " ", icon_st),
          seg(e.toolName or "tool", st.tool_name),
          seg(#meta > 0 and (" (" .. table.concat(meta, " · ") .. ")") or "", st.tool_dim),
        }
        tool_hdr.hit = { kind = "steps", step_idx = s_idx }
        lines[#lines + 1] = tool_hdr
        if e.text and e.text ~= "" then
          local wrapped = ui.wrap_lines(e.text, col_width - 6)
          local cap = math.min(#wrapped, 12)
          for k = 1, cap do
            lines[#lines + 1] = { seg("    " .. wrapped[k], e.isError and st.err or st.dim) }
          end
          if #wrapped > cap then
            lines[#lines + 1] = { seg("    … (" .. tostring(#wrapped - cap) .. " more lines)", st.dim) }
          end
        end
        lines[#lines + 1] = empty_line()
      elseif detail_level >= 2 and e.isError then
        local msg = (e.text or ""):gsub("%s+", " "):sub(1, math.max(20, col_width - 16))
        local err_line = {
          seg("  ✕ ", st.tool_err),
          seg(e.toolName or "tool", st.tool_name),
          seg(" failed: " .. msg, st.err),
        }
        err_line.hit = { kind = "steps", step_idx = s_idx }
        lines[#lines + 1] = err_line
        lines[#lines + 1] = empty_line()
      end
      i = i + 1
    else
      i = i + 1
    end
  end

  -- Optimistic just-sent user message
  if optimistic then
    push_all(lines, M.render_bubble({
      title = "You",
      sub = "Sending…",
      sub_style = st.sending,
      border_style = st.sending,
      text = optimistic.text or "",
      col_width = col_width,
      right_align = true,
    }))
    lines[#lines + 1] = empty_line()
  end

  -- Live streaming state + animated spinner
  local is_busy = live.busy == true
  local has_activity = is_busy or live.compacting == true or optimistic ~= nil
  if has_activity then
    local frames = ui.SPINNER_FRAMES
    local spin = frames[((opts.spinner_idx or 1) - 1) % #frames + 1]
    local start_sec = opts.busy_started_at or os.time()
    if live.startedAt and type(live.startedAt) == "number" and live.startedAt > 0 then
      start_sec = math.floor(live.startedAt / 1000)
    end
    local elapsed = math.max(0, os.time() - start_sec)
    local elapsed_str = elapsed > 0 and (" " .. ui.format_elapsed(elapsed)) or ""

    local status_label
    if live.compacting then
      status_label = "Compacting context…"
    elseif live.activeTools and #live.activeTools > 0 then
      local tnames = {}
      for _, t in ipairs(live.activeTools) do tnames[#tnames + 1] = t.name or "tool" end
      status_label = "Running " .. table.concat(tnames, ", ") .. "…"
    elseif live.work and live.work.step then
      local sk = live.work.step.kind
      if sk == "tools" and live.work.step.names and #live.work.step.names > 0 then
        status_label = "Running " .. table.concat(live.work.step.names, ", ") .. "…"
      elseif sk == "thinking" then
        status_label = "Thinking…"
      elseif sk == "compacting" then
        status_label = "Compacting context…"
      else
        status_label = "Working…"
      end
    elseif live.streamingThinking and live.streamingThinking ~= "" and (not live.streamingText or live.streamingText == "") then
      status_label = "Thinking…"
    elseif not is_busy and optimistic then
      status_label = "Sending…"
    else
      status_label = "Working…"
    end

    if live.streamingThinking and live.streamingThinking ~= "" and detail_level >= 2 then
      local tlines = ui.wrap_lines(live.streamingThinking, col_width - 4)
      local start_i = detail_level >= 3 and 1 or math.max(1, #tlines - 4)
      lines[#lines + 1] = { seg("  ┄ Thinking ┄", st.thinking_hdr) }
      for j = start_i, #tlines do
        lines[#lines + 1] = { seg("  " .. tlines[j], st.thinking) }
      end
      lines[#lines + 1] = empty_line()
    end

    if live.streamingText and live.streamingText ~= "" then
      push_all(lines, M.render_markdown(live.streamingText, col_width))
      lines[#lines + 1] = empty_line()
    end

    lines[#lines + 1] = {
      seg(spin .. " " .. status_label, st.spinner),
      seg(elapsed_str, st.dim),
    }
    if live.nestedTools and #live.nestedTools > 0 and detail_level >= 2 then
      local start_n = math.max(1, #live.nestedTools - 4)
      for ni = start_n, #live.nestedTools do
        local nt = live.nestedTools[ni]
        local nst = nt.status or "running"
        local nic, nst_s
        if nst == "done" then nic, nst_s = "✓", st.tool_ok
        elseif nst == "error" then nic, nst_s = "✕", st.tool_err
        else nic, nst_s = spin, st.spinner end
        lines[#lines + 1] = {
          seg("    " .. nic .. " ", nst_s),
          seg(tostring(nt.name or "tool"), st.tool_name),
          seg(nt.summary and nt.summary.durationMs and (" · " .. ui.format_duration(nt.summary.durationMs)) or "", st.dim),
        }
      end
    end
    lines[#lines + 1] = empty_line()
  end

  if live.runFailure then
    local fmsg = "⚠ Run ended: " .. tostring(live.runFailure.reason or "failed")
      .. (live.runFailure.detail and (" — " .. tostring(live.runFailure.detail)) or "")
    for _, wl in ipairs(ui.wrap_lines(fmsg, col_width)) do
      lines[#lines + 1] = { seg(wl, st.error_banner) }
    end
    lines[#lines + 1] = empty_line()
  end

  if live.queued and #live.queued > 0 then
    for idx, q in ipairs(live.queued) do
      local sub = tostring(q.mode or "steer") .. (idx == #live.queued and " · W to withdraw" or "")
      push_all(lines, M.render_bubble({
        title = "Queued",
        sub = sub,
        title_style = st.sending,
        sub_style = st.dim,
        border_style = st.sending,
        text = tostring(q.text or ""),
        col_width = col_width,
        right_align = true,
      }))
      lines[#lines + 1] = empty_line()
    end
  end

  return lines
end

-- Build styled detail lines for the Floating Steps Inspector modal (`lib/modal.lua`).
function M.build_step_detail_lines(step, col_width)
  local st = ui.styles
  local cw = math.max(28, math.floor(col_width or 76) - 2)
  local lines = {}
  if not step then
    lines[1] = { seg("Select a tool step above to inspect its input, nested calls, output, and diagnostics.", st.dim) }
    return lines
  end

  local status = step.status or "done"
  local s_icon, s_st
  if status == "done" then s_icon, s_st = "✓ done", st.tool_ok
  elseif status == "error" then s_icon, s_st = "✕ error", st.tool_err
  elseif status == "interrupted" then s_icon, s_st = "◌ interrupted", st.warn_bold
  elseif status == "cancelled" then s_icon, s_st = "◌ cancelled", st.warn
  else s_icon, s_st = "⠋ running", st.spinner end

  local hdr_spans = {
    seg(tostring(step.name or "tool"), st.tool_name),
    seg("  ", st.plain),
    seg(s_icon, s_st),
  }
  local dur = ui.format_duration(step.durationMs)
  if dur ~= "" then
    hdr_spans[#hdr_spans + 1] = seg("  · " .. dur, st.dim)
  end
  if step.callId and step.callId ~= "" then
    hdr_spans[#hdr_spans + 1] = seg("  #" .. tostring(step.callId):sub(-8), st.dim)
  end
  lines[#lines + 1] = hdr_spans
  lines[#lines + 1] = empty_line()

  -- 1. Input / Script
  local is_codemode = (step.name == "codemode") and type(step.arguments) == "table" and type(step.arguments.code) == "string"
  lines[#lines + 1] = { seg(is_codemode and "▸ Script" or "▸ Input", st.h2) }
  if is_codemode then
    local fenced = "```js\n" .. step.arguments.code .. "\n```"
    push_all(lines, M.render_markdown(fenced, cw))
  elseif step.arguments ~= nil then
    local pretty = ui.pretty_json(step.arguments)
    for _, wl in ipairs(ui.wrap_lines(pretty, cw - 2)) do
      lines[#lines + 1] = { seg("  " .. wl, st.code_body) }
    end
  else
    lines[#lines + 1] = { seg("  (no input arguments)", st.dim) }
  end
  lines[#lines + 1] = empty_line()

  -- 2. Nested calls (committed codemode calls + live nestedTools)
  local nested = step.nestedCalls or {}
  if #nested > 0 then
    lines[#lines + 1] = { seg("▸ Nested Calls (" .. tostring(#nested) .. ")", st.h2) }
    for idx, nc in ipairs(nested) do
      local nst = nc.status or "done"
      local nic, nst_s
      if nst == "done" then nic, nst_s = "✓", st.tool_ok
      elseif nst == "error" then nic, nst_s = "✕", st.tool_err
      elseif nst == "parked" then nic, nst_s = "⏸", st.warn
      else nic, nst_s = "⠋", st.spinner end
      local ndur = ui.format_duration(nc.durationMs)
      local row_spans = {
        seg("  " .. nic .. " ", nst_s),
        seg(tostring(nc.name or "call"), st.tool_name),
      }
      if ndur ~= "" then
        row_spans[#row_spans + 1] = seg(" · " .. ndur, st.dim)
      end
      if nc.subject and type(nc.subject) == "table" then
        local s_hint = nc.subject.path or nc.subject.name or nc.subject.title or nc.subject.session or nc.subject.thing
        if s_hint then
          row_spans[#row_spans + 1] = seg(" · " .. tostring(s_hint), st.link)
        end
      elseif type(nc.subject) == "string" and nc.subject ~= "" then
        row_spans[#row_spans + 1] = seg(" · " .. nc.subject, st.link)
      end
      lines[#lines + 1] = row_spans

      local arg_str = nc.args
      if type(arg_str) == "table" then arg_str = ui.pretty_json(arg_str) end
      if type(arg_str) == "string" and arg_str ~= "" and arg_str ~= "{}" then
        local flat = arg_str:gsub("%s+", " ")
        for _, wl in ipairs(ui.wrap_lines(flat:sub(1, 240), cw - 6)) do
          lines[#lines + 1] = { seg("      " .. wl, st.dim) }
        end
      end
      if nc.error and nc.error ~= "" then
        for _, wl in ipairs(ui.wrap_lines("Error: " .. tostring(nc.error), cw - 6)) do
          lines[#lines + 1] = { seg("      " .. wl, st.err) }
        end
      elseif nc.output and nc.output ~= "" then
        local out_lines = ui.wrap_lines(tostring(nc.output), cw - 6)
        local cap = math.min(#out_lines, 6)
        for oi = 1, cap do
          lines[#lines + 1] = { seg("      " .. out_lines[oi], st.dim) }
        end
        if #out_lines > cap then
          lines[#lines + 1] = { seg("      … (" .. tostring(#out_lines - cap) .. " more lines)", st.dim) }
        end
      end
      if idx < #nested then
        lines[#lines + 1] = empty_line()
      end
    end
    lines[#lines + 1] = empty_line()
  end

  -- 3. Output
  lines[#lines + 1] = { seg("▸ Output", st.h2) }
  if step.output and step.output ~= "" then
    local out_st = (status == "error") and st.err or st.plain
    for _, wl in ipairs(ui.wrap_lines(tostring(step.output), cw - 2)) do
      lines[#lines + 1] = { seg("  " .. wl, out_st) }
    end
  else
    lines[#lines + 1] = { seg(status == "running" and "  (running…)" or "  (no output)", st.dim) }
  end
  lines[#lines + 1] = empty_line()

  -- 4. Diagnostics / Errors
  local diags = step.diagnostics or {}
  if #diags > 0 then
    lines[#lines + 1] = { seg("▸ Diagnostics (" .. tostring(#diags) .. ")", st.h2) }
    for _, d in ipairs(diags) do
      local code = type(d) == "table" and (d.code or d.kind or "diag") or "info"
      local msg = type(d) == "table" and (d.message or d.detail or d.text or ui.pretty_json(d)) or tostring(d)
      local d_st = (code == "interrupted" or code == "aborted" or code == "abandoned") and st.warn_bold or st.err_bold
      lines[#lines + 1] = {
        seg("  [" .. tostring(code) .. "] ", d_st),
        seg(tostring(msg), st.plain),
      }
    end
    lines[#lines + 1] = empty_line()
  end

  return lines
end

-- Build syntax-colored unified diff lines for Changes view.
function M.build_diff_lines(patch_text)
  local st = ui.styles
  local lines = {}
  if not patch_text or patch_text == "" then return lines end
  local s = tostring(patch_text):gsub("\r\n", "\n"):gsub("\r", "\n")
  local num = 0
  local start = 1
  while true do
    local nl = s:find("\n", start, true)
    local raw = nl and s:sub(start, nl - 1) or s:sub(start)
    num = num + 1
    local lno = string.format("%4d ", num)
    local line_st = st.plain
    if raw:sub(1, 2) == "@@" then
      line_st = st.diff_hunk
    elseif raw:sub(1, 4) == "diff" or raw:sub(1, 5) == "index" or raw:sub(1, 3) == "+++" or raw:sub(1, 3) == "---" then
      line_st = st.diff_hdr
    elseif raw:sub(1, 1) == "+" then
      line_st = st.diff_add
    elseif raw:sub(1, 1) == "-" then
      line_st = st.diff_del
    end
    lines[#lines + 1] = {
      seg(lno, st.dim),
      seg(raw, line_st),
    }
    if not nl then break end
    start = nl + 1
  end
  return lines
end

-- Scrollable styled-line viewport widget.
local View = {}
View.__index = View

function M.new(opts)
  opts = opts or {}
  return setmetatable({
    lines = {},
    scroll_offset = 0,
    follow_tail = opts.follow_tail ~= false,
    visible_height = 20,
    last_width = 0,
  }, View)
end

function View:set_width(w)
  local nw = math.max(0, math.floor(tonumber(w) or 0))
  if self.last_width ~= nw then
    self.last_width = nw
    return true
  end
  return false
end

function View:max_offset()
  return math.max(0, #self.lines - math.max(1, self.visible_height))
end

function View:set_lines(lines, force_bottom)
  self.lines = lines or {}
  if force_bottom or self.follow_tail then
    self.follow_tail = true
    self.scroll_offset = self:max_offset()
  else
    self.scroll_offset = math.max(0, math.min(self.scroll_offset, self:max_offset()))
  end
end

function View:scroll_by(delta)
  local max_off = self:max_offset()
  local next_off = math.max(0, math.min(max_off, self.scroll_offset + delta))
  self.scroll_offset = next_off
  if delta < 0 and next_off < max_off then
    self.follow_tail = false
  elseif next_off >= max_off then
    self.follow_tail = true
  end
end

function View:scroll_top()
  self.scroll_offset = 0
  if self:max_offset() > 0 then
    self.follow_tail = false
  end
end

function View:scroll_bottom()
  self.follow_tail = true
  self.scroll_offset = self:max_offset()
end

function View:handle_key(ev)
  local k, ch = ui.key_match(ev)
  local half = math.max(4, math.floor(self.visible_height / 2))
  local page = math.max(6, self.visible_height - 2)

  if ch == "j" or k == "down" then
    self:scroll_by(1)
    return true
  elseif ch == "k" or k == "up" then
    self:scroll_by(-1)
    return true
  elseif k == "pagedown" or k == "page_down" or k == "ctrl+f" or (ev and ev.ctrl and k == "f") then
    self:scroll_by(page)
    return true
  elseif k == "pageup" or k == "page_up" or k == "ctrl+b" or (ev and ev.ctrl and k == "b") then
    self:scroll_by(-page)
    return true
  elseif k == "ctrl+d" or (ev and ev.ctrl and k == "d") then
    self:scroll_by(half)
    return true
  elseif k == "ctrl+u" or (ev and ev.ctrl and k == "u") then
    self:scroll_by(-half)
    return true
  elseif ch == "g" or k == "home" then
    self:scroll_top()
    return true
  elseif ch == "G" or k == "end" then
    self:scroll_bottom()
    return true
  end
  return false
end

function View:hit_at(rel_y)
  local ry = math.floor(tonumber(rel_y) or 0)
  if ry < 1 or ry > (self.visible_height or 0) then return nil end
  local idx = (self.scroll_offset or 0) + ry
  local line = self.lines[idx]
  if line and type(line.hit) == "table" then
    return line.hit
  end
  return nil
end

function View:plain_text()
  local out = {}
  for i, line in ipairs(self.lines) do
    local parts = {}
    for _, sp in ipairs(line) do
      if sp.text then parts[#parts + 1] = sp.text end
    end
    out[i] = table.concat(parts)
  end
  return table.concat(out, "\n")
end

function View:draw(frame)
  local h = frame.height
  local w = frame.width
  if h <= 0 or w <= 0 then return end

  self.visible_height = h
  self.last_width = w
  local total = #self.lines
  local max_off = math.max(0, total - h)
  if self.follow_tail then
    self.scroll_offset = max_off
  else
    self.scroll_offset = math.max(0, math.min(self.scroll_offset, max_off))
  end

  local show_sb = total > h and w >= 12
  local content_max_x = show_sb and (w - 1) or w

  for row = 1, h do
    local idx = self.scroll_offset + row
    local line = self.lines[idx]
    if line and #line > 0 then
      ui.print_spans(frame, 1, row, line, content_max_x)
    end
  end

  -- Subtle 1-column scrollbar on the right edge when overflowing
  if show_sb then
    local st = ui.styles
    local thumb_h = math.max(1, math.floor((h * h) / total + 0.5))
    local track_range = math.max(1, h - thumb_h)
    local thumb_top = 1 + math.floor((self.scroll_offset / math.max(1, max_off)) * track_range + 0.5)
    local thumb_bot = math.min(h, thumb_top + thumb_h - 1)
    for row = 1, h do
      if row >= thumb_top and row <= thumb_bot then
        frame:print(w, row, st.scrollbar_thumb("┃"))
      else
        frame:print(w, row, st.scrollbar("│"))
      end
    end
  end
end

return M
