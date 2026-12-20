local highlights = require('dsh_nvim.highlights')

local float = {}

local DEFAULT_CLOSE_KEYS = { 'q', '<Esc>', '<C-c>' }

local DEFAULT_HIGHLIGHTS = {
  Normal = highlights.groups.float_normal,
  FloatBorder = highlights.groups.float_border,
  FloatTitle = highlights.groups.float_title,
  FloatFooter = highlights.groups.float_footer,
}

local MIN_WIDTH = 10

local generation_count = 0

local function max_line_width(lines)
  local width = 0
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line))
  end
  return width
end

local function winhighlight(overrides)
  local merged = {}
  for from, to in pairs(DEFAULT_HIGHLIGHTS) do
    merged[from] = to
  end
  for from, to in pairs(overrides or {}) do
    merged[from] = to
  end
  local parts = {}
  for from, to in pairs(merged) do
    parts[#parts + 1] = from .. ':' .. to
  end
  table.sort(parts)
  return table.concat(parts, ',')
end

local function truncate_to_width(text, width)
  if text == nil or vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  local kept = vim.fn.strchars(text)
  while kept > 0 and vim.fn.strdisplaywidth(vim.fn.strcharpart(text, 0, kept)) > width do
    kept = kept - 1
  end
  return vim.fn.strcharpart(text, 0, kept)
end

local function single_line(text)
  return (tostring(text):gsub('[\r\n]+', ' '))
end

local function single_lines(lines)
  local normalized = {}
  for index, line in ipairs(lines or {}) do
    normalized[index] = single_line(line)
  end
  return normalized
end

local function compute(state)
  local width = state.width or math.max(MIN_WIDTH, max_line_width(state.lines))
  local height = state.height or math.max(1, #state.lines)
  local config = {
    relative = state.relative,
    row = state.row,
    col = state.col,
    width = width,
    height = height,
    border = state.border,
    title = state.title,
    footer = state.footer,
  }
  if state.title ~= nil then
    config.title_pos = 'center'
  end
  if state.footer ~= nil then
    config.footer_pos = 'center'
  end
  if state.relative == 'win' and state.win ~= nil and vim.api.nvim_win_is_valid(state.win) then
    config.win = state.win
    local available_width = vim.api.nvim_win_get_width(state.win)
    local available_height = vim.api.nvim_win_get_height(state.win)
    config.width = math.min(width, math.max(1, available_width - 2))
    config.height = math.min(height, math.max(1, available_height - 2))
    if state.row ~= nil then
      config.row = state.row
    else
      config.row = math.max(0, math.floor((available_height - config.height) / 2))
    end
    if state.col ~= nil then
      config.col = state.col
    else
      config.col = math.max(0, math.floor((available_width - config.width) / 2))
    end
  elseif state.anchor_win ~= nil and vim.api.nvim_win_is_valid(state.anchor_win) then
    local anchor_width = vim.api.nvim_win_get_width(state.anchor_win)
    local anchor_pos = vim.fn.win_screenpos(state.anchor_win)
    local anchor_row = anchor_pos[1]
    local anchor_col = anchor_pos[2]
    config.relative = 'editor'
    config.width = math.min(width, math.max(1, math.min(anchor_width, vim.o.columns) - 2))
    config.height = math.min(height, math.max(1, anchor_row - 2), math.max(1, math.floor(vim.o.lines * 0.8)))
    config.row = math.max(0, anchor_row - config.height - 3)
    config.col = math.max(0, anchor_col - 1 + math.floor((anchor_width - config.width) / 2))
  else
    config.relative = 'editor'
    config.width = math.min(width, math.max(1, vim.o.columns - 4))
    config.height = math.min(height, math.max(1, vim.o.lines - 4))
    if state.row ~= nil then
      config.row = state.row
    else
      config.row = math.max(0, math.floor((vim.o.lines - config.height - 2) / 2))
    end
    if state.col ~= nil then
      config.col = state.col
    else
      config.col = math.max(0, math.floor((vim.o.columns - config.width - 2) / 2))
    end
  end
  config.title = truncate_to_width(config.title, config.width)
  config.footer = truncate_to_width(config.footer, config.width)
  config.width = math.max(1, config.width)
  config.height = math.max(1, config.height)
  return config
end

local function apply_win_options(win, options)
  for name, value in pairs(options or {}) do
    vim.api.nvim_set_option_value(name, value, { win = win })
  end
end

function float.open(opts)
  opts = opts or {}
  local lines = single_lines(opts.lines)
  local buf = opts.buf
  if buf == nil or not vim.api.nvim_buf_is_valid(buf) then
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_option_value('buftype', 'nofile', { buf = buf })
    vim.api.nvim_set_option_value('bufhidden', 'wipe', { buf = buf })
    vim.api.nvim_set_option_value('swapfile', false, { buf = buf })
    vim.api.nvim_set_option_value('buflisted', false, { buf = buf })
    if type(opts.name) == 'string' then
      pcall(vim.api.nvim_buf_set_name, buf, opts.name)
    end
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_set_option_value('modifiable', false, { buf = buf })
  end
  local state = {
    lines = lines,
    width = opts.width,
    height = opts.height,
    relative = opts.relative or 'editor',
    win = opts.win,
    anchor_win = opts.anchor_win,
    row = opts.row,
    col = opts.col,
    border = opts.border or 'rounded',
    title = opts.title,
    footer = opts.footer,
  }
  local config = compute(state)
  config.style = 'minimal'
  if opts.focusable ~= nil then
    config.focusable = opts.focusable
  end
  local win = vim.api.nvim_open_win(buf, opts.enter ~= false, config)
  vim.api.nvim_set_option_value('winhighlight', winhighlight(opts.highlights), { win = win })
  apply_win_options(win, opts.win_options)

  local handle = { buf = buf, win = win }
  local on_close = opts.on_close
  local close_notified = false

  local function notify_closed()
    if close_notified then
      return
    end
    close_notified = true
    if on_close ~= nil then
      on_close()
    end
  end

  local function invalidate()
    handle.win = nil
    notify_closed()
  end

  function handle.is_valid()
    return type(handle.win) == 'number'
      and vim.api.nvim_win_is_valid(handle.win)
      and type(handle.buf) == 'number'
      and vim.api.nvim_buf_is_valid(handle.buf)
  end

  function handle.close()
    local winid = handle.win
    if winid == nil then
      return
    end
    handle.win = nil
    if vim.api.nvim_win_is_valid(winid) then
      pcall(vim.api.nvim_win_close, winid, true)
    end
    notify_closed()
  end

  function handle.set_lines(new_lines)
    if not handle.is_valid() then
      return
    end
    new_lines = single_lines(new_lines)
    state.lines = new_lines
    vim.api.nvim_set_option_value('modifiable', true, { buf = handle.buf })
    vim.api.nvim_buf_set_lines(handle.buf, 0, -1, false, new_lines)
    vim.api.nvim_set_option_value('modifiable', false, { buf = handle.buf })
  end

  function handle.resize(width, height)
    if not handle.is_valid() then
      return
    end
    state.width = width
    state.height = height
    local resized = compute(state)
    local update = {
      relative = resized.relative,
      row = resized.row,
      col = resized.col,
      width = resized.width,
      height = resized.height,
    }
    if resized.relative == 'win' then
      update.win = resized.win
    end
    if state.title ~= nil then
      update.title = truncate_to_width(state.title, resized.width)
      update.title_pos = 'center'
    end
    if state.footer ~= nil then
      update.footer = truncate_to_width(state.footer, resized.width)
      update.footer_pos = 'center'
    end
    pcall(vim.api.nvim_win_set_config, handle.win, update)
  end

  local function set_border_text(field, text)
    if not handle.is_valid() then
      return
    end
    state[field] = text
    local width = vim.api.nvim_win_get_width(handle.win)
    pcall(
      vim.api.nvim_win_set_config,
      handle.win,
      { [field] = truncate_to_width(text, width), [field .. '_pos'] = 'center' }
    )
  end

  function handle.set_title(title)
    set_border_text('title', title)
  end

  function handle.set_footer(footer)
    set_border_text('footer', footer)
  end

  function handle.set_position(row, col)
    if not handle.is_valid() then
      return
    end
    state.row = row
    state.col = col
    local positioned = compute(state)
    pcall(vim.api.nvim_win_set_config, handle.win, {
      relative = positioned.relative,
      row = positioned.row,
      col = positioned.col,
    })
  end

  local function bind(mode, lhs, callback)
    vim.keymap.set(mode, lhs, callback, { buffer = buf, silent = true, nowait = true })
  end

  for _, lhs in ipairs(opts.close_keys or DEFAULT_CLOSE_KEYS) do
    bind('n', lhs, handle.close)
  end
  for _, key in ipairs(opts.keys or {}) do
    bind(key.mode or 'n', key.lhs, function()
      key.callback(handle)
    end)
  end

  generation_count = generation_count + 1
  local generation = generation_count
  local group = vim.api.nvim_create_augroup('dsh_nvim_float_' .. tostring(generation), { clear = true })
  local function invalidate_and_drop_group()
    invalidate()
    vim.schedule(function()
      pcall(vim.api.nvim_del_augroup_by_id, group)
    end)
  end
  vim.api.nvim_create_autocmd('WinClosed', {
    group = group,
    pattern = tostring(win),
    callback = invalidate_and_drop_group,
  })
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    buffer = buf,
    callback = invalidate_and_drop_group,
  })

  return handle
end

return float
