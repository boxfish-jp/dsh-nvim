local float = require('dsh_nvim.float')
local highlights = require('dsh_nvim.highlights')
local input_ui = require('dsh_nvim.input')
local snacks = require('dsh_nvim.snacks')

local picker = {}

local PICKER_NAME = 'dsh-nvim-picker'
local MIN_WIDTH = 40
local MAX_HEIGHT = 20
local MARKS_NAMESPACE = 'dsh_nvim_picker'

local function entry_of(item, index, opts)
  local entry = nil
  if type(opts.render_item) == 'function' then
    local rendered = opts.render_item(item, index)
    if type(rendered) == 'table' then
      entry = vim.deepcopy(rendered)
    end
  end
  if type(entry) ~= 'table' then
    local text = nil
    if type(opts.format_item) == 'function' then
      text = opts.format_item(item)
    end
    entry = { text = text ~= nil and tostring(text) or tostring(item) }
  end
  if type(entry.text) ~= 'string' then
    entry.text = tostring(entry.text or item)
  end
  return entry
end

local function entry_line(entry)
  local parts = { ' ' }
  local offset = 1
  local marks = {}
  local icon = entry.icon
  if type(icon) == 'string' and icon ~= '' then
    parts[#parts + 1] = icon
    marks[#marks + 1] = {
      group = entry.icon_hl or highlights.groups.picker_icon,
      start = offset,
      finish = offset + #icon,
    }
    offset = offset + #icon
    parts[#parts + 1] = ' '
    offset = offset + 1
  end
  parts[#parts + 1] = entry.text
  offset = offset + #entry.text
  local detail = entry.detail
  if type(detail) == 'string' and detail ~= '' then
    parts[#parts + 1] = '  '
    offset = offset + 2
    parts[#parts + 1] = detail
    marks[#marks + 1] = {
      group = entry.detail_hl or highlights.groups.picker_detail,
      start = offset,
      finish = offset + #detail,
    }
  end
  return table.concat(parts), marks
end

local function matches(entry, filter)
  if filter == nil or filter == '' then
    return true
  end
  local haystack = (entry.text or '') .. ' ' .. (entry.detail or '')
  return haystack:lower():find(filter:lower(), 1, true) ~= nil
end

function picker.select(items, opts, on_choice)
  opts = opts or {}
  local snacks_picker = snacks.picker()
  if snacks_picker ~= nil then
    snacks_picker.select(items, opts, on_choice)
    return
  end
  local source = items or {}
  local state = {
    visible = {},
    filter = nil,
    finished = false,
    handle = nil,
  }
  local prompt = type(opts.prompt) == 'string' and opts.prompt or 'select:'
  local namespace = vim.api.nvim_create_namespace(MARKS_NAMESPACE)

  local function refresh()
    state.visible = {}
    for index, item in ipairs(source) do
      if matches(entry_of(item, index, opts), state.filter) then
        state.visible[#state.visible + 1] = { item = item, index = index }
      end
    end
  end

  local function set_cursor(row)
    if state.handle == nil or not state.handle.is_valid() or #state.visible == 0 then
      return nil
    end
    local target = math.max(1, math.min(#state.visible, row))
    pcall(vim.api.nvim_win_set_cursor, state.handle.win, { target, 0 })
    return target
  end

  local function cursor_row()
    if state.handle == nil or not state.handle.is_valid() then
      return 1
    end
    local ok, cursor = pcall(vim.api.nvim_win_get_cursor, state.handle.win)
    if not ok or type(cursor) ~= 'table' or type(cursor[1]) ~= 'number' then
      return 1
    end
    return cursor[1]
  end

  local function draw()
    local handle = state.handle
    if handle == nil or not handle.is_valid() then
      return
    end
    local lines = {}
    local row_marks = {}
    local width = 0
    for row, visible in ipairs(state.visible) do
      local line, marks = entry_line(entry_of(visible.item, visible.index, opts))
      lines[row] = line
      row_marks[row] = marks
      width = math.max(width, vim.fn.strdisplaywidth(line))
    end
    if #lines == 0 then
      lines[1] = ' 該当なし'
      row_marks[1] = {
        { group = highlights.groups.picker_empty, start = 0, finish = #lines[1] },
      }
    end
    local target_width = math.min(math.max(MIN_WIDTH, width), math.max(MIN_WIDTH, vim.o.columns - 4))
    handle.set_lines(lines)
    vim.api.nvim_buf_clear_namespace(handle.buf, namespace, 0, -1)
    for row, marks in ipairs(row_marks) do
      for _, mark in ipairs(marks) do
        vim.api.nvim_buf_set_extmark(handle.buf, namespace, row - 1, mark.start, {
          end_col = mark.finish,
          hl_group = mark.group,
        })
      end
    end
    handle.resize(target_width, math.min(#lines, MAX_HEIGHT))
    local title = ' ' .. prompt .. ' '
    if state.filter ~= nil and state.filter ~= '' then
      title = ' ' .. prompt .. ' [' .. state.filter .. '] '
    end
    handle.set_title(title)
    set_cursor(cursor_row())
  end

  local function move(delta)
    set_cursor(cursor_row() + delta)
  end

  local function jump(row)
    set_cursor(row)
  end

  local function finish(item)
    if state.finished then
      return
    end
    state.finished = true
    state.handle.close()
    on_choice(item)
  end

  local function choose()
    local visible = state.visible[cursor_row()]
    if visible == nil then
      return
    end
    finish(visible.item)
  end

  local function cancel()
    finish(nil)
  end

  local function open_filter()
    input_ui.open({ prompt = '絞り込み: ', default = state.filter or '' }, function(text)
      if text == nil then
        return
      end
      state.filter = text ~= '' and text or nil
      refresh()
      draw()
      set_cursor(1)
      if state.handle ~= nil and state.handle.is_valid() then
        vim.api.nvim_set_current_win(state.handle.win)
      end
    end)
  end

  local function clear_filter()
    state.filter = nil
    refresh()
    draw()
    set_cursor(1)
  end

  refresh()
  state.handle = float.open({
    lines = {},
    title = ' ' .. prompt .. ' ',
    footer = ' j/k 移動  / 絞り込み  <CR> 選択  <Esc> 閉じる ',
    name = PICKER_NAME,
    width = MIN_WIDTH,
    height = math.min(math.max(#source, 1), MAX_HEIGHT),
    close_keys = {},
    win_options = { cursorline = true, wrap = false },
    on_close = function()
      finish(nil)
    end,
    highlights = {
      Normal = highlights.groups.picker_normal,
      FloatBorder = highlights.groups.picker_border,
      FloatTitle = highlights.groups.picker_title,
      FloatFooter = highlights.groups.picker_footer,
      CursorLine = highlights.groups.picker_selected,
    },
    keys = {
      {
        lhs = 'j',
        callback = function()
          move(1)
        end,
      },
      {
        lhs = '<Down>',
        callback = function()
          move(1)
        end,
      },
      {
        lhs = 'k',
        callback = function()
          move(-1)
        end,
      },
      {
        lhs = '<Up>',
        callback = function()
          move(-1)
        end,
      },
      {
        lhs = 'gg',
        callback = function()
          jump(1)
        end,
      },
      {
        lhs = 'G',
        callback = function()
          jump(#state.visible)
        end,
      },
      { lhs = '<CR>', callback = choose },
      { lhs = '<Esc>', callback = cancel },
      { lhs = '<C-c>', callback = cancel },
      { lhs = 'q', callback = cancel },
      { lhs = '/', callback = open_filter },
      { lhs = '<C-l>', callback = clear_filter },
    },
  })
  draw()
end

return picker
