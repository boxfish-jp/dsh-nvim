local ui = require('dsh_nvim.ui')
local float = require('dsh_nvim.float')
local highlights = require('dsh_nvim.highlights')
local icons = require('dsh_nvim.icons')
local interaction = require('dsh_nvim.interaction')
local metrics = require('dsh_nvim.metrics')

local chat = {}

local INPUT_NAME = 'dsh-nvim-input'
local INPUT_ZONE_NAME = 'dsh-nvim-input-zone'
local PANEL_NAME = 'dsh-nvim-pending'
local INPUT_HEIGHT = 3
local INPUT_MIN_WIDTH = 20
local INPUT_ZONE_HEIGHT = 8
local group_id = vim.api.nvim_create_augroup('dsh_nvim_chat', { clear = true })

local tabpage = nil
local hist_win = nil
local input_win = nil
local input_float = nil
local zone_win = nil
local zone_buf = nil
local zone_guard = false
local input_buf = nil
local placeholder_buf = nil
local prev_tab = nil
local follow = true
local rerender_timer = nil
local status_timer = nil
local wired_bufnr = nil
local sending = false
local open_queue_if_needed = function() end
local queue_anchor_win = function()
  return nil
end
local bottom_reserve = function()
  return 0
end

local panel_win = nil
local panel_float = nil
local panel_buf = nil
local panel_anchor = nil
local panel_marks_ns = vim.api.nvim_create_namespace('dsh_nvim_panel_marks')
local panel_state = nil
local pending_error = nil
local pending_error_owner = nil

local function app()
  return require('dsh_nvim')
end

local function win_valid(winid)
  return type(winid) == 'number' and vim.api.nvim_win_is_valid(winid)
end

local function focus_window(winid)
  if not win_valid(winid) then
    return false
  end
  vim.cmd('stopinsert')
  vim.api.nvim_set_current_win(winid)
  return true
end

local function tab_valid()
  return type(tabpage) == 'number' and vim.api.nvim_tabpage_is_valid(tabpage)
end

function chat.is_open()
  return tab_valid() and win_valid(hist_win) and win_valid(input_win) and win_valid(zone_win)
end

function chat.is_current_tab()
  return tab_valid() and vim.api.nvim_get_current_tabpage() == tabpage
end

function chat.history_window()
  if win_valid(hist_win) then
    return hist_win
  end
  return nil
end

local function history_buffer()
  return vim.api.nvim_win_get_buf(hist_win)
end

local function history_line_count()
  return vim.api.nvim_buf_line_count(history_buffer())
end

local history_padding_ns = vim.api.nvim_create_namespace('dsh_nvim_history_padding')

local function history_layout()
  if not win_valid(hist_win) then
    return nil
  end
  local bufnr = history_buffer()
  local count = vim.api.nvim_buf_line_count(bufnr)
  if count == 0 then
    return nil
  end
  local last_line = vim.api.nvim_buf_get_lines(bufnr, count - 1, count, false)[1] or ''
  local wininfo = vim.fn.getwininfo(hist_win)[1]
  local width = math.max(1, vim.api.nvim_win_get_width(hist_win) - (wininfo ~= nil and wininfo.textoff or 0))
  local height = vim.api.nvim_win_get_height(hist_win)
  local rows = math.max(1, math.ceil(vim.fn.strdisplaywidth(last_line) / width))
  return { buf = bufnr, count = count, last_line = last_line, width = width, height = height, rows = rows }
end

local function apply_history_padding()
  if not win_valid(hist_win) then
    return
  end
  local bufnr = history_buffer()
  vim.api.nvim_buf_clear_namespace(bufnr, history_padding_ns, 0, -1)
  local layout = history_layout()
  if layout == nil then
    return
  end
  local reserve = math.min(bottom_reserve(), math.max(0, layout.height - layout.rows - 1))
  local virt_lines = {}
  for index = 1, reserve do
    virt_lines[index] = { { ' ', 'Normal' } }
  end
  if #virt_lines == 0 then
    return
  end
  vim.api.nvim_buf_set_extmark(bufnr, history_padding_ns, layout.count - 1, 0, { virt_lines = virt_lines })
end

local function last_column(line)
  local chars = vim.fn.strchars(line)
  if chars == 0 then
    return 0
  end
  return vim.str_byteindex(line, chars - 1)
end

local function scroll_bottom()
  local layout = history_layout()
  if layout == nil then
    return
  end
  local last_col = last_column(layout.last_line)
  vim.api.nvim_win_call(hist_win, function()
    local function topline_above(lnum, rows)
      local remaining = rows
      local current = lnum - 1
      while current >= 1 and remaining > 0 do
        local fold_start = vim.fn.foldclosed(current)
        if fold_start ~= -1 then
          remaining = remaining - 1
          current = fold_start - 1
        else
          local text = vim.api.nvim_buf_get_lines(layout.buf, current - 1, current, false)[1] or ''
          local display = math.max(1, math.ceil(vim.fn.strdisplaywidth(text) / layout.width))
          remaining = remaining - display
          current = current - 1
        end
      end
      return current + 1
    end
    local reserve = math.min(bottom_reserve(), math.max(0, layout.height - 1))
    if layout.rows > layout.height - reserve then
      local skipcol =
        math.max(0, vim.fn.strdisplaywidth(layout.last_line) - (layout.height - reserve - 1) * layout.width)
      vim.api.nvim_win_set_cursor(hist_win, { layout.count, last_col })
      vim.fn.winrestview({ topline = layout.count, skipcol = skipcol })
      return
    end
    vim.api.nvim_win_set_cursor(hist_win, { layout.count, 0 })
    vim.cmd('normal! zb')
    local head_skipcol = vim.fn.winsaveview().skipcol
    vim.api.nvim_win_set_cursor(hist_win, { layout.count, last_col })
    if vim.fn.winsaveview().skipcol == head_skipcol then
      vim.api.nvim_win_set_cursor(hist_win, { layout.count, 0 })
    end
    local fold_start = vim.fn.foldclosed(layout.count)
    if reserve > 0 and fold_start ~= -1 then
      vim.fn.winrestview({ topline = topline_above(fold_start, layout.height - reserve - 1), skipcol = 0 })
    end
  end)
end

local function end_visible()
  local count = history_line_count()
  local last_visible = vim.fn.line('w$', hist_win)
  if last_visible >= count then
    return true
  end
  local fold_end = vim.api.nvim_win_call(hist_win, function()
    return vim.fn.foldclosedend(last_visible)
  end)
  return fold_end ~= -1 and fold_end >= count
end

local function update_follow(scroll_delta)
  if not win_valid(hist_win) then
    return
  end
  local count = history_line_count()
  local cursor = vim.api.nvim_win_get_cursor(hist_win)[1]
  if cursor >= count or end_visible() then
    follow = true
    return
  end
  if type(scroll_delta) == 'table' then
    if type(scroll_delta.height) == 'number' and scroll_delta.height ~= 0 then
      return
    end
    local topline = scroll_delta.topline
    local skipcol = scroll_delta.skipcol
    local width = scroll_delta.width
    local scrolled_up
    if type(topline) == 'number' and topline ~= 0 then
      scrolled_up = topline < 0
    else
      scrolled_up = type(skipcol) == 'number' and skipcol < 0 and width == 0
    end
    if not scrolled_up then
      return
    end
  end
  follow = false
end

local function history_scroll_delta(event)
  local data = event.data
  if type(data) ~= 'table' or next(data) == nil then
    data = vim.v.event
  end
  if type(data) ~= 'table' or next(data) == nil then
    return nil, true
  end
  local entry = data[tostring(hist_win)]
  if type(entry) ~= 'table' then
    return nil, false
  end
  return entry, true
end

local function rerender_history()
  if not win_valid(hist_win) then
    return
  end
  ui.rerender(vim.api.nvim_win_get_buf(hist_win))
  apply_history_padding()
  if follow then
    scroll_bottom()
  end
end

local function schedule_history_rerender()
  if rerender_timer ~= nil then
    rerender_timer:stop()
    rerender_timer:close()
  end
  rerender_timer = vim.defer_fn(function()
    rerender_timer = nil
    rerender_history()
  end, 50)
end

vim.api.nvim_create_autocmd({ 'CursorMoved', 'WinScrolled' }, {
  group = group_id,
  callback = function(event)
    if event.event == 'CursorMoved' then
      if vim.api.nvim_get_current_win() == hist_win then
        update_follow(nil)
      end
      return
    end
    local scroll_delta, concerns_history = history_scroll_delta(event)
    if not concerns_history then
      return
    end
    update_follow(scroll_delta)
  end,
})

local function cancel()
  app().cancel()
end

local function fold_toggle()
  local lnum = vim.fn.line('.')
  if vim.fn.foldclosed(lnum) ~= -1 then
    vim.cmd('normal! zv')
  elseif vim.fn.foldlevel(lnum) > 0 then
    vim.cmd('normal! zc')
  end
end

