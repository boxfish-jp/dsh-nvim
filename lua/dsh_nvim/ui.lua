local clock = require('dsh_nvim.clock')
local codec = require('dsh_nvim.codec')
local float = require('dsh_nvim.float')
local highlights = require('dsh_nvim.highlights')
local icons = require('dsh_nvim.icons')

local ui = {}

local HOOK_NAMES = { 'select', 'input', 'notify', 'winbar', 'statusline', 'renderers', 'show_keys', 'menu' }

local hooks = {}

local kinds_cache = {}
local items_cache = {}
local render_cache = {}

ui.tool_text_lines = 30

local USER_SIGN_GROUP = 'dsh_nvim_user'
local USER_SIGN_NAME = 'DshNvimUser'
local USER_SIGN_TEXT = '|'
local user_marks_ns = vim.api.nvim_create_namespace('dsh_nvim_user_marks')
local transcript_marks_ns = vim.api.nvim_create_namespace('dsh_nvim_transcript_marks')
local USER_TEXT_PRIORITY = (vim.highlight and vim.highlight.priorities and vim.highlight.priorities.user) or 200

vim.fn.sign_define(USER_SIGN_NAME, { text = USER_SIGN_TEXT, texthl = highlights.user_sign_group })

local function validate_hook(name, value)
  if name == 'renderers' then
    if type(value) ~= 'table' then
      error('dsh_nvim: ui.renderers はテーブルで指定してください', 3)
    end
    for kind, renderer in pairs(value) do
      if type(renderer) ~= 'function' then
        error('dsh_nvim: ui.renderers.' .. tostring(kind) .. ' は関数で指定してください', 3)
      end
    end
    return
  end
  if type(value) ~= 'function' then
    error('dsh_nvim: ui.' .. name .. ' は関数で指定してください', 3)
  end
end

function ui.configure(options)
  if options == nil then
    return
  end
  if type(options) ~= 'table' then
    error('dsh_nvim: ui 設定はテーブルで指定してください', 2)
  end
  for name, value in pairs(options) do
    if not vim.tbl_contains(HOOK_NAMES, name) then
      error('dsh_nvim: 不明な ui 設定です: ' .. tostring(name), 2)
    end
    validate_hook(name, value)
  end
  for name, value in pairs(options) do
    if name == 'renderers' then
      hooks.renderers = vim.tbl_extend('force', hooks.renderers or {}, value)
    else
      hooks[name] = value
    end
  end
  render_cache = {}
end

function ui.reset()
  hooks = {}
  render_cache = {}
end

function ui.hook(name)
  return hooks[name]
end

local function split_text(text)
  return vim.split(text, '\n', { plain = true })
end

