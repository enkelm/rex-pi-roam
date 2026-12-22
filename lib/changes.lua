-- Pi Roam Changes / Git Review custom Lua block (com.enkelm.piroam.changes)
-- Connects to Pi Roam's `Vcs` contract for branch/stack status, changed files,
-- unified diffs, and review comments (including Send to Pi).

local bridge = require("rex-pi-roam.lib.bridge")
local hub = require("rex-pi-roam.lib.hub")
local transcript = require("rex-pi-roam.lib.transcript")
local ui = require("rex-pi-roam.lib.ui")

local M = {}

local function set_diff_text(block, text)
  block.cache.diff_view:set_lines(transcript.build_diff_lines(text), false)
  block.cache.diff_view:scroll_top()
end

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

local function load_selected_patch(block)
  local data = block.cache.data or {}
  local files = data.files or {}
  local f = files[block.cache.selected or 1]
  if not f then
    set_diff_text(block, data.error or "No uncommitted changes.")
    block:redraw()
    return
  end
  if f.binary then
    set_diff_text(block, "(binary file: " .. tostring(f.path) .. ")")
    block:redraw()
    return
  end
  set_diff_text(block, "Loading diff for " .. tostring(f.path) .. "…")
  block:redraw()
  bridge.request("vcs_patch", {
    session = block.state.session,
    location = data.location,
    range = data.range,
    path = f.path,
    previous = f.previous,
  }, function(ok, res)
    if ok and res and type(res.text) == "string" then
      set_diff_text(block, res.text ~= "" and res.text or "(empty patch)")
    else
      set_diff_text(block, "Could not load diff: " .. tostring(res))
    end
    block:redraw()
  end)
end