local function ensure_placeholder()
  if placeholder_buf ~= nil and vim.api.nvim_buf_is_valid(placeholder_buf) then
    return placeholder_buf
  end
  placeholder_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = placeholder_buf })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = placeholder_buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = placeholder_buf })
  pcall(vim.api.nvim_buf_set_name, placeholder_buf, 'dsh-nvim-chat-placeholder')
  vim.api.nvim_buf_set_lines(placeholder_buf, 0, -1, false, {
    ' 開いているセッションがありません',
    ' ツリーや :DshList でセッションを選んでください',
    ' 送信は入力欄で :w、生成停止は <C-c> かダブルEsc',
  })
  vim.api.nvim_set_option_value('modifiable', false, { buf = placeholder_buf })
  return placeholder_buf
end

local function close_panel_win()
  if panel_float ~= nil then
    panel_float.close()
  elseif type(panel_win) == 'number' and vim.api.nvim_win_is_valid(panel_win) then
    pcall(vim.api.nvim_win_close, panel_win, true)
  end
  panel_float = nil
  panel_win = nil
end

local function panel_window_valid()
  return panel_float ~= nil and panel_float.is_valid()
end

local ESCAPE_DOUBLE_WINDOW_MS = 500

local last_escape_ms = nil

local function escape_now_ms()
  return vim.uv.now()
end

local function panel_visible()
  return panel_state ~= nil and panel_state.dismissed == false and panel_window_valid()
end

local function register_escape(now_ms)
  local previous = last_escape_ms
  last_escape_ms = now_ms
  if previous ~= nil and now_ms - previous >= 0 and now_ms - previous <= ESCAPE_DOUBLE_WINDOW_MS then
    last_escape_ms = nil
    return true
  end
  return false
end

-- 戻り値は「今回のEscで生成を取り消したかどうか」
local function escape_cancel(now_ms)
  if panel_visible() then
    last_escape_ms = nil
    return false
  end
  if register_escape(now_ms) then
    cancel()
    return true
  end
  return false
end

-- 戻り値は「今回のEscで生成を取り消したかどうか」
local function escape_from_insert(now_ms)
  local stop = false
  if panel_visible() then
    last_escape_ms = nil
  elseif register_escape(now_ms) then
    cancel()
    stop = true
  end
  vim.cmd('stopinsert')
  return stop
end

local function escape_cancel_key()
  return escape_cancel(escape_now_ms())
end

local function escape_from_insert_key()
  return escape_from_insert(escape_now_ms())
end

local suppress_panel_close = false

local function hide_panel_window(dismissed)
  if dismissed and panel_state ~= nil then
    panel_state.dismissed = true
    panel_state.custom = false
  end
  if panel_window_valid() then
    suppress_panel_close = true
    close_panel_win()
    suppress_panel_close = false
  else
    panel_float = nil
    panel_win = nil
  end
  apply_history_padding()
end

local function clear_pending_error()
  pending_error = nil
  pending_error_owner = nil
end

local retained_panels = {}

local function discard_panel_state(state)
  if state == nil then
    return
  end
  if state.request ~= nil and type(state.request.id) == 'string' then
    retained_panels[state.request.id] = nil
  end
  if panel_state == state then
    panel_state = nil
    clear_pending_error()
    pending_error_owner = nil
  end
end

local function retain_panel_state(state)
  if state ~= nil and state.request ~= nil and type(state.request.id) == 'string' then
    retained_panels[state.request.id] = state
  end
end

local function notify_sending()
  ui.show_warn('送信中です')
end

local function draw_panel_placeholder() end

local function return_to_input_placeholder() end

local draw_panel = draw_panel_placeholder
local return_to_input = return_to_input_placeholder

local function state_is_dismissed(state)
  return state ~= nil and state.dismissed == true
end

local function same_panel_state(state, sent_id, sent_index)
  return panel_state == state
    and state ~= nil
    and state.request ~= nil
    and state.request.id == sent_id
    and (sent_index == nil or state.index == sent_index)
end

local function respond_and_finish(state, params, sent_id, sent_index, on_complete)
  local finished = false
  local function finish(ok)
    if finished then
      return
    end
    finished = true
    sending = false
    local matched = same_panel_state(state, sent_id, sent_index)
    if on_complete ~= nil then
      on_complete(ok, matched)
    end
    if not matched then
      return
    end
    if not ok then
      pending_error = '応答を送れませんでした'
      pending_error_owner = state
      draw_panel()
      return
    end
    discard_panel_state(state)
    hide_panel_window(false)
    return_to_input()
  end
  local called, dispatched = pcall(app().respond_interaction, params, finish)
  if not called then
    if not finished then
      finish(false)
    end
    error(dispatched, 0)
  end
  if not dispatched and not finished then
    finish(false)
  end
end

local function clear_input(bufnr)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '' })
  vim.bo[bufnr].modified = false
end

local function buf_valid(bufnr)
  return type(bufnr) == 'number' and vim.api.nvim_buf_is_valid(bufnr)
end

local function buf_text(bufnr)
  return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), '\n')
end

local function panel_lines_for(state)
  local lines = {}
  local marks = {}
  local sel = 1
  if state ~= nil and type(state.sel_line) == 'number' then
    sel = state.sel_line
  elseif state ~= nil and panel_window_valid() then
    local ok, cursor = pcall(vim.api.nvim_win_get_cursor, panel_win)
    if ok and type(cursor) == 'table' and type(cursor[1]) == 'number' then
      sel = cursor[1]
      state.sel_line = cursor[1]
    end
  end
  if state == nil or state.request == nil then
    return { '回答待ちの質問はありません' }, 1, marks
  end
  local function add(text, group)
    lines[#lines + 1] = text
    if group ~= nil then
      marks[#lines] = group
    end
  end
  local request = state.request
  if interaction.is_approval(request) then
    add('承認: ' .. request.toolName, highlights.groups.panel_question)
    if type(request.reason) == 'string' and request.reason ~= '' then
      add(request.reason, highlights.groups.panel_detail)
    end
    add('許可（1回だけ）', highlights.groups.panel_option)
    add('拒否', highlights.groups.panel_option)
  elseif interaction.is_question(request) then
    local question = request.questions[state.index]
    if question == nil then
      return { '回答待ちの質問はありません' }, 1, marks
    end
    add(question.question, highlights.groups.panel_question)
    if type(question.detail) == 'string' and question.detail ~= '' then
      add(question.detail, highlights.groups.panel_detail)
    end
    local picks = state.picks[state.index] or {}
    for _, option in ipairs(question.options or {}) do
      local label = option.label
      if picks[label] then
        label = '✓ ' .. label
      end
      if type(option.description) == 'string' and option.description ~= '' then
        label = label .. ' — ' .. option.description
      end
      add(label, highlights.groups.panel_option)
    end
    if question.multiSelect then
      add('完了', highlights.groups.panel_option)
    end
    local completed = state.completed[state.index]
    if completed ~= nil and completed.custom ~= nil then
      add('✓ 自由入力', highlights.groups.panel_option)
    else
      add('自由入力', highlights.groups.panel_option)
    end
  else
    return { '回答待ちの質問はありません' }, 1, marks
  end
  if pending_error ~= nil and pending_error_owner == state then
    add('! ' .. tostring(pending_error), highlights.groups.panel_error)
  end
  local cursor = sel
  if cursor < 1 then
    cursor = 1
  end
  if cursor > #lines then
    cursor = #lines
  end
  return lines, cursor, marks
end

local function ensure_panel_buf()
  if panel_buf ~= nil and vim.api.nvim_buf_is_valid(panel_buf) then
    return panel_buf
  end
  panel_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = panel_buf })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = panel_buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = panel_buf })
  vim.api.nvim_set_option_value('modifiable', false, { buf = panel_buf })
  vim.api.nvim_set_option_value('buflisted', false, { buf = panel_buf })
  pcall(vim.api.nvim_buf_set_name, panel_buf, PANEL_NAME)
  return panel_buf
end

local function panel_move(delta)
  if panel_state == nil or not panel_window_valid() then
    return
  end
  local lines, _ = panel_lines_for(panel_state)
  local cursor = vim.api.nvim_win_get_cursor(panel_win)[1]
  local next_line = cursor + delta
  if next_line < 1 then
    next_line = 1
  end
  if next_line > #lines then
    next_line = #lines
  end
  panel_state.sel_line = next_line
  vim.api.nvim_win_set_cursor(panel_win, { next_line, 0 })
end

local PANEL_MAX_WIDTH = 80

local function panel_title(state)
  if state ~= nil and state.request ~= nil and interaction.is_question(state.request) then
    local total = #state.request.questions
    local icon = icons.get('question')
    local label = icon ~= '' and icon .. ' 質問' or '質問'
    if total > 1 then
      return ' ' .. label .. ' ' .. state.index .. '/' .. total .. ' '
    end
    return ' ' .. label .. ' '
  end
  local icon = icons.get('approval')
  return ' ' .. (icon ~= '' and icon .. ' 承認' or '承認') .. ' '
end