local function push_line(lines, kinds, marks, text, kind, line_marks)
  lines[#lines + 1] = text
  kinds[#kinds + 1] = kind
  if line_marks ~= nil then
    marks[#lines] = line_marks
  end
end

local function ellipsis_marks(line, group)
  local start = line:find('…', 1, true)
  if start == nil then
    return nil
  end
  return { { group = group, start = start - 1, finish = start - 1 + #'…' } }
end

local function push_user(lines, kinds, marks, item)
  local start = #lines + 1
  if item.text == '' then
    push_line(lines, kinds, marks, '>', 'other')
  else
    for _, line in ipairs(split_text(item.text)) do
      push_line(lines, kinds, marks, '> ' .. line, 'other')
    end
  end
  return start, #lines
end

local function push_assistant(lines, kinds, marks, item)
  local body = split_text(item.text)
  if #body == 0 then
    body = { '' }
  end
  if item.streaming then
    body[#body] = body[#body] .. ' …'
  end
  for index, line in ipairs(body) do
    local line_marks = nil
    if item.streaming and index == #body then
      line_marks = ellipsis_marks(line, highlights.groups.streaming)
    end
    push_line(lines, kinds, marks, line, 'other', line_marks)
  end
  if type(item.turnEndedAt) == 'number' then
    push_line(lines, kinds, marks, clock.format(item.turnEndedAt), 'other', {
      { group = highlights.groups.assistant_time },
    })
  end
end

local function push_thinking(lines, kinds, marks, item)
  local header = item.streaming and 'thinking …' or 'thinking'
  local header_marks = { { group = highlights.groups.thinking } }
  if item.streaming then
    for _, mark in ipairs(ellipsis_marks(header, highlights.groups.streaming) or {}) do
      header_marks[#header_marks + 1] = mark
    end
  end
  push_line(lines, kinds, marks, header, 'fold_head', header_marks)
  local body = split_text(item.text)
  if item.streaming then
    body[#body] = body[#body] .. ' …'
  end
  for index, line in ipairs(body) do
    local line_marks = nil
    if item.streaming and index == #body then
      line_marks = ellipsis_marks(line, highlights.groups.streaming)
    end
    push_line(lines, kinds, marks, line, 'fold_body', line_marks)
  end
end

local TOOL_VARIANTS = {
  bash = 'bash',
  pwsh = 'bash',
  read = 'read',
  read_image = 'read',
  web_fetch = 'read',
  cordis_package_inspect = 'read',
  cordis_runtime_inspect = 'read',
  web_search = 'search',
  grep = 'search',
  glob = 'search',
  write = 'write',
  edit = 'edit',
  apply_patch = 'edit',
  run_code = 'code',
  cua_run_code = 'code',
}

local TOOL_SUMMARY_KEYS = {
  bash = { 'description', 'command' },
  read = { 'path', 'file_path', 'url' },
  search = { 'query', 'pattern', 'url' },
  write = { 'path', 'file_path' },
  edit = { 'path', 'file_path' },
  code = { 'description' },
}

local function tool_variant(name)
  return TOOL_VARIANTS[name] or 'others'
end

local SUMMARY_MAX_WIDTH = 200

local function truncate_summary(text)
  if vim.fn.strdisplaywidth(text) <= SUMMARY_MAX_WIDTH then
    return text
  end
  local ellipsis = '…'
  local budget = SUMMARY_MAX_WIDTH - vim.fn.strdisplaywidth(ellipsis)
  local kept = math.min(vim.fn.strchars(text), budget + 1)
  while kept > 0 and vim.fn.strdisplaywidth(vim.fn.strcharpart(text, 0, kept)) > budget do
    kept = kept - 1
  end
  return vim.fn.strcharpart(text, 0, kept) .. ellipsis
end

local function summary_line(text)
  return truncate_summary((text:match('^[^\n]*'):gsub('%c', ' ')))
end

local function decoded_object(text)
  if type(text) ~= 'string' then
    return nil
  end
  local decoded = codec.decode_line(text)
  if decoded.kind ~= 'value' or type(decoded.value) ~= 'table' then
    return nil
  end
  return decoded.value
end

local function tool_args(item)
  if type(item.args) == 'string' then
    return decoded_object(item.args)
  end
  if item.status ~= 'running' then
    return nil
  end
  return decoded_object(item.text)
end

local function pick_string(args, keys)
  for _, key in ipairs(keys) do
    local value = args[key]
    if type(value) == 'string' and value ~= '' then
      return value
    end
  end
  return nil
end

local function first_string_argument(args)
  for _, value in ipairs(args) do
    if type(value) == 'string' and value ~= '' then
      return value
    end
  end
  local keys = {}
  for key, value in pairs(args) do
    if type(key) == 'string' and type(value) == 'string' and value ~= '' then
      keys[#keys + 1] = key
    end
  end
  table.sort(keys)
  if #keys == 0 then
    return nil
  end
  return args[keys[1]]
end

local function queries_summary(args)
  if type(args.queries) ~= 'table' then
    return nil
  end
  local queries = {}
  for _, query in ipairs(args.queries) do
    if type(query) == 'string' and query ~= '' then
      queries[#queries + 1] = summary_line(query)
    end
  end
  if #queries == 0 then
    return nil
  end
  return table.concat(queries, ', ')
end

local function patch_summary(args)
  if type(args.input) ~= 'string' then
    return nil
  end
  local paths = {}
  for line in args.input:gmatch('[^\n]+') do
    local path = line:match('^%*%*%* .-File: (.+)$') or line:match('^%*%*%* Move to: (.+)$')
    if path ~= nil then
      paths[#paths + 1] = path
    end
  end
  if #paths == 0 then
    return nil
  end
  return summary_line(table.concat(paths, ', '))
end

local function argument_summary(name, variant, args)
  if name == 'apply_patch' then
    local patch = patch_summary(args)
    if patch ~= nil then
      return patch
    end
  end
  if variant == 'search' then
    local queries = queries_summary(args)
    if queries ~= nil then
      return queries
    end
  end
  local picked = pick_string(args, TOOL_SUMMARY_KEYS[variant] or {})
  if picked ~= nil then
    return summary_line(picked)
  end
  local fallback = first_string_argument(args)
  if fallback ~= nil then
    return summary_line(fallback)
  end
  return nil
end

local function tool_label(name, variant)
  if variant ~= 'others' then
    return variant
  end
  if type(name) == 'string' and name ~= '' then
    return name
  end
  return 'tool'
end

local function tool_summary(item, variant)
  local args = tool_args(item)
  if args ~= nil then
    local summary = argument_summary(item.name, variant, args)
    if summary ~= nil and summary ~= '' then
      return summary
    end
  end
  if type(item.title) == 'string' and item.title:find('%S') ~= nil then
    return summary_line(item.title)
  end
  return nil
end

local TOOL_STATUS_GROUPS = {
  running = highlights.groups.tool_running,
  done = highlights.groups.tool_done,
  error = highlights.groups.tool_error,
}

local function push_tool(lines, kinds, marks, item)
  local variant = tool_variant(item.name)
  local header = '- ' .. tool_label(item.name, variant)
  local summary = tool_summary(item, variant)
  if summary ~= nil and summary ~= '' then
    header = header .. ': ' .. summary
  end
  local line_marks = { { group = highlights.groups.tool_header } }
  local status_group = TOOL_STATUS_GROUPS[item.status]
  header = header .. ' (' .. item.status .. ')'
  if status_group ~= nil then
    line_marks[#line_marks + 1] =
      { group = status_group, start = #header - #('(' .. item.status .. ')'), finish = #header }
  end
  push_line(lines, kinds, marks, header, 'fold_head', line_marks)
  local body = split_text(item.text)
  local shown = body
  if #body > ui.tool_text_lines then
    shown = {}
    for index = 1, ui.tool_text_lines do
      shown[index] = body[index]
    end
    shown[#shown + 1] = '… (+' .. (#body - ui.tool_text_lines) .. ' lines)'
  end
  for _, line in ipairs(shown) do
    push_line(lines, kinds, marks, '  ' .. line, 'fold_body')
  end
end

local NOTICE_GROUPS = {
  info = highlights.groups.notice_info,
  warn = highlights.groups.notice_warn,
  error = highlights.groups.notice_error,
}

local function push_notice(lines, kinds, marks, item)
  local level = tostring(item.level)
  local prefix = '! [' .. level .. ']'
  local group = NOTICE_GROUPS[level] or highlights.groups.notice_info
  for _, line in ipairs(split_text(item.text)) do
    push_line(lines, kinds, marks, prefix .. ' ' .. line, 'other', {
      { group = group, start = 0, finish = #prefix },
    })
  end
end

local function push_agent(lines, kinds, marks, item)
  local summary = summary_line(item.text)
  if summary == '' then
    summary = '(空のメッセージ)'
  end
  push_line(lines, kinds, marks, '- agent: ' .. summary, 'fold_head')
  for _, line in ipairs(split_text(item.text)) do
    push_line(lines, kinds, marks, line, 'fold_body')
  end
end

local pushers = {
  user = push_user,
  agent = push_agent,
  assistant = push_assistant,
  thinking = push_thinking,
  tool = push_tool,
  notice = push_notice,
}

local function renderer_for(kind)
  local custom = hooks.renderers
  if custom ~= nil and custom[kind] ~= nil then
    return custom[kind]
  end
  return pushers[kind]
end

local function same_lnums(left, right)
  if #left ~= #right then
    return false
  end
  for index = 1, #left do
    if left[index] ~= right[index] then
      return false
    end
  end
  return true
end

local function place_user_signs(bufnr, lnums, previous_lnums, changed_from)
  if previous_lnums ~= nil and same_lnums(previous_lnums, lnums) then
    local stale = false
    for _, lnum in ipairs(previous_lnums) do
      if lnum >= changed_from then
        stale = true
        break
      end
    end
    if not stale then
      return
    end
  end
  vim.fn.sign_unplace(USER_SIGN_GROUP, { buffer = bufnr })
  local signs = {}
  for _, lnum in ipairs(lnums) do
    signs[#signs + 1] = { buffer = bufnr, group = USER_SIGN_GROUP, lnum = lnum, name = USER_SIGN_NAME }
  end
  vim.fn.sign_placelist(signs)
end

local USER_BLANK_LINE = { { ' ', 'Normal' } }

local function user_blocks(lnums)
  local blocks = {}
  for _, lnum in ipairs(lnums) do
    local block = blocks[#blocks]
    if block ~= nil and block.last + 1 == lnum then
      block.last = lnum
    else
      blocks[#blocks + 1] = { first = lnum, last = lnum }
    end
  end
  return blocks
end

local function buffer_window(bufnr)
  local windows = vim.fn.win_findbuf(bufnr)
  local current = vim.api.nvim_get_current_win()
  for _, winid in ipairs(windows) do
    if winid == current and vim.api.nvim_win_is_valid(winid) then
      return winid
    end
  end
  for _, winid in ipairs(windows) do
    if vim.api.nvim_win_is_valid(winid) then
      return winid
    end
  end
  return nil
end

local function buffer_text_metrics(bufnr)
  local winid = buffer_window(bufnr)
  if winid == nil then
    return nil
  end
  local info = vim.fn.getwininfo(winid)[1]
  if info == nil then
    return nil
  end
  return { width = vim.api.nvim_win_get_width(winid) - info.textoff, textoff = info.textoff }
end

local function line_paddings(lines, lnums, width, right_margin, first)
  local paddings = {}
  for index = first or 1, #lines do
    paddings[index] = 1
  end
  if width == nil then
    return paddings
  end
  for _, block in ipairs(user_blocks(lnums)) do
    local block_width = 0
    for lnum = block.first, block.last do
      block_width = math.max(block_width, vim.fn.strdisplaywidth(lines[lnum]))
    end
    local pad = math.max(0, width - right_margin - block_width)
    for lnum = block.first, block.last do
      paddings[lnum] = pad
    end
  end
  return paddings
end

local function decorate_user_lines(bufnr, lnums, clear_from)
  vim.api.nvim_buf_clear_namespace(bufnr, user_marks_ns, clear_from or 0, -1)
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  for _, lnum in ipairs(lnums) do
    vim.api.nvim_buf_set_extmark(bufnr, user_marks_ns, lnum - 1, 0, {
      end_row = lnum,
      end_col = 0,
      hl_group = highlights.user_text_group,
      hl_eol = true,
      priority = USER_TEXT_PRIORITY,
    })
  end
  for _, block in ipairs(user_blocks(lnums)) do
    if block.first > 1 then
      vim.api.nvim_buf_set_extmark(bufnr, user_marks_ns, block.first - 1, 0, {
        virt_lines = { USER_BLANK_LINE },
        virt_lines_above = true,
      })
    end
    if block.last < line_count then
      vim.api.nvim_buf_set_extmark(bufnr, user_marks_ns, block.last - 1, 0, {
        virt_lines = { USER_BLANK_LINE },
      })
    end
  end
end

local TRANSCRIPT_MARK_PRIORITY = (vim.highlight.priorities and vim.highlight.priorities.treesitter or 100) + 1

local function put_transcript_mark(bufnr, lnum, line, mark, padding)
  local start = math.min((mark.start or 0) + padding, #line)
  local finish = math.min((mark.finish or #line) + padding, #line)
  if finish > start then
    vim.api.nvim_buf_set_extmark(bufnr, transcript_marks_ns, lnum - 1, start, {
      end_col = finish,
      hl_group = mark.group,
      priority = TRANSCRIPT_MARK_PRIORITY,
    })
  end
end

local function decorate_transcript_marks(bufnr, lines, marks, paddings, clear_from)
  vim.api.nvim_buf_clear_namespace(bufnr, transcript_marks_ns, clear_from or 0, -1)
  for lnum, line_marks in pairs(marks) do
    local line = lines[lnum] or ''
    local padding = paddings[lnum] or 0
    for _, mark in ipairs(line_marks) do
      put_transcript_mark(bufnr, lnum, line, mark, padding)
    end
  end
end

function ui.render(bufnr, items)
  local lines = {}
  local kinds = {}
  local marks = {}
  local idmap = {}
  local user_lines = {}
  local ranges = {}
  for index, item in ipairs(items) do
    ranges[index] = #lines + 1
    local push = renderer_for(item.kind)
    if push ~= nil then
      idmap[item.id] = ranges[index]
      local start, last = push(lines, kinds, marks, item)
      if start ~= nil then
        for lnum = start, last do
          user_lines[#user_lines + 1] = lnum
        end
      end
    end
  end
  local text_metrics = buffer_text_metrics(bufnr)
  local width = text_metrics ~= nil and text_metrics.width or nil
  local right_margin = (text_metrics ~= nil and text_metrics.textoff or 0) + 1
  local paddings = line_paddings(lines, user_lines, width, right_margin)
  for index = 1, #lines do
    local line = string.rep(' ', paddings[index]) .. lines[index]
    if width ~= nil then
      local room = width - vim.fn.strdisplaywidth(line)
      if room > 0 then
        line = line .. string.rep(' ', math.min(right_margin, room))
      end
    end
    lines[index] = line
  end
  vim.api.nvim_set_option_value('modifiable', true, { buf = bufnr })
  local previous_cached_kinds = kinds_cache[bufnr]
  local previous_buffer_kinds = vim.b[bufnr].dsh_line_kinds
  kinds_cache[bufnr] = kinds
  vim.b[bufnr].dsh_line_kinds = kinds
  local ok, err = pcall(vim.api.nvim_buf_set_lines, bufnr, 0, -1, false, lines)
  vim.api.nvim_set_option_value('modifiable', false, { buf = bufnr })
  if not ok then
    kinds_cache[bufnr] = previous_cached_kinds
    vim.b[bufnr].dsh_line_kinds = previous_buffer_kinds
    error(err, 2)
  end
  items_cache[bufnr] = vim.list_slice(items)
  place_user_signs(bufnr, user_lines)
  decorate_user_lines(bufnr, user_lines)
  decorate_transcript_marks(bufnr, lines, marks, paddings)
  render_cache[bufnr] = {
    ranges = ranges,
    lines = lines,
    user_lines = user_lines,
    width = width,
    right_margin = right_margin,
    tool_text_lines = ui.tool_text_lines,
  }
  return idmap
end

function ui.rerender(bufnr)
  local items = items_cache[bufnr]
  if items == nil or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local winid = buffer_window(bufnr)
  if winid == nil then
    ui.render(bufnr, items)
    return
  end
  local view = vim.api.nvim_win_call(winid, function()
    return vim.fn.winsaveview()
  end)
  ui.render(bufnr, items)
  vim.api.nvim_win_call(winid, function()
    vim.fn.winrestview(view)
  end)
end

function ui.render_from(bufnr, items, first_item)
  local cache = render_cache[bufnr]
  local previous_items = items_cache[bufnr]
  local text_metrics = buffer_text_metrics(bufnr)
  local width = text_metrics ~= nil and text_metrics.width or nil
  local right_margin = (text_metrics ~= nil and text_metrics.textoff or 0) + 1
  if
    cache == nil
    or previous_items == nil
    or type(first_item) ~= 'number'
    or first_item <= 1
    or first_item > #previous_items + 1
    or #items < first_item - 1
    or cache.width ~= width
    or cache.right_margin ~= right_margin
    or cache.tool_text_lines ~= ui.tool_text_lines
    or not vim.api.nvim_buf_is_valid(bufnr)
  then
    return ui.render(bufnr, items)
  end
  for index = 1, first_item - 1 do
    if items[index] ~= previous_items[index] then
      return ui.render(bufnr, items)
    end
  end
  local previous_user_lines = vim.list_slice(cache.user_lines)
  local ranges = cache.ranges
  local line_count = #cache.lines
  local function lines_at(index)
    local start = ranges[index] or (line_count + 1)
    local following = index < #previous_items and ranges[index + 1] or (line_count + 1)
    return following - start
  end
  local function kept_user_count(line)
    local kept = 0
    for index, lnum in ipairs(cache.user_lines) do
      if lnum >= line then
        break
      end
      kept = index
    end
    return kept
  end
  local first_line = ranges[first_item] or (line_count + 1)
  local kept_users = kept_user_count(first_line)
  if
    items[first_item] ~= nil
    and items[first_item].kind == 'user'
    and kept_users > 0
    and cache.user_lines[kept_users] == first_line - 1
  then
    while first_item > 1 do
      local before = items[first_item - 1]
      if before == nil then
        break
      end
      if before.kind ~= 'user' and lines_at(first_item - 1) > 0 then
        break
      end
      first_item = first_item - 1
    end
    first_line = ranges[first_item] or (line_count + 1)
    kept_users = kept_user_count(first_line)
  end
  local lines = cache.lines
  local kinds = kinds_cache[bufnr]
  for index = #lines, first_line, -1 do
    lines[index] = nil
  end
  for index = #kinds, first_line, -1 do
    kinds[index] = nil
  end
  for index = #cache.user_lines, kept_users + 1, -1 do
    cache.user_lines[index] = nil
  end
  for index = #previous_items, first_item, -1 do
    ranges[index] = nil
  end
  local marks = {}
  local tail_users = {}
  for index = first_item, #items do
    ranges[index] = #lines + 1
    local push = renderer_for(items[index].kind)
    if push ~= nil then
      local start, last = push(lines, kinds, marks, items[index])
      if start ~= nil then
        for lnum = start, last do
          tail_users[#tail_users + 1] = lnum
        end
      end
    end
  end
  for _, lnum in ipairs(tail_users) do
    cache.user_lines[#cache.user_lines + 1] = lnum
  end
  local paddings = line_paddings(lines, tail_users, width, right_margin, first_line)
  local tail = {}
  for index = first_line, #lines do
    local line = string.rep(' ', paddings[index]) .. lines[index]
    if width ~= nil then
      local room = width - vim.fn.strdisplaywidth(line)
      if room > 0 then
        line = line .. string.rep(' ', math.min(right_margin, room))
      end
    end
    lines[index] = line
    tail[#tail + 1] = line
  end
  vim.api.nvim_set_option_value('modifiable', true, { buf = bufnr })
  local ok, err = pcall(vim.api.nvim_buf_set_lines, bufnr, first_line - 1, -1, false, tail)
  vim.api.nvim_set_option_value('modifiable', false, { buf = bufnr })
  if not ok then
    error(err, 2)
  end
  for index = #previous_items, #items + 1, -1 do
    previous_items[index] = nil
  end
  for index = first_item, #items do
    previous_items[index] = items[index]
  end
  place_user_signs(bufnr, cache.user_lines, previous_user_lines, first_line)
  decorate_user_lines(bufnr, tail_users, first_line - 1)
  if kept_users > 0 then
    local boundary_user = cache.user_lines[kept_users]
    local boundary_row = boundary_user - 1
    local existing = vim.api.nvim_buf_get_extmarks(
      bufnr,
      user_marks_ns,
      { boundary_row, 0 },
      { boundary_row, -1 },
      { details = true }
    )
    local has_hl_eol = false
    local has_below = false
    local below_ids = {}
    for _, mark in ipairs(existing) do
      if mark[4].hl_group ~= nil then
        has_hl_eol = true
      elseif mark[4].virt_lines ~= nil and mark[4].virt_lines_above ~= true then
        has_below = true
        below_ids[#below_ids + 1] = mark[1]
      end
    end
    if boundary_user >= first_line - 1 and not has_hl_eol then
      vim.api.nvim_buf_set_extmark(bufnr, user_marks_ns, boundary_row, 0, {
        end_row = boundary_user,
        end_col = 0,
        hl_group = highlights.user_text_group,
        hl_eol = true,
        priority = USER_TEXT_PRIORITY,
      })
    end
    local wants_below = boundary_user < vim.api.nvim_buf_line_count(bufnr)
    if wants_below and not has_below then
      vim.api.nvim_buf_set_extmark(bufnr, user_marks_ns, boundary_row, 0, {
        virt_lines = { USER_BLANK_LINE },
      })
    elseif not wants_below then
      for _, id in ipairs(below_ids) do
        vim.api.nvim_buf_del_extmark(bufnr, user_marks_ns, id)
      end
    end
  end
  decorate_transcript_marks(bufnr, lines, marks, paddings, first_line - 1)
end

function ui.fold_expr(lnum)
  local bufnr = vim.api.nvim_get_current_buf()
  local kinds = kinds_cache[bufnr] or vim.b[bufnr].dsh_line_kinds
  if type(kinds) ~= 'table' then
    return '0'
  end
  local kind = kinds[lnum]
  if kind == 'fold_head' then
    return '>1'
  end
  if kind == 'fold_body' then
    return '1'
  end
  return '0'
end

_G.dsh_nvim_fold_expr = ui.fold_expr

function ui.fold_text(lnum)
  local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_get_current_buf(), lnum - 1, lnum, false)
  return lines[1] or ''
end

_G.dsh_nvim_fold_text = ui.fold_text

local FOLDEXPR = 'v:lua.dsh_nvim_fold_expr(v:lnum)'
local FOLDTEXT = 'v:lua.dsh_nvim_fold_text(v:foldstart)'

function ui.apply_folds(winid)
  if type(winid) ~= 'number' or not vim.api.nvim_win_is_valid(winid) then
    return
  end
  if
    vim.api.nvim_get_option_value('foldexpr', { win = winid }) == FOLDEXPR
    and vim.api.nvim_get_option_value('foldtext', { win = winid }) == FOLDTEXT
  then
    return
  end
  vim.api.nvim_set_option_value('foldmethod', 'expr', { win = winid })
  vim.api.nvim_set_option_value('foldexpr', FOLDEXPR, { win = winid })
  vim.api.nvim_set_option_value('foldtext', FOLDTEXT, { win = winid })
  vim.api.nvim_set_option_value('foldlevel', 0, { win = winid })
end

function ui.enable_highlight(bufnr)
  if not pcall(vim.treesitter.start, bufnr, 'markdown') then
    vim.api.nvim_set_option_value('syntax', 'markdown', { buf = bufnr })
  end
end

function ui.ensure_buffer(buffers, session_id)
  local bufnr = buffers[session_id]
  if bufnr ~= nil and vim.api.nvim_buf_is_valid(bufnr) then
    return bufnr
  end
  if bufnr ~= nil then
    kinds_cache[bufnr] = nil
    items_cache[bufnr] = nil
    render_cache[bufnr] = nil
  end
  bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('swapfile', false, { buf = bufnr })
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = bufnr })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = bufnr })
  vim.api.nvim_set_option_value('undolevels', -1, { buf = bufnr })
  vim.api.nvim_set_option_value('undofile', false, { buf = bufnr })
  vim.api.nvim_set_option_value('filetype', 'markdown', { buf = bufnr })
  ui.enable_highlight(bufnr)
  buffers[session_id] = bufnr
  return bufnr
end

function ui.forget_buffer(buffers, session_id)
  local bufnr = buffers[session_id]
  if bufnr ~= nil then
    if vim.api.nvim_buf_is_valid(bufnr) then
      local windows = vim.fn.win_findbuf(bufnr)
      if #windows > 0 then
        local blank = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_set_option_value('buftype', 'nofile', { buf = blank })
        vim.api.nvim_set_option_value('bufhidden', 'wipe', { buf = blank })
        vim.api.nvim_set_option_value('swapfile', false, { buf = blank })
        for _, winid in ipairs(windows) do
          pcall(vim.api.nvim_win_set_buf, winid, blank)
        end
      end
      vim.api.nvim_buf_delete(bufnr, { force = true })
    end
    kinds_cache[bufnr] = nil
    items_cache[bufnr] = nil
    render_cache[bufnr] = nil
  end
  buffers[session_id] = nil
end

function ui.session_label(session, show_cwd)
  local id = session.id or session.sessionId or '?'
  local title = session.title or session.snippet or id
  if show_cwd ~= false and type(session.cwd) == 'string' and session.cwd ~= '' then
    return title .. ' ' .. session.cwd
  end
  return title
end

local KEY_LINES = {
  ':DshConnect [url] — 接続する（省略時は token_url）',
  ':DshList — セッションを選んで開く',
  ':DshRefresh — 一覧を更新して選び直す',
  ':DshNew [path] — 新規セッションを作って開く',
  ':DshSearch [q] — セッションを検索して開く',
  ':DshOpen [id] — 指定セッションを開く',
  ':DshRelease — 開いているセッションを閉じる',
  ':DshPrompt — 入力して送信する',
  ':DshChat — チャット画面を開く・戻る',
  ':DshActivity — 右の一覧を開閉・フォーカスする',
  ':DshParent — 親セッションに戻る',
  ':DshQueue — メッセージキューを操作する',
  ':DshMenu — DSH コマンドの一覧から実行する',
  ':DshCancel — 生成を取り消す',
  ':DshOlder — 古い履歴を読み込む',
  ':DshRename [title] — 名前を付ける',
  ':DshShutdown — 切断する',
  ':DshKeys [word] — この一覧を表示する（wordで絞り込み）',
  ':DshCommand [line] — スラッシュコマンドを実行する',
  ':DshModel [spec] — モデルとエフォートを選ぶ',
  ':DshPermission [preset] — 権限を選ぶ',
  '入力欄 :w — 送信する',
  '入力欄 / — スラッシュコマンド（補完あり）',
  '<C-j> / <C-k> — チャット内の窓を上下に移動する',
  '<C-c> — 生成を取り消す（履歴・入力）',
  'ダブルEsc — 生成を取り消す（500ms以内、履歴・入力、パネル表示中を除く）',
  '履歴 <CR> — 折りたたみを開閉する',
  'パネル j/k — 選択を移動する',
  'パネル h/l — 前後の質問に移動する（質問のみ、l は回答済みで次へ）',
  'パネル <CR> — 決定する',
  'パネル <Esc> — 後回しにする',
  '選択画面 j/k / <Down>/<Up> — 選択を移動する',
  '選択画面 gg / G — 先頭・末尾へ移動する',
  '選択画面 / — 部分一致で絞り込む（<C-l> で解除）',
  '選択画面 <CR> — 決定する',
  '選択画面 <Esc> / q — 閉じる',
  '入力プロンプト <CR> — 確定する',
  '入力プロンプト <Esc> / <C-c> — キャンセルする',
  'アクティビティ j/k/g/G — 選択を移動する',
  'アクティビティ <CR> — セッションまたは job の出力を開く',
  'アクティビティ x — 実行中の job を停止する（2回押し）',
  'アクティビティ u / <BS> — 親セッションに戻る',
  'アクティビティ q / <Esc> — 一覧を閉じる',
  'キューパネル j/k — 選択を移動する',
  'キューパネル <CR> — 即時送信する（実行中のみ）',
  'キューパネル e — 入力欄で編集する',
  'キューパネル d — 削除する',
  'キューパネル q/<Esc> — 閉じる',
  'neo-tree a — 選んだ作業場所で空のセッションを作って開く',
  '※ <leader>e / <leader>c / <leader>D 等は nix run . の設定です',
}

function ui.key_lines(filter)
  if filter == nil or filter == '' then
    return vim.list_slice(KEY_LINES)
  end
  return vim
    .iter(KEY_LINES)
    :filter(function(line)
      return line:find(filter, 1, true) ~= nil
    end)
    :totable()
end

function ui.show_keys(filter)
  if hooks.show_keys ~= nil then
    return hooks.show_keys(filter)
  end
  local lines = ui.key_lines(filter)
  local handle = float.open({
    lines = lines,
    name = 'dsh-nvim-keys',
    title = ' DSH Keys ',
    footer = ' q / <Esc> 閉じる ',
    height = math.max(1, math.min(#lines, math.floor(vim.o.lines * 0.8))),
    win_options = { wrap = false },
    keys = {
      {
        lhs = 'j',
        callback = function()
          vim.cmd('normal! j')
        end,
      },
      {
        lhs = 'k',
        callback = function()
          vim.cmd('normal! k')
        end,
      },
      {
        lhs = 'G',
        callback = function()
          vim.cmd('normal! G')
        end,
      },
      {
        lhs = 'gg',
        callback = function()
          vim.cmd('normal! gg')
        end,
      },
    },
  })
  return handle.buf
end

function ui.show_sessions(sessions, callback)
  if #sessions == 0 then
    ui.show_error('セッションがありません')
    callback(nil)
    return
  end
  ui.select(sessions, {
    prompt = 'dsh session:',
    format_item = function(session)
      local icon = icons.session_status(session)
      return icon.text .. ' ' .. ui.session_label(session)
    end,
  }, function(choice)
    callback(choice)
  end)
end

function ui.prompt_input(callback)
  ui.input({ prompt = 'dsh> ' }, function(text)
    callback(text)
  end)
end

function ui.search_input(callback)
  ui.input({ prompt = 'dsh search> ' }, function(text)
    callback(text)
  end)
end

function ui.title_input(callback)
  ui.input({ prompt = 'dsh title> ' }, function(text)
    callback(text)
  end)
end

function ui.select(items, opts, on_choice)
  local handler = hooks.select or vim.ui.select
  return handler(items, opts, on_choice)
end

function ui.input(opts, on_confirm)
  local handler = hooks.input or vim.ui.input
  return handler(opts, on_confirm)
end

function ui.notify(message, level, opts)
  local handler = hooks.notify or vim.notify
  return handler(message, level, opts)
end

function ui.status_string(connected, open_state, pending_count, busy_count)
  if not connected then
    return 'dsh:--'
  end
  local status = 'dsh:'
  if open_state ~= nil then
    status = status .. open_state.status
  else
    status = status .. 'idle'
  end
  if pending_count ~= nil and pending_count > 0 then
    status = status .. ' +' .. pending_count
  end
  if busy_count ~= nil and busy_count > 0 then
    status = status .. ' busy:' .. busy_count
  end
  return status
end

local function notification_text(text, fallback)
  local trimmed = tostring(text or ''):match('^%s*(.-)%s*$') or ''
  for _ = 1, 3 do
    if trimmed:sub(1, 9) ~= 'dsh-nvim:' then
      break
    end
    trimmed = trimmed:sub(10):match('^%s*(.-)%s*$') or ''
  end
  trimmed = trimmed:gsub('([Tt][Oo][Kk][Ee][Nn]=)[^%s&]+', '%1[redacted]')
  trimmed = trimmed:gsub('([Tt][Oo][Kk][Ee][Nn]%%3[Dd])[^%s&]+', '%1[redacted]')
  if trimmed == '' then
    trimmed = fallback
  end
  return 'dsh-nvim: ' .. trimmed
end

function ui.show_error(text)
  ui.notify(notification_text(text, 'エラーが発生しました'), vim.log.levels.ERROR)
end

function ui.show_warn(text)
  ui.notify('dsh-nvim: ' .. text, vim.log.levels.WARN)
end

function ui.show_info(text)
  ui.notify(notification_text(text, '処理が完了しました'), vim.log.levels.INFO)
end

return ui