function M.register()
  rex.block_type{
    name = "com.enkelm.piroam.changes",
    title = "Pi Roam Changes",
    description = "Git changed files, unified diffs, and review comments backed by Pi Roam's Vcs contract.",
    options = {
      type = "object",
      properties = {
        session = { type = "string" },
        machine = { type = "string" },
        folder = { type = "string" },
      },
    },
    create = function(block)
      block.state.session = block.state.session or (block.options and block.options.session) or ""
      block.state.machine = block.state.machine or (block.options and block.options.machine) or ""
      block.state.folder = block.state.folder or (block.options and block.options.folder) or ""
      block.cache.selected = 1
      block.cache.focused = true
      block.cache.focus = "files" -- "files" or "diff"
      block.cache.diff_view = transcript.new({ follow_tail = false })
      set_diff_text(block, "Loading Git changes…")

      block:set_title("Changes")

      local sub_id = "vcs:" .. block.id
      bridge.subscribe(sub_id, "vcs", {
        session = block.state.session,
        location = (block.state.machine ~= "" and block.state.folder ~= "")
          and { machine = block.state.machine, folder = block.state.folder }
          or nil,
      }, function(_, data)
        block.cache.data = data
        if data and data.stack and data.stack.branch then
          block:set_title("Changes · " .. data.stack.branch)
        end
        load_selected_patch(block)
      end)
    end,
    close = function(block)
      bridge.unsubscribe("vcs:" .. block.id)
    end,
    on = {
      focus = ui.handle_focus,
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
      local data = block.cache.data or {}
      local files = data.files or {}

      if ui.is_esc(ev) then
        if block.cache.focus == "diff" then
          block.cache.focus = "files"
          block:redraw()
        else
          block:close()
        end
        return
      elseif k == "tab" then
        block.cache.focus = (block.cache.focus == "files") and "diff" or "files"
        block:redraw()
        return
      elseif ch == "R" then
        bridge.request("vcs_refresh", { sub = "vcs:" .. block.id })
        set_toast(block, "Refreshing changes…")
        return
      elseif ch == "c" then
        local f = files[block.cache.selected or 1]
        if not f or not data.location then return end
        local body = block:input{ title = "Add review comment on " .. f.path }
        if body and body ~= "" then
          bridge.request("vcs_comment", {
            session = block.state.session,
            location = data.location,
            anchor = { path = f.path, side = "new", line = 1, endLine = 1, range = data.range },
            body = body,
          }, function(ok, err)
            set_toast(block, ok and "Added draft comment (press S to send)" or tostring(err), not ok)
          end)
        end
        return
      elseif ch == "S" then
        bridge.request("vcs_send", { session = block.state.session }, function(ok, res)
          set_toast(block, ok and ("Sent " .. tostring(res and res.sent or 0) .. " comment(s) to Pi") or tostring(res), not ok)
        end)
        return
      elseif ch == "q" then
        block:close()
        return
      end

      if block.cache.focus == "files" then
        if k == "j" or k == "down" then
          block.cache.selected = math.min(math.max(1, #files), (block.cache.selected or 1) + 1)
          load_selected_patch(block)
        elseif k == "k" or k == "up" then
          block.cache.selected = math.max(1, (block.cache.selected or 1) - 1)
          load_selected_patch(block)
        elseif k == "enter" or k == "l" then
          block.cache.focus = "diff"
          block:redraw()
        end
      else
        if k == "h" then
          block.cache.focus = "files"
          block:redraw()
        else
          block.cache.diff_view:handle_key(ev)
          block:redraw()
        end
      end
    end,
    draw = function(block, frame)
      local st = ui.styles
      local is_focused = (block.cache.focused ~= false)
      local data = block.cache.data or {}
      local branch = (data.stack and data.stack.branch) or "Changes"
      local files = data.files or {}
      local comments = data.comments or {}

      local top, body = frame:cut_top(2)
      local title_str = "⎇ " .. branch
      top:row(1):print(2, 1, st.accent(title_str))
      top:row(1):print(2 + rex.text.width(title_str) + 2, 1, st.dim(tostring(#files) .. " files · " .. tostring(#comments) .. " comments"))
      top:row(1):print_right(1, st.cyan("Focus: " .. (block.cache.focus or "files") .. " "))
      ui.hline(top:row(2), 1, is_focused and st.border_focus or st.divider)

      local mid, hints_row = body:cut_bottom(1)
      local toast_row
      if block.cache.toast then mid, toast_row = mid:cut_bottom(1) end

      if data.error then
        mid:print(2, 2, st.warn(data.error))
      elseif #files == 0 then
        mid:print(2, 2, st.dim("Working tree clean — no changes."))
      else
        local list_h = math.min(math.max(4, #files + 1), math.floor(mid.height * 0.38))
        local flist, diff_area = mid:cut_top(list_h)
        local sep, diff_body = diff_area:cut_top(1)
        ui.hline(sep, 1, st.divider)

        local items = {}
        for _, f in ipairs(files) do
          local stat = (f.status or "?"):sub(1, 1):upper()
          local stat_st = stat == "A" and st.ok or (stat == "D" and st.err or st.warn)
          local counts = "+" .. tostring(f.additions or 0) .. " -" .. tostring(f.deletions or 0)
          items[#items + 1] = { stat_st(stat), f.path or "", st.dim(counts) }
        end
        local list_opts = {
          items = items,
          columns = { { width = 2 }, { title = "File", width = "auto" }, { title = "Diff", width = 12 } },
          selected = block.cache.selected or 1,
        }
        if not is_focused then
          list_opts.selected_style = st.plain
        end
        flist:list(list_opts)
        block.cache.diff_view:draw(diff_body)
      end

      if toast_row then toast_row:print(2, 1, (block.cache.toast_err and st.err or st.ok)(block.cache.toast)) end
      hints_row:hints{
        { key = "Tab", label = "files/diff" },
        { key = "j/k", label = "move/scroll" },
        { key = "c", label = "comment" },
        { key = "S", label = "send review" },
        { key = "R", label = "refresh" },
        { key = "q", label = "close" },
      }
    end,
  }
end

return M