local function decorate_panel(marks, lines)
  vim.api.nvim_buf_clear_namespace(panel_buf, panel_marks_ns, 0, -1)
  for lnum, group in pairs(marks) do
    local line = lines[lnum] or ''
    if #line > 0 then
      vim.api.nvim_buf_set_extmark(panel_buf, panel_marks_ns, lnum - 1, 0, {
        end_col = #line,
        hl_group = group,
      })
    end
  end
end

local function draw_panel_impl()
  if panel_state == nil or panel_state.dismissed or not panel_window_valid() then
    return
  end
  local lines, cursor, marks = panel_lines_for(panel_state)
  panel_float.set_lines(lines)
  local width = 20
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line) + 2)
  end
  panel_float.resize(math.min(width, PANEL_MAX_WIDTH), math.max(1, #lines))
  panel_float.set_title(panel_title(panel_state))
  decorate_panel(marks, lines)
  pcall(vim.api.nvim_win_set_cursor, panel_win, { cursor, 0 })
  apply_history_padding()
  if follow then
    scroll_bottom()
  end
end

local function panel_down()
  panel_move(1)
end

local function panel_up()
  panel_move(-1)
end

local function return_to_input_impl()
  if type(input_win) == 'number' and vim.api.nvim_win_is_valid(input_win) then
    vim.api.nvim_set_current_win(input_win)
  end
  open_queue_if_needed()
end

local move_focus = function() end

draw_panel = draw_panel_impl
return_to_input = return_to_input_impl

local function panel_prev_question()
  local state = panel_state
  if state == nil or not interaction.is_question(state.request) then
    vim.cmd('normal! h')
    return
  end
  if sending then
    notify_sending()
    return
  end
  if state.index > 1 then
    state.index = state.index - 1
    state.sel_line = 1
    state.custom = false
    draw_panel()
  end
end

local function panel_next_question()
  local state = panel_state
  if state == nil or not interaction.is_question(state.request) then
    vim.cmd('normal! l')
    return
  end
  if sending then
    notify_sending()
    return
  end
  if state.index < #state.request.questions and state.completed[state.index] ~= nil then
    state.index = state.index + 1
    state.sel_line = 1
    state.custom = false
    draw_panel()
  end
end

local function new_pending_state(request)
  return {
    request = request,
    index = 1,
    completed = {},
    picks = {},
    custom = false,
    dismissed = false,
    sel_line = 1,
  }
end

local function selected_labels(question, picks)
  local selected = {}
  for _, option in ipairs(question.options or {}) do
    if picks[option.label] then
      selected[#selected + 1] = option.label
    end
  end
  return selected
end

local function finish_current_question(custom_text, on_complete)
  local state = panel_state
  if state == nil or state.request == nil then
    return false
  end
  local request = state.request
  local question = request.questions[state.index]
  if question == nil then
    return false
  end
  if custom_text ~= nil then
    state.completed[state.index] = { custom = custom_text }
  else
    state.completed[state.index] = {}
  end
  if state.index < #request.questions then
    state.index = state.index + 1
    state.sel_line = 1
    state.custom = false
    draw_panel()
    if on_complete ~= nil then
      on_complete(true, true)
    end
    return true
  end
  if sending then
    notify_sending()
    return false
  end
  local answers = {}
  for index = 1, #request.questions do
    local answer = {
      questionId = request.questions[index].id,
      selected = selected_labels(request.questions[index], state.picks[index] or {}),
    }
    local custom = state.completed[index].custom
    if custom ~= nil then
      answer.custom = custom
    end
    answers[index] = answer
  end
  local sent_id = request.id
  local sent_index = state.index
  sending = true
  respond_and_finish(state, interaction.answer_params(request, answers), sent_id, sent_index, on_complete)
  return true
end

local function panel_row_action(state, lineno)
  if state == nil or state.request == nil then
    return nil
  end
  local request = state.request
  if interaction.is_approval(request) then
    local line = 1
    line = line + 1
    if type(request.reason) == 'string' and request.reason ~= '' then
      line = line + 1
    end
    if lineno == line then
      return { kind = 'allow' }
    end
    if lineno == line + 1 then
      return { kind = 'deny' }
    end
    return nil
  end
  if interaction.is_question(request) then
    local question = request.questions[state.index]
    if question == nil then
      return nil
    end
    local line = 1
    line = line + 1
    if type(question.detail) == 'string' and question.detail ~= '' then
      line = line + 1
    end
    for _, option in ipairs(question.options or {}) do
      if lineno == line then
        return { kind = 'option', label = option.label }
      end
      line = line + 1
    end
    if question.multiSelect then
      if lineno == line then
        return { kind = 'done' }
      end
      line = line + 1
    end
    if lineno == line then
      return { kind = 'custom' }
    end
  end
  return nil
end

local function panel_enter()
  local state = panel_state
  if state == nil or state.request == nil then
    return
  end
  if sending then
    notify_sending()
    return
  end
  local request = state.request
  local cursor_line = 1
  if panel_window_valid() then
    local ok, cursor = pcall(vim.api.nvim_win_get_cursor, panel_win)
    if ok and type(cursor) == 'table' and type(cursor[1]) == 'number' then
      cursor_line = cursor[1]
      state.sel_line = cursor_line
    end
  elseif type(state.sel_line) == 'number' then
    cursor_line = state.sel_line
  end
  local action = panel_row_action(state, cursor_line)
  if action == nil then
    return
  end
  if interaction.is_approval(request) then
    local allowed = action.kind == 'allow'
    local sent_id = request.id
    sending = true
    respond_and_finish(state, interaction.approval_params(request, allowed), sent_id, nil)
    return
  end
  if interaction.is_question(request) then
    local question = request.questions[state.index]
    if question == nil then
      return
    end
    if action.kind == 'done' then
      finish_current_question(nil)
      return
    end
    if action.kind == 'custom' then
      state.custom = true
      return_to_input()
      return
    end
    if action.kind == 'option' then
      if question.multiSelect then
        local picks = state.picks[state.index]
        if picks == nil then
          picks = {}
          state.picks[state.index] = picks
        end
        picks[action.label] = not picks[action.label]
        draw_panel()
        return
      end
      state.picks[state.index] = { [action.label] = true }
      finish_current_question(nil)
      return
    end
  end
end

local function keep_panel_pending()
  if panel_state ~= nil then
    if panel_window_valid() then
      panel_state.sel_line = vim.api.nvim_win_get_cursor(panel_win)[1]
    end
    retain_panel_state(panel_state)
    panel_state.dismissed = true
    hide_panel_window(true)
  end
end

local function panel_cancel()
  last_escape_ms = nil
  keep_panel_pending()
  return_to_input()
end

local function forget_panel_win()
  if panel_state ~= nil then
    keep_panel_pending()
  else
    panel_win = nil
    panel_float = nil
  end
end

local function wire_panel_buf(bufnr)
  vim.keymap.set('n', 'j', panel_down, { buffer = bufnr, silent = true })
  vim.keymap.set('n', 'k', panel_up, { buffer = bufnr, silent = true })
  vim.keymap.set('n', 'h', panel_prev_question, { buffer = bufnr, silent = true })
  vim.keymap.set('n', 'l', panel_next_question, { buffer = bufnr, silent = true })
  vim.keymap.set('n', '<CR>', panel_enter, { buffer = bufnr, silent = true })
  vim.keymap.set('n', '<Esc>', panel_cancel, { buffer = bufnr, silent = true })
  vim.keymap.set('n', '<C-j>', function()
    move_focus(1)
  end, { buffer = bufnr, silent = true })
  vim.keymap.set('n', '<C-k>', function()
    move_focus(-1)
  end, { buffer = bufnr, silent = true })
  local group = vim.api.nvim_create_augroup('dsh_nvim_chat_panel_' .. tostring(bufnr), { clear = true })
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    buffer = bufnr,
    callback = function()
      if panel_buf == bufnr then
        panel_buf = nil
      end
    end,
  })
end

local function ensure_panel()
  if not chat.is_open() then
    return false
  end
  if panel_window_valid() then
    ensure_panel_buf()
    wire_panel_buf(panel_buf)
    if vim.api.nvim_win_get_buf(panel_win) ~= panel_buf then
      vim.api.nvim_win_set_buf(panel_win, panel_buf)
    end
    return true
  end
  panel_win = nil
  panel_float = nil
  if not (type(input_win) == 'number' and vim.api.nvim_win_is_valid(input_win)) then
    return false
  end
  ensure_panel_buf()
  local anchor = queue_anchor_win() or input_win
  panel_float = float.open({
    buf = panel_buf,
    anchor_win = anchor,
    enter = false,
    title = ' DSH ',
    footer = ' j/k 移動  <CR> 決定  <Esc> 後回し ',
    width = 40,
    height = 1,
    close_keys = {},
    win_options = { cursorline = true, wrap = true },
    highlights = {
      FloatTitle = highlights.groups.panel_title,
      FloatBorder = highlights.groups.float_border,
      FloatFooter = highlights.groups.panel_footer,
      CursorLine = highlights.groups.panel_selected,
    },
  })
  panel_win = panel_float.win
  panel_anchor = anchor
  wire_panel_buf(panel_buf)
  return true
end

local function chat_tab_current()
  return tab_valid() and vim.api.nvim_get_current_tabpage() == tabpage
end

local function open_panel_for(request)
  if not ensure_panel() then
    return false
  end
  if request == nil or type(request.id) ~= 'string' then
    return false
  end
  local retained = retained_panels[request.id]
  local is_retained = retained ~= nil and retained.request == request
  if is_retained then
    panel_state = retained
  else
    panel_state = new_pending_state(request)
    retain_panel_state(panel_state)
  end
  if not is_retained then
    panel_state.sel_line = 1
  end
  panel_state.dismissed = false
  clear_pending_error()
  pending_error_owner = nil
  draw_panel()
  if chat_tab_current() and panel_window_valid() then
    focus_window(panel_win)
  end
  return true
end

local function reposition_panel(force)
  if not panel_visible() or not chat_tab_current() then
    return
  end
  local target = queue_anchor_win() or input_win
  if not force and panel_anchor == target then
    return
  end
  local state = panel_state
  local focused = vim.api.nvim_get_current_win() == panel_win
  suppress_panel_close = true
  close_panel_win()
  suppress_panel_close = false
  panel_state = state
  if ensure_panel() then
    draw_panel()
    if focused then
      focus_window(panel_win)
    end
  end
end

local function open_session_state()
  local appmod = app()
  if type(appmod.open_session_state) ~= 'function' then
    return nil
  end
  local ok, session_state = pcall(appmod.open_session_state)
  if not ok or type(session_state) ~= 'table' then
    return nil
  end
  return session_state
end

local QUEUE_NAME = 'dsh-nvim-queue'
local QUEUE_PANEL_MAX_LINES = 10
local QUEUE_PANEL_MAX_WIDTH = 100
local QUEUE_PANEL_MIN_WIDTH = 30
local QUEUE_PREVIEW_CHARS = 80

local queue_panel_win = nil
local queue_panel_float = nil
local queue_panel_buf = nil
local queue_panel_wired_buf = nil

local editing_queue = nil

local function queue_items()
  local appmod = app()
  if type(appmod.open_session_queue) ~= 'function' then
    return {}
  end
  local ok, items = pcall(appmod.open_session_queue)
  if not ok or type(items) ~= 'table' then
    return {}
  end
  return items
end

local function queue_item_index(item_id)
  for index, item in ipairs(queue_items()) do
    if item.id == item_id then
      return index
    end
  end
  return nil
end

local function queue_attachment_label(item)
  local image = false
  local file = false
  for _, kind in ipairs(item.attachments or {}) do
    if kind == 'image' then
      image = true
    elseif kind == 'file' then
      file = true
    end
  end
  if image and file then
    return '[画像/ファイル] '
  end
  if image then
    return '[画像] '
  end
  if file then
    return '[ファイル] '
  end
  return ''
end

local function queue_preview(item)
  local text = tostring(item.text or ''):gsub('[\r\n]+', ' ')
  if text == '' then
    return '(本文なし)'
  end
  if vim.fn.strchars(text) > QUEUE_PREVIEW_CHARS then
    return vim.fn.strcharpart(text, 0, QUEUE_PREVIEW_CHARS) .. '…'
  end
  return text
end

local function queue_edit_segment()
  if editing_queue == nil then
    return nil
  end
  local index = queue_item_index(editing_queue.id)
  return '編集中 #' .. (index ~= nil and tostring(index) or '?') .. '（:w 保存 / Esc 中止）'
end

local function refresh_edit_indicator()
  chat.update_statusline()
end

local function clear_queue_edit()
  editing_queue = nil
end

local function stop_queue_edit()
  clear_queue_edit()
  refresh_edit_indicator()
  open_queue_if_needed()
end

local function start_queue_edit(item)
  if item.editable ~= true then
    ui.show_warn('テキスト以外を含むため編集できません')
    return false
  end
  if not buf_valid(input_buf) then
    return false
  end
  editing_queue = { id = item.id, session_id = app().open_session_id() }
  local lines = vim.split(tostring(item.text or ''), '\n', { plain = true })
  if #lines == 0 then
    lines = { '' }
  end
  vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, lines)
  vim.bo[input_buf].modified = false
  refresh_edit_indicator()
  return_to_input()
  return true
end

local function sync_queue_edit_session()
  if editing_queue == nil then
    return
  end
  local session_id = app().open_session_id()
  if session_id == editing_queue.session_id then
    return
  end
  clear_queue_edit()
  refresh_edit_indicator()
  if session_id == nil then
    ui.show_warn('セッションが閉じたため編集を中止しました')
    return
  end
  if buf_valid(input_buf) then
    clear_input(input_buf)
  end
  ui.show_warn('セッションを切り替えたため編集を中止しました')
end

local function sync_queue_edit_items(warn)
  if editing_queue == nil then
    return
  end
  if queue_item_index(editing_queue.id) ~= nil then
    return
  end
  clear_queue_edit()
  refresh_edit_indicator()
  if warn then
    ui.show_warn('編集中のキュー項目はキューから消えました')
  end
end

local function save_queue_edit(bufnr, text)
  if text:find('%S') == nil then
    ui.show_warn('本文が空です')
    return
  end
  local item_id = editing_queue.id
  sending = true
  app().update_queue(item_id, 'edit', text, function(ok, err)
    sending = false
    if not ok then
      ui.show_error(type(err) == 'table' and err.message or 'キュー項目を保存できませんでした')
      return
    end
    if editing_queue ~= nil and editing_queue.id == item_id then
      clear_queue_edit()
      refresh_edit_indicator()
      if buf_valid(bufnr) and buf_text(bufnr) == text then
        clear_input(bufnr)
      end
      open_queue_if_needed()
    end
  end)
end

local function escape_input_normal()
  if editing_queue ~= nil then
    stop_queue_edit()
    return
  end
  escape_cancel_key()
end

local function escape_input_insert()
  if editing_queue ~= nil then
    vim.cmd('stopinsert')
    return
  end
  escape_from_insert_key()
end

local function queue_panel_valid()
  return queue_panel_float ~= nil and queue_panel_float.is_valid()
end

queue_anchor_win = function()
  if queue_panel_valid() then
    return queue_panel_win
  end
  return nil
end

local function focus_order()
  local order = {}
  if win_valid(hist_win) then
    order[#order + 1] = hist_win
  end
  if panel_visible() then
    order[#order + 1] = panel_win
  end
  if queue_panel_valid() then
    order[#order + 1] = queue_panel_win
  end
  if win_valid(input_win) then
    order[#order + 1] = input_win
  end
  return order
end

move_focus = function(delta)
  local order = focus_order()
  if #order == 0 then
    return
  end
  local current = vim.api.nvim_get_current_win()
  local index = nil
  for position, winid in ipairs(order) do
    if winid == current then
      index = position
      break
    end
  end
  if index == nil then
    index = delta < 0 and 1 or #order
  end
  local target = math.max(1, math.min(#order, index + delta))
  focus_window(order[target])
end

bottom_reserve = function()
  local reserve = 0
  if panel_window_valid() then
    reserve = reserve + vim.api.nvim_win_get_height(panel_win) + 2
  end
  if queue_panel_valid() then
    reserve = reserve + vim.api.nvim_win_get_height(queue_panel_win) + 2
  end
  return reserve
end

local function ensure_queue_panel_buf()
  if queue_panel_buf ~= nil and vim.api.nvim_buf_is_valid(queue_panel_buf) then
    return queue_panel_buf
  end
  queue_panel_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = queue_panel_buf })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = queue_panel_buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = queue_panel_buf })
  vim.api.nvim_set_option_value('buflisted', false, { buf = queue_panel_buf })
  pcall(vim.api.nvim_buf_set_name, queue_panel_buf, QUEUE_NAME)
  return queue_panel_buf
end

local function queue_panel_cursor(item_count)
  if not queue_panel_valid() then
    return 1
  end
  if vim.api.nvim_win_get_buf(queue_panel_win) ~= queue_panel_buf then
    return nil
  end
  local ok, cursor = pcall(vim.api.nvim_win_get_cursor, queue_panel_win)
  local line = ok and type(cursor) == 'table' and cursor[1] or 1
  if item_count == 0 then
    return 1
  end
  if line < 1 then
    return 1
  end
  if line > item_count then
    return item_count
  end
  return line
end

local function queue_panel_lines(items, selected)
  if #items == 0 then
    return { 'キューは空です' }
  end
  local lines = {}
  for index, item in ipairs(items) do
    local marker = index == selected and '>' or ' '
    lines[#lines + 1] = marker .. ' ' .. tostring(index) .. '. ' .. queue_attachment_label(item) .. queue_preview(item)
  end
  return lines
end

local function queue_panel_width(lines)
  local width = QUEUE_PANEL_MIN_WIDTH
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line) + 2)
  end
  return math.min(width, QUEUE_PANEL_MAX_WIDTH, math.max(QUEUE_PANEL_MIN_WIDTH, vim.o.columns - 4))
end

local function draw_queue_panel()
  if not queue_panel_valid() then
    return
  end
  local bufnr = ensure_queue_panel_buf()
  local items = queue_items()
  local selected = queue_panel_cursor(#items)
  if selected == nil then
    return
  end
  local lines = queue_panel_lines(items, selected)
  if not vim.deep_equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), lines) then
    vim.api.nvim_set_option_value('modifiable', true, { buf = bufnr })
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    vim.api.nvim_set_option_value('modifiable', false, { buf = bufnr })
  end
  local previous_height = vim.api.nvim_win_get_height(queue_panel_win)
  local next_height = math.max(1, math.min(#lines, QUEUE_PANEL_MAX_LINES))
  queue_panel_float.resize(queue_panel_width(lines), next_height)
  local cursor = vim.api.nvim_win_get_cursor(queue_panel_win)
  if cursor[1] ~= selected then
    pcall(vim.api.nvim_win_set_cursor, queue_panel_win, { selected, 0 })
  end
  if previous_height ~= next_height then
    reposition_panel(true)
  end
  apply_history_padding()
  if follow then
    scroll_bottom()
  end
end

local function close_queue_panel()
  if not queue_panel_valid() then
    queue_panel_win = nil
    queue_panel_float = nil
    reposition_panel()
    apply_history_padding()
    if follow then
      scroll_bottom()
    end
    return
  end
  local focused = vim.api.nvim_get_current_win() == queue_panel_win
  queue_panel_float.close()
  queue_panel_float = nil
  queue_panel_win = nil
  if focused and win_valid(input_win) then
    vim.api.nvim_set_current_win(input_win)
  end
  reposition_panel()
  apply_history_padding()
  if follow then
    scroll_bottom()
  end
end

local function queue_panel_selected()
  local items = queue_items()
  if #items == 0 then
    return nil
  end
  local selected = queue_panel_cursor(#items)
  if selected == nil then
    return nil
  end
  return items[selected]
end

local function run_queue_action(item_id, action, text)
  if sending then
    notify_sending()
    return
  end
  sending = true
  app().update_queue(item_id, action, text, function(ok, err)
    sending = false
    if ok then
      return
    end
    ui.show_error(type(err) == 'table' and err.message or 'キューの操作に失敗しました')
  end)
end

local function queue_panel_steer()
  local item = queue_panel_selected()
  if item == nil then
    return
  end
  local session_state = open_session_state()
  if session_state == nil or session_state.status ~= 'busy' then
    ui.show_warn('実行中のみ即時送信できます')
    return
  end
  run_queue_action(item.id, 'steer')
end

local function queue_panel_remove()
  local item = queue_panel_selected()
  if item ~= nil then
    run_queue_action(item.id, 'remove')
  end
end

local function queue_panel_edit()
  if sending then
    notify_sending()
    return
  end
  if buf_valid(input_buf) and buf_text(input_buf):find('%S') ~= nil then
    ui.show_warn('入力欄に下書きがあります')
    return
  end
  local item = queue_panel_selected()
  if item == nil then
    return
  end
  if item.editable ~= true then
    ui.show_warn('テキスト以外を含むため編集できません')
    return
  end
  close_queue_panel()
  start_queue_edit(item)
end

local function queue_panel_move(delta)
  local items = queue_items()
  if #items == 0 then
    return
  end
  local current = queue_panel_cursor(#items)
  if current == nil then
    return
  end
  local selected = current + delta
  if selected < 1 then
    selected = 1
  end
  if selected > #items then
    selected = #items
  end
  pcall(vim.api.nvim_win_set_cursor, queue_panel_win, { selected, 0 })
  draw_queue_panel()
end

local function wire_queue_panel_buf(bufnr)
  if queue_panel_wired_buf == bufnr then
    return
  end
  queue_panel_wired_buf = bufnr
  vim.keymap.set('n', 'j', function()
    queue_panel_move(1)
  end, { buffer = bufnr, silent = true })
  vim.keymap.set('n', 'k', function()
    queue_panel_move(-1)
  end, { buffer = bufnr, silent = true })
  vim.keymap.set('n', '<CR>', queue_panel_steer, { buffer = bufnr, silent = true })
  vim.keymap.set('n', 'e', queue_panel_edit, { buffer = bufnr, silent = true })
  vim.keymap.set('n', 'd', queue_panel_remove, { buffer = bufnr, silent = true })
  vim.keymap.set('n', 'q', close_queue_panel, { buffer = bufnr, silent = true })
  vim.keymap.set('n', '<Esc>', close_queue_panel, { buffer = bufnr, silent = true })
  vim.keymap.set('n', '<C-j>', function()
    move_focus(1)
  end, { buffer = bufnr, silent = true })
  vim.keymap.set('n', '<C-k>', function()
    move_focus(-1)
  end, { buffer = bufnr, silent = true })
  vim.api.nvim_create_autocmd('CursorMoved', {
    buffer = bufnr,
    callback = function()
      draw_queue_panel()
    end,
  })
end

function chat.open_queue_panel(focus)
  if not chat.is_open() then
    ui.show_warn('チャット画面が開かれていません')
    return false
  end
  if not chat_tab_current() then
    vim.api.nvim_set_current_tabpage(tabpage)
  end
  if not queue_panel_valid() then
    local bufnr = ensure_queue_panel_buf()
    queue_panel_float = float.open({
      buf = bufnr,
      anchor_win = input_win,
      enter = false,
      title = ' キュー ',
      footer = ' j/k 移動  <CR> 即時送信  e 編集  d 削除  q 閉じる ',
      width = QUEUE_PANEL_MIN_WIDTH,
      height = 1,
      close_keys = {},
      win_options = { cursorline = true, wrap = false },
      highlights = {
        Normal = highlights.groups.float_normal,
        FloatBorder = highlights.groups.float_border,
        FloatTitle = highlights.groups.panel_title,
        FloatFooter = highlights.groups.panel_footer,
        CursorLine = highlights.groups.panel_selected,
      },
    })
    queue_panel_win = queue_panel_float.win
    wire_queue_panel_buf(bufnr)
  end
  draw_queue_panel()
  reposition_panel()
  if focus ~= false then
    focus_window(queue_panel_win)
  end
  return true
end

open_queue_if_needed = function()
  if editing_queue ~= nil then
    return false
  end
  if not chat.is_open() or not chat_tab_current() then
    return false
  end
  if queue_panel_valid() then
    return false
  end
  if panel_visible() then
    return false
  end
  if #queue_items() == 0 then
    return false
  end
  chat.open_queue_panel(false)
  return true
end

function chat.refresh_queue()
  sync_queue_edit_session()
  if editing_queue ~= nil then
    sync_queue_edit_items(true)
  end
  if #queue_items() == 0 then
    close_queue_panel()
  else
    open_queue_if_needed()
    draw_queue_panel()
  end
  if editing_queue ~= nil then
    refresh_edit_indicator()
  end
end

local function send_from_input(bufnr)
  if sending then
    notify_sending()
    return
  end
  local captured = bufnr
  if captured == nil then
    captured = input_buf
  end
  if not buf_valid(captured) then
    return
  end
  local text = buf_text(captured)
  if editing_queue ~= nil then
    save_queue_edit(captured, text)
    return
  end
  local custom_state = panel_state
  local custom_answer = custom_state ~= nil
    and custom_state.custom
    and not custom_state.dismissed
    and interaction.is_question(custom_state.request)
  if custom_answer then
    if text:find('%S') == nil then
      clear_input(captured)
      return
    end
    finish_current_question(text, function(ok, matched)
      if state_is_dismissed(custom_state) then
        return
      end
      if not matched then
        return
      end
      if not ok then
        return
      end
      if buf_valid(captured) and buf_text(captured) == text then
        clear_input(captured)
      end
    end)
    return
  end
  if text:find('%S') == nil then
    clear_input(captured)
    return
  end
  if text:sub(1, 1) == '/' and text:find('\n', 1, true) == nil then
    local command_text = text:gsub('\r$', '')
    local name, args = command_text:match('^/(%S+)%s*(.*)$')
    if name == nil then
      return
    end
    local appmod = app()
    local session_id = type(appmod.open_session_id) == 'function' and appmod.open_session_id() or nil
    local local_command = type(appmod.local_command) == 'function' and appmod.local_command(name) or nil
    clear_input(captured)
    if local_command ~= nil then
      local_command(args)
      return
    end
    ui.show_info('/' .. name .. ' を実行中')
    local function finish(ok)
      if ok then
        return
      end
      local current_session = type(appmod.open_session_id) == 'function' and appmod.open_session_id() or nil
      if current_session ~= session_id then
        return
      end
      if buf_valid(captured) and buf_text(captured) == '' then
        vim.api.nvim_buf_set_lines(captured, 0, -1, false, { command_text })
        vim.bo[captured].modified = false
      end
    end
    local called, dispatch_error = pcall(appmod.run_command, command_text, finish)
    if not called then
      error(dispatch_error, 0)
    end
    return
  end
  sending = true
  local finished = false
  local function finish(ok)
    if finished then
      return
    end
    finished = true
    sending = false
    if not buf_valid(captured) then
      return
    end
    if ok and buf_text(captured) == text then
      clear_input(captured)
    end
  end
  local called, dispatched = pcall(app().submit, text, finish)
  if not called then
    if not finished then
      finish(false)
    end
    error(dispatched, 0)
  end
  if not dispatched and not finished then
    finish(false)
  end
end

local function command_candidates(prefix)
  local appmod = app()
  if type(appmod.command_list) ~= 'function' then
    return {}
  end
  local items = {}
  for _, command in ipairs(appmod.command_list()) do
    local word = '/' .. command.name
    if word ~= prefix and word:sub(1, #prefix):lower() == prefix:lower() then
      items[#items + 1] = {
        word = word,
        abbr = command.name,
        menu = command.description or '',
        info = command.hint or '',
        kind = command.local_command and 'local' or 'command',
      }
    end
  end
  return items
end

local function slash_complete()
  if input_buf == nil or vim.api.nvim_get_current_buf() ~= input_buf then
    return
  end
  if vim.api.nvim_get_mode().mode:sub(1, 1) ~= 'i' then
    return
  end
  local line = vim.api.nvim_get_current_line()
  local cursor = vim.api.nvim_win_get_cursor(0)[2]
  if cursor ~= #line then
    return
  end
  local prefix = line:match('^(/%S*)$')
  if prefix == nil then
    return
  end
  local items = command_candidates(prefix)
  if #items == 0 then
    return
  end
  pcall(vim.fn.complete, 1, items)
end

local function find_named_buffer(name)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      local full_name = vim.api.nvim_buf_get_name(bufnr)
      if full_name == name or full_name:sub(-#name - 1) == '/' .. name then
        return bufnr
      end
    end
  end
  return nil
end

local function ensure_input_buf()
  if input_buf ~= nil and vim.api.nvim_buf_is_valid(input_buf) and wired_bufnr == input_buf then
    return input_buf
  end
  local existing = find_named_buffer(INPUT_NAME)
  if existing ~= nil then
    input_buf = existing
  elseif input_buf == nil or not vim.api.nvim_buf_is_valid(input_buf) then
    input_buf = vim.api.nvim_create_buf(false, true)
    pcall(vim.api.nvim_buf_set_name, input_buf, INPUT_NAME)
  end
  if wired_bufnr == input_buf then
    return input_buf
  end
  wired_bufnr = input_buf
  vim.api.nvim_set_option_value('buftype', 'acwrite', { buf = input_buf })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = input_buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = input_buf })
  pcall(vim.api.nvim_set_option_value, 'completeopt', 'menuone,noselect,noinsert', { buf = input_buf })
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    group = group_id,
    buffer = input_buf,
    callback = function(event)
      send_from_input(event.buf)
    end,
  })
  vim.api.nvim_create_autocmd('TextChangedI', {
    group = group_id,
    buffer = input_buf,
    callback = slash_complete,
  })
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'InsertLeave' }, {
    group = group_id,
    buffer = input_buf,
    callback = function(event)
      vim.bo[event.buf].modified = false
    end,
  })
  vim.keymap.set({ 'n', 'i' }, '<C-c>', cancel, { buffer = input_buf, silent = true })
  vim.keymap.set('n', '<Esc>', escape_input_normal, { buffer = input_buf, silent = true })
  vim.keymap.set('i', '<Esc>', escape_input_insert, { buffer = input_buf, silent = true })
  vim.keymap.set('n', '<C-j>', function()
    move_focus(1)
  end, { buffer = input_buf, silent = true })
  vim.keymap.set('n', '<C-k>', function()
    move_focus(-1)
  end, { buffer = input_buf, silent = true })
  return input_buf
end

local function current_transcript()
  local ok, bufnr = pcall(function()
    return app().current_transcript_buffer()
  end)
  if ok and type(bufnr) == 'number' then
    return bufnr
  end
  return nil
end

local function visible_session_id()
  if not chat.is_open() then
    return nil
  end
  local bufnr = vim.api.nvim_win_get_buf(hist_win)
  if bufnr == current_transcript() then
    local ok, session_id = pcall(function()
      return app().open_session_id()
    end)
    if ok and type(session_id) == 'string' and session_id ~= '' then
      return session_id
    end
  end
  local ok, session_id = pcall(function()
    return app().session_id_for_buffer(bufnr)
  end)
  if ok and type(session_id) == 'string' and session_id ~= '' then
    return session_id
  end
  return nil
end

local function literal_text(text)
  return text:gsub('[\r\n]+', ' '):gsub('%%', '%%%%')
end

local function visible_meta()
  local session_id = visible_session_id()
  if session_id == nil then
    return nil, nil
  end
  local appmod = app()
  if type(appmod.open_session_id) ~= 'function' or type(appmod.open_session_meta) ~= 'function' then
    return nil, session_id
  end
  local ok_id, open_id = pcall(appmod.open_session_id)
  if not ok_id or open_id ~= session_id then
    return nil, session_id
  end
  local ok_meta, meta = pcall(appmod.open_session_meta)
  if not ok_meta or type(meta) ~= 'table' then
    return nil, session_id
  end
  return meta, session_id
end

local function model_route(meta)
  if
    meta == nil
    or type(meta.provider) ~= 'string'
    or meta.provider == ''
    or type(meta.model) ~= 'string'
    or meta.model == ''
  then
    return '--'
  end
  local text = meta.provider .. '/' .. meta.model
  if type(meta.effort) == 'string' and meta.effort ~= '' then
    text = text .. ':' .. meta.effort
  end
  return text
end

local function permission_text(meta)
  if meta == nil or type(meta.permission) ~= 'string' or meta.permission == '' then
    return '--'
  end
  return meta.permission
end

local function meta_label(meta)
  return (model_route(meta) .. ' · ' .. permission_text(meta)):gsub('[\r\n]+', ' ')
end

local STATUS_INTERVAL_MS = 1000

local function elapsed_text(elapsed_ms)
  local seconds = math.max(0, math.floor(elapsed_ms / 1000))
  if seconds < 60 then
    return seconds .. '秒'
  end
  return math.floor(seconds / 60) .. '分'
end

local function turn_segment(session_state, now_ms)
  local status = nil
  if type(session_state) == 'table' then
    status = session_state.status
  end
  if status == 'busy' then
    local started_at = session_state.turn_started_at
    if type(started_at) ~= 'number' then
      return '実行中'
    end
    return '実行中 ' .. elapsed_text(now_ms - started_at)
  end
  if status == 'idle' then
    return '待機中'
  end
  if status == 'error' then
    return 'エラー'
  end
  return '--'
end

local function trimmed_decimal(value)
  return (string.format('%.1f', value):gsub('%.0$', ''))
end

local function compact_count(value)
  local millions = value / 1000000
  if millions >= 0.99995 then
    return trimmed_decimal(millions) .. 'M'
  end
  local thousands = value / 1000
  if thousands >= 0.99995 then
    return trimmed_decimal(thousands) .. 'k'
  end
  return trimmed_decimal(value)
end

local function metrics_of(session_state)
  if type(session_state) ~= 'table' then
    return nil
  end
  return session_state.metrics
end

local function context_segment(session_state)
  local source = metrics_of(session_state)
  local used = metrics.field(source, 'prompt_tokens')
  local limit = metrics.field(source, 'context_window')
  if limit ~= nil and limit <= 0 then
    limit = nil
  end
  if used ~= nil and limit ~= nil then
    local percent = math.floor(used / limit * 100 + 0.5)
    return 'ctx ' .. percent .. '% ' .. compact_count(used) .. '/' .. compact_count(limit)
  end
  if used ~= nil then
    return 'ctx ' .. compact_count(used)
  end
  if limit ~= nil then
    return 'ctx --/' .. compact_count(limit)
  end
  return 'ctx --'
end

local function speed_segment(session_state)
  local speed = metrics.field(metrics_of(session_state), 'tokens_per_second')
  if speed == nil then
    return '-- tok/s'
  end
  return trimmed_decimal(speed) .. ' tok/s'
end

local STATUS_GROUPS = {
  busy = highlights.groups.status_busy,
  idle = highlights.groups.status_idle,
  error = highlights.groups.status_error,
}

local function status_segment(group, text)
  return '%#' .. group .. '#' .. literal_text(text) .. '%*'
end

local function turn_group(session_state)
  if type(session_state) == 'table' then
    return STATUS_GROUPS[session_state.status] or highlights.groups.status_unknown
  end
  return highlights.groups.status_unknown
end

local function statusline_highlighted_segments(session_state, now_ms)
  if type(session_state) ~= 'table' then
    return { { group = turn_group(session_state), text = turn_segment(session_state, now_ms) } }
  end
  return {
    { group = turn_group(session_state), text = turn_segment(session_state, now_ms) },
    { group = highlights.groups.status_context, text = context_segment(session_state) },
    { group = highlights.groups.status_speed, text = speed_segment(session_state) },
  }
end

local function statusline_segments(session_state, now_ms)
  local segments = {}
  for index, segment in ipairs(statusline_highlighted_segments(session_state, now_ms)) do
    segments[index] = segment.text
  end
  return segments
end

local function statusline_text(session_state, now_ms)
  return table.concat(statusline_segments(session_state, now_ms), '  ')
end

local function statusline_highlighted(session_state, now_ms)
  local segments = statusline_highlighted_segments(session_state, now_ms)
  local edit = queue_edit_segment()
  if edit ~= nil then
    table.insert(segments, 1, { group = highlights.groups.status_busy, text = edit })
  end
  local parts = {}
  for index, segment in ipairs(segments) do
    parts[index] = status_segment(segment.group, segment.text)
  end
  return table.concat(parts, '  ')
end

local function resolve_statusline(session_state, now_ms)
  local hook = ui.hook('statusline')
  if hook ~= nil then
    local text = hook({ session_state = session_state, now_ms = now_ms })
    if type(text) == 'string' then
      return text
    end
  end
  return statusline_highlighted(session_state, now_ms)
end

local function stop_status_timer()
  if status_timer == nil then
    return
  end
  status_timer:stop()
  status_timer:close()
  status_timer = nil
end

local function apply_statusline()
  if not chat.is_open() then
    stop_status_timer()
    return
  end
  local session_state = open_session_state()
  if win_valid(zone_win) then
    local text = resolve_statusline(session_state, os.time() * 1000)
    pcall(vim.api.nvim_set_option_value, 'statusline', text, { win = zone_win })
  end
  if session_state == nil or session_state.status ~= 'busy' then
    stop_status_timer()
    return
  end
  if status_timer ~= nil then
    return
  end
  local timer = vim.uv.new_timer()
  if timer == nil then
    return
  end
  status_timer = timer
  status_timer:start(STATUS_INTERVAL_MS, STATUS_INTERVAL_MS, function()
    vim.schedule(apply_statusline)
  end)
end

local function title_text(session_id)
  local appmod = app()
  if type(appmod.open_session_id) == 'function' and type(appmod.open_session_title) == 'function' then
    local ok_id, open_id = pcall(appmod.open_session_id)
    if ok_id and open_id == session_id then
      local ok_title, title = pcall(appmod.open_session_title)
      if ok_title and type(title) == 'string' and title ~= '' then
        return literal_text(title)
      end
    end
  end
  return literal_text(session_id)
end

local function winbar_text(kind, context, default)
  local hook = ui.hook('winbar')
  if hook == nil then
    return default
  end
  local text = hook(kind, context)
  if type(text) == 'string' then
    return text
  end
  return default
end

local function apply_winbars()
  local meta, session_id = visible_meta()
  local title = ''
  local meta_line = ''
  local context = { session_id = session_id, meta = meta, title = '' }
  if session_id ~= nil then
    context.title = title_text(session_id)
    title = '%#'
      .. highlights.groups.winbar_brand
      .. '#dsh%* %#'
      .. highlights.groups.winbar_title
      .. '#'
      .. context.title
      .. '%*'
    meta_line = ' ' .. meta_label(meta) .. ' '
  end
  title = winbar_text('history', context, title)
  meta_line = winbar_text('input', context, meta_line)
  if win_valid(hist_win) then
    pcall(vim.api.nvim_set_option_value, 'winbar', title, { win = hist_win })
  end
  if input_float ~= nil and input_float.is_valid() then
    input_float.set_title(meta_line)
  end
end

local function apply_decorations()
  apply_winbars()
  apply_statusline()
end

local function input_float_valid()
  return input_float ~= nil and input_float.is_valid()
end

local function input_width()
  local available = vim.o.columns
  if win_valid(zone_win) then
    available = vim.api.nvim_win_get_width(zone_win)
  end
  return math.max(INPUT_MIN_WIDTH, available - 4)
end

local function hidden_statusline()
  return 'StatusLine:'
    .. highlights.groups.history_statusline
    .. ',StatusLineNC:'
    .. highlights.groups.history_statusline
end

local function open_input_float()
  ensure_input_buf()
  if input_float_valid() then
    input_float.resize(input_width(), INPUT_HEIGHT)
    return input_win
  end
  input_float = float.open({
    buf = input_buf,
    relative = 'win',
    win = zone_win,
    width = input_width(),
    height = INPUT_HEIGHT,
    title = '',
    close_keys = {},
    win_options = { wrap = true },
    highlights = {
      Normal = highlights.groups.input_normal,
      FloatBorder = highlights.groups.input_border,
      FloatTitle = highlights.groups.input_title,
    },
  })
  vim.api.nvim_set_option_value('statusline', ' ', { win = input_float.win })
  input_win = input_float.win
  return input_win
end

local function zone_valid()
  return win_valid(zone_win)
end

local function ensure_zone_buf()
  if zone_buf ~= nil and vim.api.nvim_buf_is_valid(zone_buf) then
    return zone_buf
  end
  local existing = find_named_buffer(INPUT_ZONE_NAME)
  if existing ~= nil then
    zone_buf = existing
    return zone_buf
  end
  zone_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = zone_buf })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = zone_buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = zone_buf })
  vim.api.nvim_set_option_value('buflisted', false, { buf = zone_buf })
  pcall(vim.api.nvim_buf_set_name, zone_buf, INPUT_ZONE_NAME)
  return zone_buf
end

local function open_zone()
  if zone_valid() then
    return zone_win
  end
  if input_float_valid() then
    input_win = nil
    input_float.close()
    input_float = nil
  end
  if win_valid(hist_win) then
    vim.api.nvim_set_current_win(hist_win)
  end
  ensure_zone_buf()
  vim.cmd('belowright split')
  zone_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(zone_win, zone_buf)
  vim.api.nvim_win_set_height(zone_win, INPUT_ZONE_HEIGHT)
  vim.api.nvim_set_option_value('winfixheight', true, { win = zone_win })
  vim.api.nvim_set_option_value('winbar', '', { win = zone_win })
  vim.api.nvim_set_option_value('statusline', ' ', { win = zone_win })
  vim.api.nvim_set_option_value('number', false, { win = zone_win })
  vim.api.nvim_set_option_value('signcolumn', 'no', { win = zone_win })
  vim.api.nvim_set_option_value('cursorline', false, { win = zone_win })
  vim.api.nvim_set_option_value('wrap', false, { win = zone_win })
  vim.api.nvim_set_option_value('winhighlight', hidden_statusline(), { win = zone_win })
  return zone_win
end

local function discard_empty_buffer(bufnr)
  if type(bufnr) ~= 'number' or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if vim.api.nvim_buf_get_name(bufnr) ~= '' then
    return
  end
  if vim.api.nvim_get_option_value('modified', { buf = bufnr }) then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  if #lines ~= 1 or lines[1] ~= '' then
    return
  end
  if #vim.fn.win_findbuf(bufnr) > 0 then
    return
  end
  pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
end

local function request_for_visible()
  local ok, request = pcall(function()
    local session_id = visible_session_id()
    if session_id == nil then
      return nil
    end
    if app().pending_session ~= nil then
      local req = app().pending_session()
      if type(req) == 'table' and req.sessionId == session_id and interaction.is_valid(req) then
        return req
      end
    end
    return nil
  end)
  if ok then
    return request
  end
  return nil
end

local function sync_panel_with_pending(force)
  if not chat.is_open() then
    if panel_state ~= nil then
      retain_panel_state(panel_state)
      hide_panel_window(false)
    end
    return false
  end
  if not force and not chat_tab_current() then
    return false
  end
  if panel_win ~= nil and not panel_window_valid() then
    forget_panel_win()
  end
  local request = request_for_visible()
  if request == nil then
    if panel_state ~= nil then
      discard_panel_state(panel_state)
      pending_error = nil
      pending_error_owner = nil
      hide_panel_window(false)
    end
    return false
  end
  if panel_state ~= nil and panel_state.request ~= nil and panel_state.request.id ~= request.id then
    clear_pending_error()
  end
  if pending_error_owner ~= nil and pending_error_owner.request.id ~= request.id then
    clear_pending_error()
  end
  if panel_state ~= nil and panel_state.request ~= nil and panel_state.request.id == request.id then
    if panel_state.dismissed and not force then
      hide_panel_window(true)
      return false
    end
    panel_state.dismissed = false
    retain_panel_state(panel_state)
    if not panel_window_valid() then
      if not ensure_panel() then
        return false
      end
    end
    draw_panel()
    if chat_tab_current() and panel_window_valid() then
      focus_window(panel_win)
    end
    return true
  end
  if panel_state ~= nil then
    discard_panel_state(panel_state)
    pending_error = nil
    pending_error_owner = nil
    hide_panel_window(true)
  end
  return open_panel_for(request) == true
end

function chat.on_pending()
  sync_panel_with_pending(false)
end

vim.api.nvim_create_autocmd('TabEnter', {
  group = group_id,
  callback = function()
    if tab_valid() and vim.api.nvim_get_current_tabpage() == tabpage then
      rerender_history()
      sync_panel_with_pending(true)
      chat.refresh_queue()
      reposition_panel()
    end
  end,
})

local closing_chat = false

local function replace_with_empty_buffer(winid)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('bufhidden', 'wipe', { buf = bufnr })
  vim.api.nvim_win_set_buf(winid, bufnr)
  vim.api.nvim_set_option_value('winfixheight', false, { win = winid })
  vim.api.nvim_set_option_value('wrap', false, { win = winid })
  vim.api.nvim_set_option_value('signcolumn', 'auto', { win = winid })
  vim.api.nvim_set_option_value('breakindent', false, { win = winid })
  vim.api.nvim_set_option_value('winbar', '', { win = winid })
  vim.api.nvim_set_option_value('statusline', '', { win = winid })
  vim.api.nvim_set_option_value('winhighlight', '', { win = winid })
end

local function schedule_chat_close()
  if closing_chat then
    return
  end
  closing_chat = true
  local winids = { queue_panel_win, panel_win, input_win, zone_win, hist_win }
  vim.schedule(function()
    local ok, err = pcall(function()
      if chat.is_open() then
        return
      end
      for _, winid in pairs(winids) do
        if win_valid(winid) then
          if #vim.api.nvim_list_wins() == 1 then
            replace_with_empty_buffer(winid)
          else
            vim.api.nvim_win_close(winid, true)
          end
        end
      end
    end)
    closing_chat = false
    if not ok then
      error(err, 0)
    end
  end)
end

vim.api.nvim_create_autocmd('WinClosed', {
  group = group_id,
  callback = function(event)
    if suppress_panel_close then
      return
    end
    local winid = event.file ~= nil and tonumber(event.file) or nil
    if winid == nil or closing_chat then
      return
    end
    if winid == input_win or winid == hist_win or winid == zone_win then
      schedule_chat_close()
      return
    end
    if winid == queue_panel_win then
      queue_panel_win = nil
      queue_panel_float = nil
      vim.schedule(reposition_panel)
      return
    end
    if panel_state ~= nil and winid == panel_win then
      keep_panel_pending()
    end
  end,
})

vim.api.nvim_create_autocmd('WinResized', {
  group = group_id,
  callback = function()
    if input_float_valid() then
      input_float.resize(input_width(), INPUT_HEIGHT)
    end
    if chat_tab_current() then
      draw_panel()
      draw_queue_panel()
    end
    if not win_valid(hist_win) then
      return
    end
    local ok, event = pcall(function()
      return vim.v.event
    end)
    local windows = ok and event.windows or nil
    if windows ~= nil and not vim.tbl_contains(windows, hist_win) then
      return
    end
    schedule_history_rerender()
  end,
})

vim.api.nvim_create_autocmd('VimResized', {
  group = group_id,
  callback = function()
    if input_float_valid() then
      input_float.resize(input_width(), INPUT_HEIGHT)
    end
    if chat_tab_current() then
      draw_panel()
      draw_queue_panel()
    end
  end,
})

vim.api.nvim_create_autocmd('WinEnter', {
  group = group_id,
  callback = function()
    if zone_guard or not zone_valid() or vim.api.nvim_get_current_win() ~= zone_win then
      return
    end
    if not chat.is_open() or not input_float_valid() then
      return
    end
    zone_guard = true
    vim.schedule(function()
      zone_guard = false
      if chat.is_open() and input_float_valid() then
        vim.api.nvim_set_current_win(input_win)
      end
    end)
  end,
})

function chat.show(bufnr)
  if not chat.is_open() then
    return
  end
  if panel_win ~= nil and not panel_window_valid() then
    forget_panel_win()
  end
  local current_bufnr = vim.api.nvim_win_get_buf(hist_win)
  local switching = bufnr ~= current_bufnr
  if panel_state ~= nil and switching then
    if panel_window_valid() then
      panel_state.sel_line = vim.api.nvim_win_get_cursor(panel_win)[1]
    end
    retain_panel_state(panel_state)
    hide_panel_window(true)
    panel_state = nil
  end
  vim.api.nvim_win_set_buf(hist_win, bufnr)
  vim.api.nvim_set_option_value('wrap', true, { win = hist_win })
  vim.api.nvim_set_option_value('signcolumn', 'yes:1', { win = hist_win })
  vim.api.nvim_set_option_value('breakindent', true, { win = hist_win })
  vim.api.nvim_set_option_value('cursorline', true, { win = hist_win })
  vim.api.nvim_set_option_value('cursorlineopt', 'line', { win = hist_win })
  vim.api.nvim_set_option_value('statusline', ' ', { win = hist_win })
  vim.api.nvim_set_option_value(
    'winhighlight',
    hidden_statusline()
      .. ',WinBar:'
      .. highlights.groups.winbar_normal
      .. ',Cursor:'
      .. highlights.groups.history_cursor
      .. ',CursorLineSign:'
      .. highlights.groups.history_cursor,
    { win = hist_win }
  )
  vim.keymap.set('n', '<CR>', fold_toggle, { buffer = bufnr, silent = true })
  vim.keymap.set({ 'n', 'i' }, '<C-c>', cancel, { buffer = bufnr, silent = true })
  vim.keymap.set('n', '<Esc>', escape_cancel_key, { buffer = bufnr, silent = true })
  vim.keymap.set('i', '<Esc>', escape_from_insert_key, { buffer = bufnr, silent = true })
  vim.keymap.set('n', '<C-j>', function()
    move_focus(1)
  end, { buffer = bufnr, silent = true })
  vim.keymap.set('n', '<C-k>', function()
    move_focus(-1)
  end, { buffer = bufnr, silent = true })
  ui.apply_folds(hist_win)
  if switching then
    ui.rerender(bufnr)
  end
  apply_history_padding()
  apply_decorations()
  chat.refresh_queue()
  follow = true
  scroll_bottom()
  if switching then
    sync_panel_with_pending(true)
  end
end

function chat.show_placeholder()
  if not chat.is_open() then
    return
  end
  chat.show(ensure_placeholder())
end

function chat.on_render(bufnr)
  if not chat.is_open() then
    return
  end
  if vim.api.nvim_win_get_buf(hist_win) ~= bufnr then
    return
  end
  apply_history_padding()
  if follow then
    scroll_bottom()
  end
end

function chat.update_winbar()
  apply_winbars()
end

function chat.update_statusline()
  apply_statusline()
end

function chat.open(target_bufnr)
  if chat.is_open() then
    if vim.api.nvim_get_current_tabpage() ~= tabpage then
      prev_tab = vim.api.nvim_get_current_tabpage()
    end
    vim.api.nvim_set_current_tabpage(tabpage)
    open_input_float()
    vim.api.nvim_win_set_buf(input_win, input_buf)
    if target_bufnr ~= nil then
      chat.show(target_bufnr)
    end
    sync_panel_with_pending(true)
    apply_decorations()
    if panel_state == nil then
      vim.api.nvim_set_current_win(input_win)
    end
    return
  end
  local spare_buf = nil
  if tab_valid() then
    if vim.api.nvim_get_current_tabpage() ~= tabpage then
      prev_tab = vim.api.nvim_get_current_tabpage()
    end
    vim.api.nvim_set_current_tabpage(tabpage)
    if not win_valid(hist_win) then
      if input_float_valid() then
        input_win = nil
        input_float.close()
        input_float = nil
      end
      if win_valid(zone_win) then
        hist_win = zone_win
        zone_win = nil
      else
        hist_win = vim.api.nvim_get_current_win()
      end
    end
  else
    prev_tab = vim.api.nvim_get_current_tabpage()
    vim.cmd('tabnew')
    spare_buf = vim.api.nvim_get_current_buf()
    tabpage = vim.api.nvim_get_current_tabpage()
    hist_win = vim.api.nvim_get_current_win()
  end
  open_zone()
  open_input_float()
  vim.api.nvim_win_set_buf(input_win, input_buf)
  chat.show(target_bufnr or current_transcript() or ensure_placeholder())
  sync_panel_with_pending(true)
  discard_empty_buffer(spare_buf)
  apply_decorations()
  if panel_state == nil then
    vim.api.nvim_set_current_win(input_win)
  end
end

function chat.toggle()
  if tab_valid() and vim.api.nvim_get_current_tabpage() == tabpage then
    if type(prev_tab) == 'number' and vim.api.nvim_tabpage_is_valid(prev_tab) and prev_tab ~= tabpage then
      vim.api.nvim_set_current_tabpage(prev_tab)
    else
      vim.cmd('tabprevious')
    end
    return
  end
  chat.open()
end

function chat.focus_input()
  return_to_input_impl()
end

-- テスト用シーム。時刻を注入してダブルEsc検知を検証するためのもので、本番コードからは呼ばない
chat._escape_cancel = escape_cancel
chat._escape_from_insert = escape_from_insert
chat._command_candidates = command_candidates
chat._statusline_segments = statusline_segments
chat._statusline_text = statusline_text
chat._stop_status_timer = stop_status_timer
chat._status_timer_active = function()
  return status_timer ~= nil
end

return chat
