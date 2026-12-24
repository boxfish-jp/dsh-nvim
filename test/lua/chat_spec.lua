local support = require('support')
local close_extra_tabs = support.close_extra_tabs
local status_line = support.status_line
local ui = require('dsh_nvim.ui')

local submitted
local submit_result
local defer_submit
local pending_submit_cb
local cancel_calls
local transcript_buf
local chat_notified
local chat_notified_levels
local run_command_lines
local run_command_result
local defer_command
local pending_command_cb
local local_command_name
local local_command_ran
local local_command_args
local command_items
local queue_items
local queue_actions
local queue_action_result
local queue_action_error
local queue_state
local defer_queue_action
local pending_queue_action_cb

local function make_transcript(lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  return buf
end

local function fresh_chat()
  close_extra_tabs()
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(bufnr)
    if name:sub(-#'dsh-nvim-pending') == 'dsh-nvim-pending' or name:sub(-#'dsh-nvim-queue') == 'dsh-nvim-queue' then
      vim.api.nvim_buf_delete(bufnr, { force = true })
    elseif name:sub(-#'dsh-nvim-input') == 'dsh-nvim-input' then
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '' })
      vim.bo[bufnr].modified = false
    end
  end
  package.loaded['dsh_nvim.chat'] = nil
  submitted = {}
  submit_result = true
  defer_submit = false
  pending_submit_cb = nil
  run_command_lines = {}
  run_command_result = true
  defer_command = false
  pending_command_cb = nil
  local_command_name = nil
  local_command_ran = false
  local_command_args = nil
  command_items = {
    { name = 'model', description = 'モデルとエフォートを選ぶ (local)', local_command = true },
    { name = 'permission', description = '権限を選ぶ (local picker)', local_command = true },
    { name = 'compact', description = '会話を圧縮する' },
  }
  cancel_calls = 0
  queue_items = {}
  queue_actions = {}
  queue_action_result = true
  queue_action_error = nil
  queue_state = { status = 'idle' }
  defer_queue_action = false
  pending_queue_action_cb = nil
  transcript_buf = nil
  chat_notified = {}
  chat_notified_levels = {}
  local saved_notify = package.loaded['dsh_nvim'] and package.loaded['dsh_nvim'].saved_notify or vim.notify
  vim.notify = function(message, level)
    chat_notified[#chat_notified + 1] = message
    chat_notified_levels[#chat_notified_levels + 1] = level
  end
  local fake = {
    submit = function(text, callback)
      submitted[#submitted + 1] = text
      if defer_submit then
        pending_submit_cb = callback
        return true
      end
      if callback ~= nil then
        callback(submit_result)
      end
      return submit_result
    end,
    cancel = function()
      cancel_calls = cancel_calls + 1
    end,
    run_command = function(line, callback)
      run_command_lines[#run_command_lines + 1] = line
      if defer_command then
        pending_command_cb = callback
        return true
      end
      if callback ~= nil then
        callback(run_command_result)
      end
      return true
    end,
    local_command = function(name)
      local_command_name = name
      if name == 'model' or name == 'permission' then
        return function(args)
          local_command_ran = true
          local_command_args = args
        end
      end
      return nil
    end,
    command_list = function()
      return command_items
    end,
    current_transcript_buffer = function()
      return transcript_buf
    end,
    open_session_queue = function()
      return queue_items
    end,
    open_session_state = function()
      return queue_state
    end,
    update_queue = function(item_id, action, text, callback)
      queue_actions[#queue_actions + 1] = { id = item_id, action = action, text = text }
      if defer_queue_action then
        pending_queue_action_cb = callback
        return true
      end
      if callback ~= nil then
        callback(queue_action_result, queue_action_error)
      end
      return true
    end,
  }
  package.loaded['dsh_nvim'] = fake
  package.loaded['dsh_nvim.init'] = fake
  fake.saved_notify = saved_notify
  return require('dsh_nvim.chat')
end

local function chat_wins()
  local wins = vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())
  local hist = nil
  local input = nil
  for _, winid in ipairs(wins) do
    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
    if name:sub(-#'dsh-nvim-input') == 'dsh-nvim-input' then
      input = winid
    elseif
      name:sub(-#'dsh-nvim-queue') ~= 'dsh-nvim-queue' and name:sub(-#'dsh-nvim-pending') ~= 'dsh-nvim-pending'
    then
      hist = winid
    end
  end
  return hist, input
end

local function has_zone_buffer()
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if
      vim.api.nvim_buf_is_valid(bufnr)
      and vim.api.nvim_buf_get_name(bufnr):sub(-#'dsh-nvim-input-zone') == 'dsh-nvim-input-zone'
    then
      return true
    end
  end
  return false
end

local function float_wins()
  local floats = {}
  for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())) do
    if vim.api.nvim_win_get_config(winid).relative ~= '' then
      floats[#floats + 1] = winid
    end
  end
  return floats
end

local function keymap_of(bufnr, mode, lhs)
  for _, map in ipairs(vim.api.nvim_buf_get_keymap(bufnr, mode)) do
    if map.lhs:lower() == lhs:lower() then
      return map
    end
  end
  return nil
end

local function empty_unnamed_loaded_count()
  local count = 0
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if
      vim.api.nvim_buf_is_valid(bufnr)
      and vim.api.nvim_buf_get_name(bufnr) == ''
      and vim.api.nvim_buf_is_loaded(bufnr)
      and not vim.api.nvim_get_option_value('modified', { buf = bufnr })
    then
      local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
      if #lines == 1 and lines[1] == '' then
        count = count + 1
      end
    end
  end
  return count
end

describe('chat window', function()
  local function title_bar(text)
    return '%#DshNvimWinbarBrand#dsh%* %#DshNvimWinbarTitle#' .. text .. '%*'
  end

  local function meta_bar(route, permission)
    return ' ' .. route .. ' · ' .. permission .. ' '
  end

  local function input_winbar(winid)
    return vim.api.nvim_get_option_value('winbar', { win = winid })
  end

  local function open_with(meta, title)
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    package.loaded['dsh_nvim'].open_session_id = function()
      return 's1'
    end
    package.loaded['dsh_nvim'].open_session_meta = function()
      return meta
    end
    package.loaded['dsh_nvim'].open_session_title = function()
      return title
    end
    chat.open()
    local hist, input = chat_wins()
    return chat, hist, input
  end

  local function open_history(count)
    local chat = fresh_chat()
    local lines = {}
    for i = 1, count do
      lines[i] = 'line ' .. i
    end
    transcript_buf = make_transcript(lines)
    chat.open()
    local hist, input = chat_wins()
    return chat, hist, input
  end

  it('開くとチャットのタブができて入力にフォーカスする', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    local tabs_before = #vim.api.nvim_list_tabpages()
    chat.open()
    check_eq(#vim.api.nvim_list_tabpages(), tabs_before + 1)
    check_true(chat.is_open())
    local hist, input = chat_wins()
    check_true(hist ~= nil and input ~= nil)
    check_eq(vim.api.nvim_win_get_buf(hist), transcript_buf)
    check_eq(vim.api.nvim_get_current_win(), input)
    check_true(vim.api.nvim_buf_get_name(vim.api.nvim_get_current_buf()):sub(-#'dsh-nvim-input') == 'dsh-nvim-input')
  end)

  it('入力欄は履歴の下の全幅・高さ3の実分割で開く', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    check_eq(vim.api.nvim_win_get_config(input).relative, '')
    check_eq(float_wins(), {})
    check_eq(has_zone_buffer(), false)
    check_eq(vim.api.nvim_win_get_width(input), vim.o.columns)
    check_eq(vim.api.nvim_win_get_height(input), 3)
    check_eq(vim.api.nvim_get_option_value('winfixheight', { win = input }), true)
    check_eq(vim.api.nvim_get_option_value('number', { win = input }), false)
    check_eq(vim.api.nvim_get_option_value('signcolumn', { win = input }), 'no')
    check_eq(vim.api.nvim_get_option_value('cursorline', { win = input }), false)
    check_eq(vim.api.nvim_get_option_value('wrap', { win = input }), true)
    local hist_position = vim.api.nvim_win_get_position(hist)
    local hist_bottom = hist_position[1] + vim.api.nvim_win_get_height(hist)
    local input_top = vim.api.nvim_win_get_position(input)[1]
    check_eq(hist_bottom + 1, input_top)
  end)

  it('入力欄のローカルstatuslineにDSHステータスを出す', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local _, input = chat_wins()
    check_true(
      vim.api.nvim_get_option_value('statusline', { win = input, scope = 'local' }):find('DshNvimStatus', 1, true)
        ~= nil
    )
  end)

  it('履歴へフォーカスを移しても入力欄へ勝手に戻さない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    vim.api.nvim_set_current_win(hist)
    vim.wait(100)
    check_eq(vim.api.nvim_get_current_win(), hist)
    chat.focus_input()
    check_eq(vim.api.nvim_get_current_win(), input)
  end)

  it('入力欄を閉じるとチャットも閉じる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    vim.api.nvim_win_close(input, true)
    check_true(vim.wait(1000, function()
      return not vim.api.nvim_win_is_valid(hist)
    end))
    check_eq(chat.is_open(), false)
  end)

  it('履歴を閉じるとチャットも閉じる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    vim.api.nvim_win_close(hist, true)
    check_true(vim.wait(1000, function()
      return not vim.api.nvim_win_is_valid(input)
    end))
    check_eq(chat.is_open(), false)
  end)

  it('タブを離れて戻っても入力欄は履歴の下の実分割のまま', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    vim.cmd('tabnew')
    vim.api.nvim_set_current_tabpage(vim.api.nvim_win_get_tabpage(hist))
    chat.open()
    local _, input2 = chat_wins()
    check_eq(input2, input)
    check_eq(vim.api.nvim_win_get_config(input2).relative, '')
    check_eq(float_wins(), {})
  end)

  it('VimResizedで入力欄が画面幅に追従する', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local _, input = chat_wins()
    local saved_columns = vim.o.columns
    local saved_lines = vim.o.lines
    local ok, err = pcall(function()
      vim.o.columns = 120
      vim.o.lines = 40
      vim.cmd('wincmd =')
      vim.api.nvim_exec_autocmds('VimResized', {})
      check_eq(vim.api.nvim_win_get_config(input).relative, '')
      check_eq(vim.api.nvim_win_get_width(input), 120)
      check_eq(vim.api.nvim_win_get_height(input), 3)
    end)
    vim.o.columns = saved_columns
    vim.o.lines = saved_lines
    if not ok then
      error(err, 2)
    end
  end)

  it('窓を縦分割しても入力欄は全幅の実分割のまま', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    vim.api.nvim_set_current_win(hist)
    vim.cmd('vsplit')
    local spare = vim.api.nvim_get_current_win()
    vim.api.nvim_exec_autocmds('WinResized', {})
    check_eq(vim.api.nvim_win_get_config(input).relative, '')
    check_eq(vim.api.nvim_win_get_width(input), vim.o.columns)
    check_eq(vim.api.nvim_win_get_height(input), 3)
    vim.api.nvim_win_close(spare, true)
  end)

  it('パネルが無ければ仮想行余白は取らない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist = chat_wins()
    local ns = vim.api.nvim_get_namespaces()['dsh_nvim_history_padding']
    local marks = vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(hist), ns, 0, -1, { details = true })
    check_eq(marks, {})
  end)

  it('Ctrl-kで履歴へ、Ctrl-jで入力欄へ移動する', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    local to_history = keymap_of(vim.api.nvim_win_get_buf(input), 'n', '<C-k>')
    check_true(to_history ~= nil and type(to_history.callback) == 'function')
    to_history.callback()
    check_eq(vim.api.nvim_get_current_win(), hist)
    local to_input = keymap_of(transcript_buf, 'n', '<C-j>')
    check_true(to_input ~= nil and type(to_input.callback) == 'function')
    to_input.callback()
    check_eq(vim.api.nvim_get_current_win(), input)
  end)

  local function last_line_above_input(hist, input)
    local hist_top = vim.fn.win_screenpos(hist)[1]
    local input_top = vim.fn.win_screenpos(input)[1]
    local winline = vim.api.nvim_win_call(hist, function()
      return vim.fn.winline()
    end)
    return hist_top + winline - 1 < input_top
  end

  it('末尾追従の最終行は入力欄の上に見える', function()
    local chat = fresh_chat()
    local lines = {}
    for i = 1, 100 do
      lines[i] = 'line ' .. i
    end
    transcript_buf = make_transcript(lines)
    chat.open()
    local hist, input = chat_wins()
    check_true(last_line_above_input(hist, input))
  end)

  it('長い折返し行の末尾も入力欄の上に見える', function()
    local chat = fresh_chat()
    local lines = {}
    for i = 1, 30 do
      lines[i] = 'line ' .. i
    end
    lines[31] = string.rep('x', 4000) .. 'tail'
    transcript_buf = make_transcript(lines)
    chat.open()
    local hist, input = chat_wins()
    check_true(last_line_above_input(hist, input))
  end)

  it('空行と複数行の発言の後でも末尾追従が破綻しない', function()
    local chat = fresh_chat()
    local lines = { string.rep('y', 2000), '', '> 一行目', '> 二行目', string.rep('z', 3000) .. 'end' }
    transcript_buf = make_transcript(lines)
    chat.open()
    local hist, input = chat_wins()
    check_true(last_line_above_input(hist, input))
    chat.on_render(transcript_buf)
    check_true(last_line_above_input(hist, input))
  end)

  it('履歴窓だけサイン列を1桁で確保する', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    check_eq(vim.api.nvim_get_option_value('signcolumn', { win = hist }), 'yes:1')
    check_eq(vim.api.nvim_get_option_value('signcolumn', { win = input }), 'no')
  end)

  it('履歴窓のstatuslineに[No Name]を出さない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist = chat_wins()
    local statusline = vim.api.nvim_get_option_value('statusline', { win = hist, scope = 'local' })
    check_eq(statusline, ' ')
    check_true(statusline:find('[No Name]', 1, true) == nil)
  end)

  it('履歴と入力欄の窓にwinhighlightを当てる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    local input_hl = vim.api.nvim_get_option_value('winhighlight', { win = input })
    check_true(input_hl:find('WinBar:DshNvimInputTitle', 1, true) ~= nil)
    check_true(input_hl:find('WinBarNC:DshNvimInputTitle', 1, true) ~= nil)
    check_true(input_hl:find('Normal:DshNvimInputNormal', 1, true) ~= nil)
    check_true(input_hl:find('StatusLine:DshNvimHistoryStatusLine', 1, true) ~= nil)
    check_true(input_hl:find('StatusLineNC:DshNvimHistoryStatusLine', 1, true) ~= nil)
    check_true(input_hl:find('Cursor:', 1, true) == nil)
    local hist_hl = vim.api.nvim_get_option_value('winhighlight', { win = hist })
    check_true(hist_hl:find('WinBar:DshNvimWinbarNormal', 1, true) ~= nil)
    check_true(hist_hl:find('Cursor:DshNvimHistoryCursor', 1, true) ~= nil)
    check_true(hist_hl:find('CursorLineSign:DshNvimHistoryCursor', 1, true) ~= nil)
    check_true(hist_hl:find('StatusLine:DshNvimHistoryStatusLine', 1, true) ~= nil)
    check_true(hist_hl:find('StatusLineNC:DshNvimHistoryStatusLine', 1, true) ~= nil)
    check_eq(vim.api.nvim_get_option_value('cursorline', { win = hist }), true)
    check_eq(vim.api.nvim_get_option_value('cursorlineopt', { win = hist }), 'line')
  end)

  it('is_current_tabはチャットのタブにいるときだけtrueになる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local chat_tab = vim.api.nvim_get_current_tabpage()
    check_true(chat.is_current_tab())
    vim.cmd('tabnew')
    check_eq(chat.is_current_tab(), false)
    vim.api.nvim_set_current_tabpage(chat_tab)
    check_true(chat.is_current_tab())
  end)

  it('history_windowは履歴の窓を返す', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist = chat_wins()
    check_eq(chat.history_window(), hist)
  end)

  it('focus_inputは入力欄へ移る', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local _, input = chat_wins()
    vim.api.nvim_set_current_win(chat.history_window())
    chat.focus_input()
    check_eq(vim.api.nvim_get_current_win(), input)
  end)

  it('開いているセッションが無ければ案内を表示する', function()
    local chat = fresh_chat()
    chat.open()
    local hist = chat_wins()
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(hist), 0, -1, false)
    check_true(#lines >= 1)
    check_true(lines[1]:find('セッション') ~= nil)
  end)

  it('入力のwinbarにモデル・エフォート・権限を出す', function()
    local _, hist, input = open_with(
      { provider = 'deepseek', model = 'chat', effort = 'high', permission = 'workspace-write' },
      '仕事のセッション'
    )
    check_eq(vim.api.nvim_get_option_value('winbar', { win = hist }), title_bar('仕事のセッション'))
    check_eq(input_winbar(input), meta_bar('deepseek/chat:high', 'workspace-write'))
  end)

  it('エフォートが無ければ省略する', function()
    local _, _, input =
      open_with({ provider = 'deepseek', model = 'chat', permission = 'workspace-write' }, '仕事のセッション')
    check_eq(input_winbar(input), meta_bar('deepseek/chat', 'workspace-write'))
  end)

  it('providerかmodelが欠ければ -- にする', function()
    local _, _, input = open_with({ permission = 'workspace-write' }, '仕事のセッション')
    check_eq(input_winbar(input), meta_bar('--', 'workspace-write'))
  end)

  it('権限が欠ければ -- にする', function()
    local _, _, input =
      open_with({ provider = 'deepseek', model = 'chat', effort = 'high' }, '仕事のセッション')
    check_eq(input_winbar(input), meta_bar('deepseek/chat:high', '--'))
  end)

  it('メタが無ければ --/-- を出す', function()
    local _, _, input = open_with(nil, '仕事のセッション')
    check_eq(input_winbar(input), meta_bar('--', '--'))
  end)

  it('空文字は -- に落とす', function()
    local _, _, input =
      open_with({ provider = '', model = '', effort = '', permission = '' }, '仕事のセッション')
    check_eq(input_winbar(input), meta_bar('--', '--'))
  end)

  it('メタの改行は空白にする', function()
    local _, _, input =
      open_with({ provider = 'deep\nseek', model = 'ch\nat', permission = 'work\nspace' }, '仕事のセッション')
    check_eq(input_winbar(input), ' deep seek/ch at · work space ')
  end)

  it('履歴の見出しはタイトルを出し空ならセッションidにする', function()
    local _, hist = open_with({}, '仕事のセッション')
    check_eq(vim.api.nvim_get_option_value('winbar', { win = hist }), title_bar('仕事のセッション'))
    _, hist = open_with({}, '')
    check_eq(vim.api.nvim_get_option_value('winbar', { win = hist }), title_bar('s1'))
  end)

  it('セッション未 open なら履歴も入力も空にする', function()
    local chat = fresh_chat()
    chat.open()
    local hist, input = chat_wins()
    check_eq(vim.api.nvim_get_option_value('winbar', { win = hist }), '')
    check_eq(input_winbar(input), '')
  end)

  it('見出しの更新で表示が変わる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    local meta = { provider = 'deepseek', model = 'chat', effort = 'high', permission = 'workspace-write' }
    local title = '旧名前'
    package.loaded['dsh_nvim'].open_session_id = function()
      return 's1'
    end
    package.loaded['dsh_nvim'].open_session_meta = function()
      return meta
    end
    package.loaded['dsh_nvim'].open_session_title = function()
      return title
    end
    chat.open()
    local hist, input = chat_wins()
    check_eq(vim.api.nvim_get_option_value('winbar', { win = hist }), title_bar('旧名前'))
    check_eq(input_winbar(input), meta_bar('deepseek/chat:high', 'workspace-write'))
    meta = { provider = 'deepseek', model = 'chat', permission = 'danger-full-access' }
    title = '新名前'
    chat.update_winbar()
    check_eq(vim.api.nvim_get_option_value('winbar', { win = hist }), title_bar('新名前'))
    check_eq(input_winbar(input), meta_bar('deepseek/chat', 'danger-full-access'))
  end)

  it('見出しの % をエスケープする', function()
    local _, hist, input = open_with({ provider = 'p%', model = 'm', effort = 'h%', permission = '100%' }, '100%')
    check_eq(
      vim.api.nvim_get_option_value('winbar', { win = hist }),
      '%#DshNvimWinbarBrand#dsh%* %#DshNvimWinbarTitle#100%%%*'
    )
    check_eq(input_winbar(input), ' p%%/m:h%% · 100%% ')
  end)

  it('winbarフックで履歴と入力の見出しを差し替える', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    local seen = {}
    ui.configure({
      winbar = function(kind, context)
        seen[#seen + 1] = { kind = kind, session_id = context.session_id }
        return 'custom-' .. kind
      end,
    })
    local ok, err = pcall(chat.open)
    ui.reset()
    if not ok then
      error(err, 2)
    end
    local hist, input = chat_wins()
    check_eq(vim.api.nvim_get_option_value('winbar', { win = hist }), 'custom-history')
    check_eq(input_winbar(input), 'custom-input')
    check_eq(seen[1].kind, 'history')
    check_eq(seen[2].kind, 'input')
  end)

  it('statuslineフックで入力欄の表示を差し替える', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    local context = nil
    ui.configure({
      statusline = function(given)
        context = given
        return 'custom-status'
      end,
    })
    local ok, err = pcall(chat.open)
    ui.reset()
    if not ok then
      error(err, 2)
    end
    local _, input = chat_wins()
    check_eq(vim.api.nvim_get_option_value('statusline', { win = input }), 'custom-status')
    check_true(context ~= nil)
    check_true(type(context.now_ms) == 'number')
    check_true(context.session_state == nil or type(context.session_state) == 'table')
  end)

  it('開くたびに空の無名バッファを増やさない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    local before = empty_unnamed_loaded_count()
    chat.open()
    check_eq(empty_unnamed_loaded_count(), before)
    vim.cmd('tabclose')
    chat.open()
    check_eq(empty_unnamed_loaded_count(), before)
  end)

  it('案内に送信と生成停止の案内を出す', function()
    local chat = fresh_chat()
    chat.open()
    local hist = chat_wins()
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(hist), 0, -1, false)
    local joined = table.concat(lines, '\n')
    check_true(joined:find(':w', 1, true) ~= nil)
    check_true(joined:find('<C-c>', 1, true) ~= nil)
    check_true(joined:find('ダブルEsc', 1, true) ~= nil)
  end)

  it('toggleで前のタブに戻り再び開ける', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    local first_tab = vim.api.nvim_get_current_tabpage()
    chat.open()
    local chat_tab = vim.api.nvim_get_current_tabpage()
    check_true(chat_tab ~= first_tab)
    chat.toggle()
    check_eq(vim.api.nvim_get_current_tabpage(), first_tab)
    check_true(chat.is_open())
    chat.toggle()
    check_eq(vim.api.nvim_get_current_tabpage(), chat_tab)
  end)

  it('showで履歴が切り替わってもフォーカスは移らない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> one' })
    chat.open()
    local hist, input = chat_wins()
    check_eq(vim.api.nvim_get_current_win(), input)
    local other = make_transcript({ '> two' })
    chat.show(other)
    check_eq(vim.api.nvim_win_get_buf(hist), other)
    check_eq(vim.api.nvim_get_current_win(), input)
  end)

  it('書くと送信できて中身が空になる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { 'hello', 'world' })
    vim.cmd('write')
    check_eq(submitted, { 'hello\nworld' })
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '' })
    check_eq(vim.api.nvim_get_option_value('modified', { buf = input_buf }), false)
  end)

  it('受け付けなければ本文が残る', function()
    local chat = fresh_chat()
    submit_result = false
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '残る' })
    vim.api.nvim_exec_autocmds('InsertLeave', { buffer = input_buf })
    vim.cmd('write')
    check_eq(submitted, { '残る' })
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '残る' })
    check_eq(vim.api.nvim_get_option_value('modified', { buf = input_buf }), false)
  end)

  it('空なら送らず本文を捨ててmodifiedを落とす', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '   ' })
    vim.cmd('write')
    check_eq(submitted, {})
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '' })
    check_eq(vim.api.nvim_get_option_value('modified', { buf = input_buf }), false)
  end)

  it('送信結果が来て内容が同じ時だけ消す', function()
    local chat = fresh_chat()
    defer_submit = true
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '下書き' })
    vim.cmd('write')
    check_eq(submitted, { '下書き' })
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '下書き' })
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '書き足し' })
    pending_submit_cb(true)
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '書き足し' })
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '下書き' })
    vim.cmd('write')
    pending_submit_cb(true)
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '' })
    check_eq(vim.api.nvim_get_option_value('modified', { buf = input_buf }), false)
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '残るはず' })
    vim.cmd('write')
    pending_submit_cb(false)
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '残るはず' })
  end)

  it('送信中は二重送信しない', function()
    local chat = fresh_chat()
    defer_submit = true
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '一度目' })
    vim.cmd('write')
    check_eq(submitted, { '一度目' })
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '二度目' })
    vim.cmd('write')
    check_eq(submitted, { '一度目' })
    pending_submit_cb(true)
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '二度目' })
    vim.cmd('write')
    check_eq(submitted, { '一度目', '二度目' })
    pending_submit_cb(true)
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '' })
  end)

  it('送信結果は送信時のバッファにだけ効く', function()
    local chat = fresh_chat()
    defer_submit = true
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local old_input = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(old_input, 0, -1, false, { '捕捉した文' })
    vim.cmd('write')
    check_eq(submitted, { '捕捉した文' })
    vim.api.nvim_buf_delete(old_input, { force = true })
    chat.open()
    local new_input = vim.api.nvim_get_current_buf()
    check_true(new_input ~= old_input)
    vim.api.nvim_buf_set_lines(new_input, 0, -1, false, { '捕捉した文' })
    pending_submit_cb(true)
    check_eq(vim.api.nvim_buf_get_lines(new_input, 0, -1, false), { '捕捉した文' })
  end)

  it('非同期で失敗したら本文を残す', function()
    local chat = fresh_chat()
    defer_submit = true
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '残るはず' })
    vim.api.nvim_exec_autocmds('InsertLeave', { buffer = input_buf })
    vim.cmd('write')
    pending_submit_cb(false)
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '残るはず' })
    check_eq(vim.api.nvim_get_option_value('modified', { buf = input_buf }), false)
  end)

  it('入力バッファを作り直しても送信できる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local old_input = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_delete(old_input, { force = true })
    chat.open()
    local input_buf = vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win())
    check_true(input_buf ~= old_input)
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '再配線' })
    vim.api.nvim_buf_call(input_buf, function()
      vim.cmd('write')
    end)
    check_eq(submitted, { '再配線' })
  end)

  it('名前が似たバッファを入力バッファと誤認しない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
      local name = vim.api.nvim_buf_get_name(bufnr)
      if name:sub(-#'dsh-nvim-input') == 'dsh-nvim-input' then
        vim.api.nvim_buf_delete(bufnr, { force = true })
      end
    end
    local unrelated = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(unrelated, '/tmp/xdsh-nvim-input')
    chat.open()
    local input_buf = vim.api.nvim_get_current_buf()
    check_true(input_buf ~= unrelated)
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '境界' })
    vim.cmd('write')
    check_eq(submitted, { '境界' })
  end)

  it('手動で閉じた窓から復旧できる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist = chat_wins()
    vim.api.nvim_win_close(hist, true)
    check_true(not chat.is_open())
    chat.open()
    check_true(chat.is_open())
    local _, input2 = chat_wins()
    vim.api.nvim_win_close(input2, true)
    check_true(not chat.is_open())
    chat.open()
    check_true(chat.is_open())
    local tabs = vim.api.nvim_list_tabpages()
    vim.api.nvim_set_current_tabpage(tabs[#tabs])
    vim.cmd('tabclose!')
    check_true(not chat.is_open())
    chat.open()
    check_true(chat.is_open())
  end)

  it('パネルの開閉で入力欄の高さが変わらない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local _, input = chat_wins()
    check_eq(vim.api.nvim_win_get_height(input), 3)
    vim.api.nvim_set_current_win(input)
    vim.cmd('aboveleft split')
    local panel = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_height(panel, 5)
    vim.api.nvim_win_close(panel, true)
    check_eq(vim.api.nvim_win_get_height(input), 3)
  end)

  it('入力欄を閉じるとチャットの残りの窓も閉じる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    vim.api.nvim_set_current_win(input)
    vim.cmd('quit')
    check_true(vim.wait(1000, function()
      return not vim.api.nvim_win_is_valid(hist)
    end))
    check_eq(chat.is_open(), false)
  end)

  it('履歴欄を閉じるとチャットの残りの窓も閉じる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    vim.api.nvim_set_current_win(hist)
    vim.cmd('quit')
    check_true(vim.wait(1000, function()
      return not vim.api.nvim_win_is_valid(input)
    end))
    check_eq(chat.is_open(), false)
  end)

  it('履歴の窓を閉じると入力欄も閉じる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    vim.cmd('belowright split')
    local spare = vim.api.nvim_get_current_win()
    local ok, err = pcall(function()
      vim.api.nvim_win_close(hist, true)
      check_true(vim.wait(1000, function()
        return not vim.api.nvim_win_is_valid(input)
      end))
      check_eq(chat.is_open(), false)
    end)
    if vim.api.nvim_win_is_valid(spare) then
      vim.api.nvim_win_close(spare, true)
    end
    if not ok then
      error(err, 2)
    end
  end)

  it('入力欄は編集後にmodifiedを残さない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_feedkeys('i下書き' .. vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'x', false)
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '下書き' })
    check_eq(vim.api.nvim_get_option_value('modified', { buf = input_buf }), false)
  end)

  it('TextChangedでもmodifiedを残さない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '通常モードの変更' })
    vim.api.nvim_exec_autocmds('TextChanged', { buffer = input_buf })
    check_eq(vim.api.nvim_get_option_value('modified', { buf = input_buf }), false)
  end)

  it('チャットを開き直しても窓をセットで閉じられる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    vim.api.nvim_win_close(input, true)
    check_true(vim.wait(1000, function()
      return not vim.api.nvim_win_is_valid(hist)
    end))
    chat.open()
    local hist2, input2 = chat_wins()
    check_true(hist2 ~= nil)
    check_true(input2 ~= nil)
    vim.api.nvim_win_close(input2, true)
    check_true(vim.wait(1000, function()
      return not vim.api.nvim_win_is_valid(hist2)
    end))
  end)

  it('入力欄を閉じた直後に開き直してもチャットが壊れない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local _, input = chat_wins()
    vim.api.nvim_win_close(input, true)
    chat.open()
    local hist2, input2 = chat_wins()
    vim.wait(100)
    check_true(chat.is_open())
    check_true(vim.api.nvim_win_is_valid(hist2))
    check_true(vim.api.nvim_win_is_valid(input2))
  end)

  it('最後のタブではチャットのバッファと窓設定を残さずNeovimも終了しない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    vim.cmd('tabonly')
    local hist, input = chat_wins()
    check_eq(vim.api.nvim_get_option_value('breakindent', { win = hist }), true)
    vim.api.nvim_set_option_value('winbar', '残る窓', { win = hist })
    vim.api.nvim_set_option_value('statusline', '残る窓', { win = hist })
    vim.api.nvim_win_close(input, true)
    check_true(vim.wait(1000, function()
      return vim.api.nvim_get_option_value('winbar', { win = hist, scope = 'local' }) == ''
    end))
    check_eq(vim.api.nvim_get_option_value('statusline', { win = hist, scope = 'local' }), '')
    check_eq(vim.api.nvim_get_option_value('breakindent', { win = hist }), false)
    check_true(vim.api.nvim_win_get_buf(hist) ~= transcript_buf)
    check_eq(#vim.api.nvim_list_tabpages(), 1)

    chat.open()
    vim.cmd('tabonly')
    local hist2, input2 = chat_wins()
    vim.api.nvim_set_option_value('winbar', '残る窓', { win = hist2 })
    vim.api.nvim_set_option_value('statusline', '残る窓', { win = hist2 })
    vim.api.nvim_win_close(input2, true)
    check_true(vim.wait(1000, function()
      return vim.api.nvim_get_option_value('winbar', { win = hist2, scope = 'local' }) == ''
    end))
    check_eq(vim.api.nvim_get_option_value('statusline', { win = hist2, scope = 'local' }), '')
    check_eq(vim.api.nvim_get_option_value('winfixheight', { win = hist2 }), false)
    check_eq(vim.api.nvim_get_option_value('wrap', { win = hist2 }), false)
    check_eq(vim.api.nvim_get_option_value('signcolumn', { win = hist2 }), 'auto')
    check_true(vim.api.nvim_win_get_buf(hist2) ~= transcript_buf)
    check_eq(#vim.api.nvim_list_tabpages(), 1)
  end)

  it('最後のタブの差し替えで空バッファを溜めない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    local counts = {}
    for _ = 1, 3 do
      chat.open()
      vim.cmd('tabonly')
      local hist, input = chat_wins()
      vim.api.nvim_set_option_value('winbar', '残る窓', { win = hist })
      vim.api.nvim_win_close(input, true)
      check_true(vim.wait(1000, function()
        return vim.api.nvim_get_option_value('winbar', { win = hist, scope = 'local' }) == ''
      end))
      counts[#counts + 1] = empty_unnamed_loaded_count()
    end
    check_eq(counts[2], counts[1])
    check_eq(counts[3], counts[1])
  end)

  it('戻り先は直前にいたタブになる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    local first_tab = vim.api.nvim_get_current_tabpage()
    chat.open()
    local chat_tab = vim.api.nvim_get_current_tabpage()
    chat.toggle()
    check_eq(vim.api.nvim_get_current_tabpage(), first_tab)
    vim.cmd('tabnew')
    local other_tab = vim.api.nvim_get_current_tabpage()
    chat.open()
    check_eq(vim.api.nvim_get_current_tabpage(), chat_tab)
    chat.toggle()
    check_eq(vim.api.nvim_get_current_tabpage(), other_tab)
  end)

  it('戻り先タブが無効なら前のタブへ戻る', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    local first_tab = vim.api.nvim_get_current_tabpage()
    vim.cmd('tabnew')
    chat.open()
    local chat_tab = vim.api.nvim_get_current_tabpage()
    chat.toggle()
    vim.cmd('tabclose')
    vim.api.nvim_set_current_tabpage(chat_tab)
    chat.toggle()
    check_eq(vim.api.nvim_get_current_tabpage(), first_tab)
    check_true(chat.is_open())
  end)

  it('案内バッファは書換不可にする', function()
    local chat = fresh_chat()
    chat.open()
    local hist = chat_wins()
    local buf = vim.api.nvim_win_get_buf(hist)
    check_eq(vim.api.nvim_get_option_value('modifiable', { buf = buf }), false)
  end)

  it('Ctrl+Cが両窓にある', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    local hist_buf = vim.api.nvim_win_get_buf(hist)
    local input_buf = vim.api.nvim_win_get_buf(input)
    check_true(keymap_of(hist_buf, 'n', '<C-c>') ~= nil)
    check_true(keymap_of(input_buf, 'n', '<C-c>') ~= nil)
    check_true(keymap_of(input_buf, 'i', '<C-c>') ~= nil)
    local map = keymap_of(input_buf, 'n', '<C-c>')
    check_true(type(map.callback) == 'function')
    map.callback()
    check_eq(cancel_calls, 1)
  end)

  it('Escが両窓にある', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    local hist_buf = vim.api.nvim_win_get_buf(hist)
    local input_buf = vim.api.nvim_win_get_buf(input)
    check_true(keymap_of(hist_buf, 'n', '<Esc>') ~= nil)
    check_true(keymap_of(hist_buf, 'i', '<Esc>') ~= nil)
    check_true(keymap_of(input_buf, 'n', '<Esc>') ~= nil)
    check_true(keymap_of(input_buf, 'i', '<Esc>') ~= nil)
    check_true(type(keymap_of(input_buf, 'n', '<Esc>').callback) == 'function')
    check_true(type(keymap_of(input_buf, 'i', '<Esc>').callback) == 'function')
  end)

  it('Escを500ms以内に2回押すと生成を止める', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    check_eq(chat._escape_cancel(1000), false)
    check_eq(cancel_calls, 0)
    check_eq(chat._escape_cancel(1200), true)
    check_eq(cancel_calls, 1)
    check_eq(chat._escape_cancel(1300), false)
    check_eq(cancel_calls, 1)
    check_eq(chat._escape_cancel(5000), false)
    check_eq(cancel_calls, 1)
  end)

  it('500msを超えたEscでは生成を止めない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    check_eq(chat._escape_cancel(1000), false)
    check_eq(chat._escape_cancel(1501), false)
    check_eq(cancel_calls, 0)
    check_eq(chat._escape_cancel(1700), true)
    check_eq(cancel_calls, 1)
  end)

  it('500ms丁度のEscでは生成を止める', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    check_eq(chat._escape_cancel(1000), false)
    check_eq(chat._escape_cancel(1500), true)
    check_eq(cancel_calls, 1)
  end)

  it('insertのEscは1回目で止めず2回目で止める', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    check_eq(chat._escape_from_insert(1000), false)
    check_eq(cancel_calls, 0)
    check_eq(chat._escape_from_insert(1200), true)
    check_eq(cancel_calls, 1)
  end)

  it('insertのEscの後の通常モードEscで止める', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    check_eq(chat._escape_from_insert(1000), false)
    check_eq(chat._escape_cancel(1200), true)
    check_eq(cancel_calls, 1)
  end)

  it('追従は最下部表示の時だけ働く', function()
    local chat = fresh_chat()
    local lines = {}
    for i = 1, 50 do
      lines[i] = 'line ' .. i
    end
    transcript_buf = make_transcript(lines)
    chat.open()
    local hist = chat_wins()
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 50)
    local more = {}
    for i = 51, 60 do
      more[#more + 1] = 'line ' .. i
    end
    vim.api.nvim_buf_set_lines(transcript_buf, 50, 50, false, more)
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 60)
    vim.api.nvim_set_current_win(hist)
    vim.api.nvim_win_set_cursor(hist, { 1, 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', {})
    vim.api.nvim_exec_autocmds('WinScrolled', {
      pattern = tostring(hist),
      data = { [tostring(hist)] = { topline = -10, height = 0 } },
    })
    local more2 = {}
    for i = 61, 70 do
      more2[#more2 + 1] = 'line ' .. i
    end
    vim.api.nvim_buf_set_lines(transcript_buf, 60, 60, false, more2)
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 1)
    vim.api.nvim_win_set_cursor(hist, { 70, 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', {})
    local more3 = {}
    for i = 71, 80 do
      more3[#more3 + 1] = 'line ' .. i
    end
    vim.api.nvim_buf_set_lines(transcript_buf, 70, 70, false, more3)
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 80)
  end)

  it('畳まれた最終行が見えていれば追従する', function()
    local chat = fresh_chat()
    local lines = {}
    local kinds = {}
    for i = 1, 30 do
      lines[i] = 'line ' .. i
      kinds[i] = 'other'
    end
    lines[31] = '- [tool bash (done)]'
    kinds[31] = 'fold_head'
    lines[32] = '  out1'
    kinds[32] = 'fold_body'
    lines[33] = '  out2'
    kinds[33] = 'fold_body'
    transcript_buf = make_transcript(lines)
    vim.b[transcript_buf].dsh_line_kinds = kinds
    chat.open()
    local hist, input = chat_wins()
    vim.api.nvim_set_current_win(hist)
    vim.api.nvim_win_set_height(hist, 2)
    vim.api.nvim_win_set_cursor(hist, { 31, 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', {})
    vim.api.nvim_exec_autocmds('WinScrolled', {})
    vim.api.nvim_buf_set_lines(transcript_buf, 33, 33, false, { '  out3' })
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 34)
    check_true(vim.api.nvim_get_current_win() == hist)
    check_true(input ~= nil)
  end)

  it('自動で畳まれても末尾を窓の最下行へ寄せる', function()
    local chat = fresh_chat()
    local lines = {}
    for i = 1, 100 do
      lines[i] = 'line ' .. i
    end
    transcript_buf = make_transcript(lines)
    chat.open()
    local hist = chat_wins()
    vim.api.nvim_set_current_win(hist)
    vim.api.nvim_win_set_height(hist, 10)
    local kinds = {}
    for i = 1, 100 do
      kinds[i] = 'other'
    end
    kinds[81] = 'fold_head'
    for i = 82, 100 do
      kinds[i] = 'fold_body'
    end
    vim.b[transcript_buf].dsh_line_kinds = kinds
    vim.api.nvim_buf_set_lines(transcript_buf, 0, -1, false, lines)
    chat.on_render(transcript_buf)
    vim.api.nvim_win_call(hist, function()
      check_eq(vim.fn.winline(), vim.fn.winheight(0))
    end)
  end)

  it('折返しの長い最終行でも末尾が見えるようにする', function()
    local chat = fresh_chat()
    local lines = {}
    for i = 1, 30 do
      lines[i] = 'line ' .. i
    end
    local last = string.rep('x', 4000) .. 'tail'
    lines[31] = last
    transcript_buf = make_transcript(lines)
    chat.open()
    local hist = chat_wins()
    vim.api.nvim_set_current_win(hist)
    chat.on_render(transcript_buf)
    check_true(vim.fn.winsaveview().skipcol > 0)
  end)

  it('追記後のカーソルは最終行の先頭に置く', function()
    local chat, hist = open_history(50)
    vim.api.nvim_buf_set_lines(transcript_buf, 50, 50, false, { 'line 51' })
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist), { 51, 0 })
    vim.api.nvim_win_call(hist, function()
      vim.cmd('normal! k')
    end)
    check_eq(vim.api.nvim_win_get_cursor(hist)[2], 0)
  end)

  it('履歴の外から上へスクロールすると追従を止める', function()
    local chat, hist, input = open_history(50)
    vim.api.nvim_set_current_win(input)
    vim.api.nvim_win_call(hist, function()
      vim.cmd('normal! gg')
    end)
    vim.api.nvim_exec_autocmds('WinScrolled', {
      pattern = tostring(hist),
      data = { [tostring(hist)] = { topline = -10, height = 0 } },
    })
    vim.api.nvim_buf_set_lines(transcript_buf, 50, 50, false, { 'line 51' })
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 1)
  end)

  it('履歴を最下部へ戻すと追従を再開する', function()
    local chat, hist, input = open_history(50)
    vim.api.nvim_set_current_win(hist)
    vim.api.nvim_win_set_cursor(hist, { 1, 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', {})
    vim.api.nvim_exec_autocmds('WinScrolled', {})
    vim.api.nvim_set_current_win(input)
    vim.api.nvim_win_call(hist, function()
      vim.cmd('normal! G')
    end)
    vim.api.nvim_exec_autocmds('WinScrolled', {
      pattern = tostring(hist),
      data = { [tostring(hist)] = { topline = 10, height = 0 } },
    })
    vim.api.nvim_buf_set_lines(transcript_buf, 50, 50, false, { 'line 51' })
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 51)
  end)

  it('折りたたみを開いても追従を続ける', function()
    local chat = fresh_chat()
    local lines = {}
    local kinds = {}
    for i = 1, 50 do
      lines[i] = 'line ' .. i
      kinds[i] = 'other'
    end
    lines[51] = '- [tool bash (done)]'
    kinds[51] = 'fold_head'
    for i = 52, 100 do
      lines[i] = '  out ' .. i
      kinds[i] = 'fold_body'
    end
    transcript_buf = make_transcript(lines)
    vim.b[transcript_buf].dsh_line_kinds = kinds
    chat.open()
    local hist = chat_wins()
    vim.api.nvim_set_current_win(hist)
    vim.api.nvim_win_set_height(hist, 10)
    vim.api.nvim_win_set_cursor(hist, { 51, 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', {})
    local map = keymap_of(transcript_buf, 'n', '<CR>')
    check_true(map ~= nil and type(map.callback) == 'function')
    map.callback()
    vim.api.nvim_exec_autocmds('WinScrolled', {
      pattern = tostring(hist),
      data = { [tostring(hist)] = { topline = 0, height = 0 } },
    })
    vim.api.nvim_buf_set_lines(transcript_buf, 100, 100, false, { 'new line' })
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 101)
  end)

  it('窓の高さが変わったスクロールでは追従を止めない', function()
    local chat, hist = open_history(50)
    vim.api.nvim_win_call(hist, function()
      vim.api.nvim_win_set_cursor(hist, { 10, 0 })
      vim.cmd('normal! zt')
    end)
    vim.api.nvim_exec_autocmds('WinScrolled', {
      pattern = tostring(hist),
      data = { [tostring(hist)] = { topline = -5, height = -5 } },
    })
    vim.api.nvim_buf_set_lines(transcript_buf, 50, 50, false, { 'line 51' })
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 51)
  end)

  it('上へスクロールしたら追従を止める', function()
    local chat, hist = open_history(50)
    vim.api.nvim_win_call(hist, function()
      vim.api.nvim_win_set_cursor(hist, { 10, 0 })
      vim.cmd('normal! zt')
    end)
    vim.api.nvim_exec_autocmds('WinScrolled', {
      pattern = tostring(hist),
      data = { [tostring(hist)] = { topline = -5, height = 0 } },
    })
    vim.api.nvim_buf_set_lines(transcript_buf, 50, 50, false, { 'line 51' })
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 10)
  end)

  it('smoothscrollでskipcolだけ変わっても追従を止める', function()
    local chat, hist = open_history(50)
    vim.api.nvim_win_call(hist, function()
      vim.api.nvim_win_set_cursor(hist, { 10, 0 })
      vim.cmd('normal! zt')
    end)
    vim.api.nvim_exec_autocmds('WinScrolled', {
      pattern = tostring(hist),
      data = { [tostring(hist)] = { topline = 0, skipcol = -1, width = 0, height = 0 } },
    })
    vim.api.nvim_buf_set_lines(transcript_buf, 50, 50, false, { 'line 51' })
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 10)
  end)

  it('toplineが正ならskipcolが負でも追従を止めない', function()
    local chat, hist = open_history(50)
    vim.api.nvim_win_call(hist, function()
      vim.api.nvim_win_set_cursor(hist, { 10, 0 })
      vim.cmd('normal! zt')
    end)
    vim.api.nvim_exec_autocmds('WinScrolled', {
      pattern = tostring(hist),
      data = { [tostring(hist)] = { topline = 1, skipcol = -160, width = 0, height = 0 } },
    })
    vim.api.nvim_buf_set_lines(transcript_buf, 50, 50, false, { 'line 51' })
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 51)
  end)

  it('他の窓が先に変わったスクロールでも履歴の分を反映する', function()
    local chat, hist, input = open_history(50)
    vim.api.nvim_win_call(hist, function()
      vim.api.nvim_win_set_cursor(hist, { 10, 0 })
      vim.cmd('normal! zt')
    end)
    vim.api.nvim_exec_autocmds('WinScrolled', {
      pattern = tostring(input),
      data = {
        [tostring(input)] = { topline = -2, height = 0 },
        [tostring(hist)] = { topline = -5, height = 0 },
      },
    })
    vim.api.nvim_buf_set_lines(transcript_buf, 50, 50, false, { 'line 51' })
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 10)
  end)

  it('全体を描き直しても追従を続ける', function()
    local chat, hist = open_history(50)
    vim.api.nvim_set_current_win(hist)
    vim.api.nvim_exec_autocmds('TabEnter', {})
    vim.api.nvim_buf_set_lines(transcript_buf, 50, 50, false, { 'line 51' })
    chat.on_render(transcript_buf)
    check_eq(vim.api.nvim_win_get_cursor(hist)[1], 51)
  end)

  it('履歴のEnterで折りたたみを開閉する', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '- [tool bash (done)]', '  out' })
    vim.b[transcript_buf].dsh_line_kinds = { 'fold_head', 'fold_body' }
    chat.open()
    local hist = chat_wins()
    vim.api.nvim_set_current_win(hist)
    vim.api.nvim_win_set_cursor(hist, { 1, 0 })
    check_true(vim.fn.foldclosed(1) ~= -1)
    local map = keymap_of(transcript_buf, 'n', '<CR>')
    check_true(map ~= nil and type(map.callback) == 'function')
    map.callback()
    check_eq(vim.fn.foldclosed(1), -1)
    map.callback()
    check_true(vim.fn.foldclosed(1) ~= -1)
  end)

  it('折りたたみの無い行のEnterではエラーを出さない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hello', 'world' })
    vim.b[transcript_buf].dsh_line_kinds = { 'other', 'other' }
    chat.open()
    local hist = chat_wins()
    vim.api.nvim_set_current_win(hist)
    vim.api.nvim_win_set_cursor(hist, { 1, 0 })
    local map = keymap_of(transcript_buf, 'n', '<CR>')
    check_true(map ~= nil and type(map.callback) == 'function')
    local ok, err = pcall(map.callback)
    check_eq(ok, true)
    check_eq(err, nil)
    check_eq(vim.fn.foldclosed(1), -1)
  end)
end)

describe('chat input auto height', function()
  local function open_chat()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local hist, input = chat_wins()
    return chat, hist, input
  end

  local function open_chat_with_meta()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    package.loaded['dsh_nvim'].open_session_id = function()
      return 's1'
    end
    package.loaded['dsh_nvim'].open_session_meta = function()
      return { provider = 'deepseek', model = 'chat', permission = 'workspace-write' }
    end
    package.loaded['dsh_nvim'].open_session_title = function()
      return '仕事'
    end
    chat.open()
    local hist, input = chat_wins()
    return chat, hist, input
  end

  local function set_input(input, lines)
    local bufnr = vim.api.nvim_win_get_buf(input)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    vim.api.nvim_exec_autocmds('TextChanged', { buffer = bufnr })
  end

  local function input_text_rows(input)
    return vim.fn.getwininfo(input)[1].height
  end

  local function queue_wins()
    local wins = vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())
    for _, winid in ipairs(wins) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
      if name:sub(-#'dsh-nvim-queue') == 'dsh-nvim-queue' then
        return winid
      end
    end
    return nil
  end

  it('空なら3行で複数行を書くと表示行数に合わせて伸びる', function()
    local _, _, input = open_chat_with_meta()
    check_eq(vim.api.nvim_win_get_height(input), 3)
    set_input(input, { '一行目', '二行目', '三行目' })
    check_eq(vim.api.nvim_win_get_height(input), 4)
    check_eq(input_text_rows(input), 3)
    set_input(input, { '1', '2', '3', '4', '5' })
    check_eq(vim.api.nvim_win_get_height(input), 6)
    check_eq(input_text_rows(input), 5)
  end)

  it('折り返しが増えると表示行数に合わせて伸びる', function()
    local _, _, input = open_chat()
    local width = vim.api.nvim_win_get_width(input)
    set_input(input, { string.rep('x', width * 3 + 3) })
    check_eq(vim.api.nvim_win_get_height(input), 4)
    check_eq(input_text_rows(input), 4)
  end)

  it('挿入モードで改行を打つと高さが伸びる', function()
    local _, _, input = open_chat()
    local keys =
      vim.api.nvim_replace_termcodes('i一行目<CR>二行目<CR>三行目<CR>四行目<Esc>', true, false, true)
    vim.api.nvim_feedkeys(keys, 'x', false)
    check_eq(
      vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(input), 0, -1, false),
      { '一行目', '二行目', '三行目', '四行目' }
    )
    check_eq(vim.api.nvim_win_get_height(input), 4)
  end)

  it('挿入モードで削除すると高さが縮みカーソルが保たれる', function()
    local _, _, input = open_chat()
    local keys =
      vim.api.nvim_replace_termcodes('i1<CR>2<CR>3<CR>4<CR>5<BS><BS><BS><BS><BS><BS><Esc>', true, false, true)
    vim.api.nvim_feedkeys(keys, 'x', false)
    check_eq(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(input), 0, -1, false), { '1', '2' })
    check_eq(vim.api.nvim_win_get_height(input), 3)
    check_eq(vim.api.nvim_win_get_cursor(input)[1], 2)
  end)

  it('10行を超える入力でも高さは10行で止まる', function()
    local _, _, input = open_chat()
    local lines = {}
    for i = 1, 20 do
      lines[i] = 'line ' .. i
    end
    set_input(input, lines)
    check_eq(vim.api.nvim_win_get_height(input), 10)
    check_eq(input_text_rows(input), 10)
  end)

  it('winbarがあっても本文10行まで表示でき1行消すと縮む', function()
    local _, _, input = open_chat_with_meta()
    local lines = {}
    for i = 1, 10 do
      lines[i] = 'line ' .. i
    end
    set_input(input, lines)
    check_eq(vim.api.nvim_win_get_height(input), 11)
    check_eq(input_text_rows(input), 10)
    lines[11] = 'line 11'
    set_input(input, lines)
    check_eq(vim.api.nvim_win_get_height(input), 11)
    lines[11] = nil
    set_input(input, lines)
    check_eq(vim.api.nvim_win_get_height(input), 11)
    lines[10] = nil
    set_input(input, lines)
    check_eq(vim.api.nvim_win_get_height(input), 10)
    check_eq(input_text_rows(input), 9)
    set_input(input, { '' })
    check_eq(vim.api.nvim_win_get_height(input), 3)
  end)

  it('TextChangedが飛ばない変更でもchangedtickで高さが追従する', function()
    local chat, _, input = open_chat_with_meta()
    local lines = {}
    for i = 1, 10 do
      lines[i] = 'line ' .. i
    end
    set_input(input, lines)
    check_eq(vim.api.nvim_win_get_height(input), 11)
    local bufnr = vim.api.nvim_win_get_buf(input)
    vim.cmd('noautocmd normal! gg5dd')
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), {
      'line 6',
      'line 7',
      'line 8',
      'line 9',
      'line 10',
    })
    check_eq(vim.api.nvim_win_get_height(input), 11)
    chat._check_input_height()
    check_eq(vim.api.nvim_win_get_height(input), 6)
  end)

  it('フォールバックタイマーがchangedtickの変化を拾う', function()
    local _, _, input = open_chat_with_meta()
    local lines = {}
    for i = 1, 10 do
      lines[i] = 'line ' .. i
    end
    set_input(input, lines)
    check_eq(vim.api.nvim_win_get_height(input), 11)
    vim.cmd('noautocmd normal! gg5dd')
    check_true(vim.wait(500, function()
      return vim.api.nvim_win_get_height(input) == 6
    end))
  end)

  it('入力高さのフォールバックタイマーはチャットを閉じると止まる', function()
    local chat, _, input = open_chat_with_meta()
    check_true(chat._height_timer_active())
    vim.api.nvim_win_close(input, true)
    check_true(vim.wait(1000, function()
      return not chat.is_open() and not chat._height_timer_active()
    end))
  end)

  it('チャットのタブを閉じるとフォールバックタイマーが止まる', function()
    local chat = open_chat_with_meta()
    check_true(chat._height_timer_active())
    vim.cmd('tabclose')
    check_eq(chat._height_timer_active(), false)
  end)

  it('開き直してもフォールバックタイマーは1本のまま増えない', function()
    local chat = open_chat_with_meta()
    check_true(chat._height_timer_active())
    for _ = 1, 3 do
      local _, input = chat_wins()
      vim.api.nvim_win_close(input, true)
      check_true(vim.wait(1000, function()
        return not chat.is_open() and not chat._height_timer_active()
      end))
      chat.open()
      check_true(chat._height_timer_active())
    end
  end)

  it('入力バッファを再利用しても古いchangedtickを残さず追従する', function()
    local chat, _, input = open_chat_with_meta()
    local bufnr = vim.api.nvim_win_get_buf(input)
    local lines = {}
    for i = 1, 10 do
      lines[i] = 'line ' .. i
    end
    set_input(input, lines)
    check_eq(vim.api.nvim_win_get_height(input), 11)
    vim.api.nvim_win_close(input, true)
    check_true(vim.wait(1000, function()
      return not chat.is_open()
    end))
    chat.open()
    local _, input2 = chat_wins()
    check_eq(vim.api.nvim_win_get_buf(input2), bufnr)
    check_eq(vim.api.nvim_win_get_height(input2), 11)
    vim.cmd('noautocmd normal! gg5dd')
    check_eq(vim.api.nvim_win_get_height(input2), 11)
    chat._check_input_height()
    check_eq(vim.api.nvim_win_get_height(input2), 6)
  end)

  it('送信で入力を消すと3行に戻る', function()
    local _, _, input = open_chat_with_meta()
    set_input(input, { '1', '2', '3', '4', '5', '6' })
    check_eq(vim.api.nvim_win_get_height(input), 7)
    vim.cmd('write')
    check_eq(vim.api.nvim_win_get_height(input), 3)
  end)

  it('セッション切替で編集中の複数行を戻すと高さも戻る', function()
    local chat, _, input = open_chat_with_meta()
    local current_session = 's1'
    package.loaded['dsh_nvim'].open_session_id = function()
      return current_session
    end
    queue_items = { { id = 'q1', text = '1\n2\n3\n4', attachments = {}, editable = true } }
    chat.open_queue_panel()
    local qbuf = vim.api.nvim_win_get_buf(queue_wins())
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(qbuf, 'n')) do
      if map.lhs == 'e' then
        map.callback()
        break
      end
    end
    check_eq(vim.api.nvim_win_get_height(input), 5)
    current_session = nil
    chat.refresh_queue()
    check_eq(vim.api.nvim_win_get_height(input), 3)
  end)

  it('タブへ戻ると画面高さに合わせて再計算する', function()
    local _, _, input = open_chat_with_meta()
    local lines = {}
    for i = 1, 15 do
      lines[i] = 'line ' .. i
    end
    set_input(input, lines)
    check_eq(vim.api.nvim_win_get_height(input), 11)
    local saved_lines = vim.o.lines
    vim.cmd('tabnew')
    vim.o.lines = 12
    vim.cmd('tabprevious')
    check_eq(vim.api.nvim_win_get_height(input), 6)
    vim.o.lines = saved_lines
  end)

  it('入力窓を閉じて開き直しても高さが内容に追従する', function()
    local chat, _, input = open_chat_with_meta()
    set_input(input, { '1', '2', '3', '4' })
    check_eq(vim.api.nvim_win_get_height(input), 5)
    vim.api.nvim_win_close(input, true)
    check_true(vim.wait(1000, function()
      return not chat.is_open()
    end))
    chat.open()
    local _, input2 = chat_wins()
    check_eq(vim.api.nvim_win_get_height(input2), 5)
  end)

  it('キューから複数行を読み込むと高さが伸びて中止すると戻る', function()
    local chat, _, input = open_chat_with_meta()
    queue_items =
      { { id = 'q1', text = '一行目\n二行目\n三行目\n四行目', attachments = {}, editable = true } }
    chat.open_queue_panel()
    local qbuf = vim.api.nvim_win_get_buf(queue_wins())
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(qbuf, 'n')) do
      if map.lhs == 'e' then
        map.callback()
        break
      end
    end
    check_eq(vim.api.nvim_win_get_height(input), 5)
    check_eq(input_text_rows(input), 4)
    local ibuf = vim.api.nvim_win_get_buf(input)
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(ibuf, 'n')) do
      if map.lhs == '<Esc>' then
        map.callback()
        break
      end
    end
    check_eq(vim.api.nvim_win_get_height(input), 3)
  end)

  it('幅が変わると折り返し行数に合わせて再計算する', function()
    local _, _, input = open_chat_with_meta()
    set_input(input, { string.rep('x', 100) })
    local saved_columns = vim.o.columns
    local saved_lines = vim.o.lines
    local ok, err = pcall(function()
      vim.o.columns = 40
      vim.o.lines = 40
      vim.cmd('wincmd =')
      vim.api.nvim_exec_autocmds('VimResized', {})
      check_eq(vim.api.nvim_win_get_height(input), 4)
      check_eq(input_text_rows(input), 3)
      vim.o.columns = 20
      vim.cmd('wincmd =')
      vim.api.nvim_exec_autocmds('VimResized', {})
      check_eq(vim.api.nvim_win_get_height(input), 6)
      check_eq(input_text_rows(input), 5)
    end)
    vim.o.columns = saved_columns
    vim.o.lines = saved_lines
    if not ok then
      error(err, 2)
    end
  end)

  it('画面高さが足りないときは利用可能な行数に収める', function()
    local _, _, input = open_chat_with_meta()
    local saved_lines = vim.o.lines
    local saved_laststatus = vim.o.laststatus
    local ok, err = pcall(function()
      vim.o.lines = 12
      local lines = {}
      for i = 1, 20 do
        lines[i] = 'line ' .. i
      end
      set_input(input, lines)
      for _, state in ipairs({ { ls = 3, height = 6 }, { ls = 2, height = 6 }, { ls = 0, height = 7 } }) do
        vim.o.laststatus = state.ls
        check_true(vim.wait(200, function()
          return vim.api.nvim_win_get_height(input) == state.height
        end))
        if vim.o.laststatus == 3 or vim.o.laststatus == 2 then
          check_eq(input_text_rows(input), state.height - 1)
        end
      end
    end)
    vim.o.lines = saved_lines
    vim.o.laststatus = saved_laststatus
    if not ok then
      error(err, 2)
    end
  end)

  it('パネルとキューを開閉しても入力欄の高さが変わらない', function()
    local chat, _, input = open_chat_with_meta()
    set_input(input, { '1', '2', '3', '4', '5' })
    local height = vim.api.nvim_win_get_height(input)
    check_eq(height, 6)
    package.loaded['dsh_nvim'].pending_session = function()
      return { kind = 'approval', id = 'a1', sessionId = 's1', toolName = 'bash' }
    end
    package.loaded['dsh_nvim'].session_id_for_buffer = function()
      return 's1'
    end
    package.loaded['dsh_nvim'].respond_interaction = function(_, cb)
      if cb ~= nil then
        cb(true)
      end
      return true
    end
    chat.on_pending()
    check_eq(vim.api.nvim_win_get_height(input), height)
    package.loaded['dsh_nvim'].pending_session = function()
      return nil
    end
    chat.on_pending()
    check_eq(vim.api.nvim_win_get_height(input), height)
    queue_items = { { id = 'q1', text = 'item', attachments = {}, editable = true } }
    chat.refresh_queue()
    check_eq(vim.api.nvim_win_get_height(input), height)
    queue_items = {}
    chat.refresh_queue()
    check_eq(vim.api.nvim_win_get_height(input), height)
  end)
end)

describe('chat pending panel', function()
  local panel_request
  local responded
  local respond_ok
  local defer_respond = false
  local pending_respond_cb
  local function set_panel_fake()
    package.loaded['dsh_nvim'].pending_session = function()
      return panel_request
    end
    package.loaded['dsh_nvim'].session_id_for_buffer = function(bufnr)
      if bufnr == transcript_buf then
        return 's1'
      end
      return nil
    end
    package.loaded['dsh_nvim'].open_session_id = function()
      return 's1'
    end
    package.loaded['dsh_nvim'].respond_interaction = function(params, callback)
      responded[#responded + 1] = params
      if defer_respond then
        pending_respond_cb = callback
        return true
      end
      respond_ok = respond_ok ~= false
      if callback ~= nil then
        callback(respond_ok)
      end
      return true
    end
  end

  local function panel_wins()
    local wins = vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())
    for _, winid in ipairs(wins) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
      if name:sub(-#'dsh-nvim-pending') == 'dsh-nvim-pending' then
        return winid
      end
    end
    return nil
  end

  local function queue_wins()
    local wins = vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())
    for _, winid in ipairs(wins) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
      if name:sub(-#'dsh-nvim-queue') == 'dsh-nvim-queue' then
        return winid
      end
    end
    return nil
  end

  local function panel_lines()
    local winid = panel_wins()
    if winid == nil then
      return nil
    end
    return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(winid), 0, -1, false)
  end

  local function press(mode, lhs)
    local winid = panel_wins()
    if winid == nil then
      return false
    end
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(vim.api.nvim_win_get_buf(winid), mode)) do
      if map.lhs:lower() == lhs:lower() and type(map.callback) == 'function' then
        map.callback()
        return true
      end
    end
    return false
  end

  it('質問を表示してjで移動しEnterで単一選択を送る', function()
    panel_request = {
      kind = 'question',
      id = 'q1',
      sessionId = 's1',
      questions = { { id = 'qq', question = 'どれ?', options = { { label = 'A' }, { label = 'B' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    local lines = panel_lines()
    check_true(lines ~= nil)
    check_eq(lines[1], 'どれ?')
    check_eq(lines[2], 'A')
    check_eq(lines[3], 'B')
    check_eq(lines[4], '自由入力')
    check_true(vim.api.nvim_get_current_win() == panel_wins())
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_eq(vim.api.nvim_win_get_cursor(panel_wins())[1], 3)
    check_true(press('n', '<CR>'))
    check_eq(
      responded,
      { { id = 'q1', outcome = 'answered', answers = { { questionId = 'qq', selected = { 'B' } } } } }
    )
    check_eq(panel_wins(), nil)
  end)

  it('入力欄の上のフロートに質問を色分けして出す', function()
    panel_request = {
      kind = 'question',
      id = 'qfloat',
      sessionId = 's1',
      questions = {
        { id = 'qq', question = 'どれ?', detail = '詳しく', options = { { label = 'A' }, { label = 'B' } } },
      },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    local winid = panel_wins()
    check_true(winid ~= nil)
    check_eq(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid)):sub(-#'dsh-nvim-pending'), 'dsh-nvim-pending')
    local config = vim.api.nvim_win_get_config(winid)
    check_eq(config.relative, 'editor')
    check_eq(config.border[1], '╭')
    check_eq(config.title, { { ' 質問 ' } })
    check_true(config.footer ~= nil)
    check_eq(vim.api.nvim_get_option_value('cursorline', { win = winid }), true)
    local input_win = nil
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
      if name:sub(-#'dsh-nvim-input') == 'dsh-nvim-input' then
        input_win = win
      end
    end
    check_true(input_win ~= nil)
    check_true(config.row + config.height + 2 < vim.fn.win_screenpos(input_win)[1])
    local ns = vim.api.nvim_get_namespaces()['dsh_nvim_panel_marks']
    local groups = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(winid), ns, 0, -1, { details = true })) do
      groups[#groups + 1] = mark[4].hl_group
    end
    check_eq(groups, {
      'DshNvimPanelQuestion',
      'DshNvimPanelDetail',
      'DshNvimPanelOption',
      'DshNvimPanelOption',
      'DshNvimPanelOption',
    })
    panel_request = nil
  end)

  it('承認パネルはキューパネルの上に重ねて出す', function()
    panel_request = { kind = 'approval', id = 'aq', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    queue_items = { { id = 'q1', text = 'queued', attachments = {}, editable = true } }
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.open_queue_panel()
    local queue_win = queue_wins()
    check_true(queue_win ~= nil)
    chat.on_pending()
    local winid = panel_wins()
    check_true(winid ~= nil)
    local panel_config = vim.api.nvim_win_get_config(winid)
    local queue_config = vim.api.nvim_win_get_config(queue_win)
    check_true(panel_config.row + panel_config.height <= queue_config.row)
    vim.api.nvim_win_close(queue_win, true)
    check_true(vim.wait(500, function()
      local current = panel_wins()
      return current ~= nil and vim.api.nvim_win_get_config(current).row > panel_config.row
    end))
    panel_request = nil
  end)

  it('パネルへフォーカスするときはinsertモードを抜ける', function()
    panel_request = { kind = 'approval', id = 'ains', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local saved = vim.cmd
    local stopped = 0
    vim.cmd = function(command)
      if command == 'stopinsert' then
        stopped = stopped + 1
        return
      end
      return saved(command)
    end
    local ok, err = pcall(function()
      chat.on_pending()
    end)
    vim.cmd = saved
    if not ok then
      error(err, 2)
    end
    check_true(stopped > 0)
    local winid = panel_wins()
    check_true(winid ~= nil)
    check_eq(vim.api.nvim_get_current_win(), winid)
    check_eq(vim.api.nvim_win_get_config(winid).focusable, true)
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    panel_request = nil
  end)

  it('承認パネル表示中はキューを自動で開かない', function()
    queue_items = { { id = 'q1', text = 'queued', attachments = {}, editable = true } }
    panel_request = { kind = 'approval', id = 'aq2', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    chat.refresh_queue()
    check_eq(queue_wins(), nil)
    panel_request = nil
  end)

  it('Ctrl-j/kの移動順は履歴・承認パネル・キュー・入力欄の順になる', function()
    panel_request = { kind = 'approval', id = 'af', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.open_queue_panel()
    chat.on_pending()
    local hist, input = chat_wins()
    local panel_win = panel_wins()
    local queue_win = queue_wins()
    check_true(panel_win ~= nil and queue_win ~= nil)
    local function press_key(winid, lhs)
      local map = keymap_of(vim.api.nvim_win_get_buf(winid), 'n', lhs)
      check_true(map ~= nil and type(map.callback) == 'function')
      map.callback()
    end
    vim.api.nvim_set_current_win(input)
    press_key(input, '<C-k>')
    check_eq(vim.api.nvim_get_current_win(), queue_win)
    press_key(queue_win, '<C-k>')
    check_eq(vim.api.nvim_get_current_win(), panel_win)
    press_key(panel_win, '<C-k>')
    check_eq(vim.api.nvim_get_current_win(), hist)
    press_key(hist, '<C-j>')
    check_eq(vim.api.nvim_get_current_win(), panel_win)
    press_key(panel_win, '<C-j>')
    check_eq(vim.api.nvim_get_current_win(), queue_win)
    press_key(queue_win, '<C-j>')
    check_eq(vim.api.nvim_get_current_win(), input)
    panel_request = nil
  end)

  it('キューの行数が増えると承認パネルも上へ動く', function()
    panel_request = { kind = 'approval', id = 'aqh', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.open_queue_panel()
    chat.on_pending()
    local first = panel_wins()
    check_true(first ~= nil)
    local row_before = vim.api.nvim_win_get_config(first).row
    queue_items = {
      { id = 'q1', text = 'one', attachments = {}, editable = true },
      { id = 'q2', text = 'two', attachments = {}, editable = true },
    }
    chat.refresh_queue()
    local second = panel_wins()
    check_true(second ~= nil)
    check_true(vim.api.nvim_win_get_config(second).row < row_before)
    panel_request = nil
  end)

  it('裏タブでのキュー更新では承認パネルを移さない', function()
    panel_request = { kind = 'approval', id = 'aqt', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.open_queue_panel()
    chat.on_pending()
    local winid = panel_wins()
    check_true(winid ~= nil)
    local chat_tab_page = vim.api.nvim_get_current_tabpage()
    vim.cmd('tabnew')
    queue_items = {
      { id = 'q1', text = 'one', attachments = {}, editable = true },
      { id = 'q2', text = 'two', attachments = {}, editable = true },
    }
    chat.refresh_queue()
    check_true(vim.api.nvim_win_is_valid(winid))
    check_eq(vim.api.nvim_win_get_tabpage(winid), chat_tab_page)
    vim.api.nvim_set_current_tabpage(chat_tab_page)
    panel_request = nil
  end)

  it('承認に答えるとキューを開き直す', function()
    panel_request = { kind = 'approval', id = 'aq3', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    queue_items = { { id = 'q1', text = 'queued', attachments = {}, editable = true } }
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_true(queue_wins() ~= nil)
    panel_request = nil
  end)

  it('パネルだけを閉じてもチャットは閉じない', function()
    panel_request = {
      kind = 'question',
      id = 'q21',
      sessionId = 's1',
      questions = { { id = 'qq', question = '閉じる?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    local winid = panel_wins()
    check_true(winid ~= nil)
    vim.api.nvim_win_close(winid, true)
    chat.on_pending()
    check_eq(panel_wins(), nil)
    check_true(chat.is_open())
  end)

  it('パネルを閉じても入力欄の高さが変わらない', function()
    panel_request = {
      kind = 'question',
      id = 'q23',
      sessionId = 's1',
      questions = { { id = 'qq', question = '高さ?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local _, input = chat_wins()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    check_eq(vim.api.nvim_win_get_height(input), 3)
    vim.api.nvim_win_close(panel_wins(), true)
    check_eq(vim.api.nvim_win_get_height(input), 3)
  end)

  it('入力欄を閉じると質問パネルも閉じる', function()
    panel_request = {
      kind = 'question',
      id = 'q22',
      sessionId = 's1',
      questions = { { id = 'qq', question = '閉じる?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    local _, input = chat_wins()
    vim.api.nvim_win_close(input, true)
    check_true(vim.wait(1000, function()
      return panel_wins() == nil
    end))
    check_eq(chat.is_open(), false)
  end)

  it('複数選択はトグルして完了で送る', function()
    panel_request = {
      kind = 'question',
      id = 'q2',
      sessionId = 's1',
      questions = {
        { id = 'qq', question = 'いくつ?', multiSelect = true, options = { { label = 'A' }, { label = 'B' } } },
      },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    local lines = panel_lines()
    check_true(lines[2]:find('✓', 1, true) ~= nil)
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(
      responded,
      { { id = 'q2', outcome = 'answered', answers = { { questionId = 'qq', selected = { 'A', 'B' } } } } }
    )
    check_eq(panel_wins(), nil)
  end)

  it('自由入力を選ぶと入力欄へ移って:wでcustomを送る', function()
    panel_request = {
      kind = 'question',
      id = 'q3',
      sessionId = 's1',
      questions = { { id = 'qq', question = '自由?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    local input_buf = vim.api.nvim_get_current_buf()
    check_true(vim.api.nvim_buf_get_name(input_buf):sub(-#'dsh-nvim-input') == 'dsh-nvim-input')
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { 'ほか' })
    vim.cmd('write')
    check_eq(
      responded,
      { { id = 'q3', outcome = 'answered', answers = { { questionId = 'qq', selected = {}, custom = 'ほか' } } } }
    )
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '' })
    check_eq(panel_wins(), nil)
  end)

  it('Escで保留に戻し未送信のままにする', function()
    panel_request = {
      kind = 'question',
      id = 'q4',
      sessionId = 's1',
      questions = { { id = 'qq', question = '後で?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', '<Esc>'))
    check_eq(responded, {})
    check_eq(panel_wins(), nil)
    panel_request = nil
  end)

  it('パネル表示中はダブルEscでも生成を止めずパネルも残す', function()
    panel_request = {
      kind = 'question',
      id = 'qesc',
      sessionId = 's1',
      questions = { { id = 'qq', question = '止めない?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    check_eq(chat._escape_cancel(1000), false)
    check_eq(chat._escape_cancel(1200), false)
    check_eq(chat._escape_from_insert(1300), false)
    check_eq(cancel_calls, 0)
    check_true(panel_wins() ~= nil)
    check_eq(responded, {})
    panel_request = nil
  end)

  it('パネル表示中のEscは時刻を残さず閉じた直後の単独Escで止めない', function()
    panel_request = {
      kind = 'question',
      id = 'qescreset',
      sessionId = 's1',
      questions = { { id = 'qq', question = '数えない?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    check_eq(chat._escape_cancel(1000), false)
    check_true(press('n', '<Esc>'))
    check_eq(panel_wins(), nil)
    check_eq(chat._escape_cancel(1100), false)
    check_eq(cancel_calls, 0)
    check_eq(chat._escape_cancel(1200), true)
    check_eq(cancel_calls, 1)
    panel_request = nil
  end)

  it('パネルをEscで閉じると直前のEsc記録を消す', function()
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    check_eq(chat._escape_cancel(1000), false)
    check_eq(cancel_calls, 0)
    panel_request = {
      kind = 'question',
      id = 'qescbefore',
      sessionId = 's1',
      questions = { { id = 'qq', question = '挟む?', options = { { label = 'A' } } } },
    }
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    check_true(press('n', '<Esc>'))
    check_eq(panel_wins(), nil)
    check_eq(chat._escape_cancel(1100), false)
    check_eq(cancel_calls, 0)
    check_eq(chat._escape_cancel(1200), true)
    check_eq(cancel_calls, 1)
    panel_request = nil
  end)

  it('セッションを切り替えると保留に戻り戻ると再表示する', function()
    panel_request = {
      kind = 'question',
      id = 'q5',
      sessionId = 's1',
      questions = { { id = 'qq', question = '戻る?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> one' })
    chat.open()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    vim.api.nvim_win_set_cursor(panel_wins(), { 3, 0 })
    local other = make_transcript({ '> two' })
    chat.show(other)
    check_eq(panel_wins(), nil)
    check_eq(responded, {})
    chat.show(transcript_buf)
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    local lines = panel_lines()
    check_eq(lines[1], '戻る?')
    check_eq(vim.api.nvim_win_get_cursor(panel_wins())[1], 3)
  end)

  it('窓カーソルを直接動かしてもその行を選ぶ', function()
    panel_request = {
      kind = 'question',
      id = 'qcur',
      sessionId = 's1',
      questions = { { id = 'qq', question = 'どれ?', options = { { label = 'A' }, { label = 'B' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    vim.api.nvim_win_set_cursor(panel_wins(), { 3, 0 })
    check_true(press('n', '<CR>'))
    check_eq(
      responded,
      { { id = 'qcur', outcome = 'answered', answers = { { questionId = 'qq', selected = { 'B' } } } } }
    )
    panel_request = nil
  end)

  it('表示中のリクエストが閉じたらパネルを閉じる', function()
    panel_request = {
      kind = 'question',
      id = 'q6',
      sessionId = 's1',
      questions = { { id = 'qq', question = '消える?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    panel_request = nil
    chat.on_pending()
    check_eq(panel_wins(), nil)
  end)

  it('承認パネルは許可と拒否を送る', function()
    panel_request = { kind = 'approval', id = 'a7', sessionId = 's1', toolName = 'bash', reason = 'rm が必要です' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    local lines = panel_lines()
    check_eq(lines[1], '承認: bash')
    check_eq(lines[2], 'rm が必要です')
    check_true(panel_wins() ~= nil)
    vim.api.nvim_win_set_cursor(panel_wins(), { 4, 0 })
    check_true(press('n', '<CR>'))
    check_eq(responded, { { id = 'a7', outcome = 'rejected' } })
    panel_request = { kind = 'approval', id = 'a8', sessionId = 's1', toolName = 'bash' }
    responded = {}
    chat.on_pending()
    lines = panel_lines()
    check_eq(lines[1], '承認: bash')
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(responded, { { id = 'a8', outcome = 'allowed-once' } })
  end)

  it('改行を含む理由を1行にまとめて描く', function()
    panel_request = {
      kind = 'approval',
      id = 'an',
      sessionId = 's1',
      toolName = 'bash',
      reason = '一行目\n二行目',
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local ok, err = pcall(chat.on_pending)
    if not ok then
      error(err, 2)
    end
    check_eq(panel_lines()[2], '一行目 二行目')
    panel_request = nil
  end)

  it('パネルを開くと最終行がパネルの上に見える', function()
    panel_request = { kind = 'approval', id = 'ap', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    local lines = {}
    for i = 1, 100 do
      lines[i] = 'line ' .. i
    end
    transcript_buf = make_transcript(lines)
    chat.open()
    local hist = chat_wins()
    chat.on_pending()
    local panel = panel_wins()
    check_true(panel ~= nil)
    local last = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(hist))
    local last_row = vim.fn.screenpos(hist, last, 1).row
    local panel_top = vim.api.nvim_win_get_position(panel)[1] + 1
    check_true(last_row > 0)
    check_true(last_row < panel_top)
    panel_request = nil
  end)

  it('畳まれた最終行でもパネルの上に余白が残る', function()
    panel_request = { kind = 'approval', id = 'af', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    local lines = {}
    local kinds = {}
    for i = 1, 30 do
      lines[i] = 'line ' .. i
      kinds[i] = 'other'
    end
    lines[31] = '- [tool bash (done)]'
    kinds[31] = 'fold_head'
    for i = 32, 40 do
      lines[i] = '  out' .. i
      kinds[i] = 'fold_body'
    end
    transcript_buf = make_transcript(lines)
    vim.b[transcript_buf].dsh_line_kinds = kinds
    chat.open()
    local hist = chat_wins()
    chat.on_pending()
    local panel = panel_wins()
    check_true(panel ~= nil)
    local fold_row = vim.fn.screenpos(hist, 31, 1).row
    local panel_top = vim.api.nvim_win_get_position(panel)[1] + 1
    check_true(fold_row > 0)
    check_true(fold_row < panel_top)
    panel_request = nil
  end)

  it('自由入力を後回しにすると:wは通常送信になる', function()
    panel_request = {
      kind = 'question',
      id = 'qc',
      sessionId = 's1',
      questions = { { id = 'qq', question = '自由?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_true(press('n', '<Esc>'))
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '通常メッセージ' })
    vim.cmd('write')
    check_eq(responded, {})
    check_eq(submitted, { '通常メッセージ' })
    panel_request = nil
  end)

  it('WinResizedでパネルの位置を追随する', function()
    panel_request = { kind = 'approval', id = 'ar', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local saved_columns = vim.o.columns
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    local before = vim.api.nvim_win_get_config(panel_wins()).col
    local ok, err = pcall(function()
      vim.o.columns = saved_columns + 40
      vim.cmd('wincmd =')
      vim.api.nvim_exec_autocmds('WinResized', {})
      check_true(vim.api.nvim_win_get_config(panel_wins()).col ~= before)
    end)
    vim.o.columns = saved_columns
    vim.cmd('wincmd =')
    panel_request = nil
    if not ok then
      error(err, 2)
    end
  end)

  it('複数質問の途中項目を自由入力しても送らず次の質問へ進む', function()
    panel_request = {
      kind = 'question',
      id = 'qm',
      sessionId = 's1',
      questions = {
        { id = 'qq1', question = '一つ目?', options = { { label = 'A' } } },
        { id = 'qq2', question = '二つ目?', options = { { label = 'B' } } },
      },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    local input_buf = vim.api.nvim_get_current_buf()
    check_true(vim.api.nvim_buf_get_name(input_buf):sub(-#'dsh-nvim-input') == 'dsh-nvim-input')
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '自由1' })
    vim.cmd('write')
    check_eq(responded, {})
    local lines = panel_lines()
    check_true(lines ~= nil)
    check_eq(lines[1], '二つ目?')
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '' })
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(responded, {
      {
        id = 'qm',
        outcome = 'answered',
        answers = {
          { questionId = 'qq1', selected = {}, custom = '自由1' },
          { questionId = 'qq2', selected = { 'B' } },
        },
      },
    })
  end)

  it('hとlで前後の質問に移動し回答済みの選択を表示する', function()
    panel_request = {
      kind = 'question',
      id = 'qnav1',
      sessionId = 's1',
      questions = {
        { id = 'qq1', question = '一つ目?', options = { { label = 'A' } } },
        { id = 'qq2', question = '二つ目?', options = { { label = 'B' } } },
      },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(panel_lines()[1], '二つ目?')
    check_true(press('n', 'h'))
    local lines = panel_lines()
    check_eq(lines[1], '一つ目?')
    check_eq(lines[2], '✓ A')
    check_true(press('n', 'l'))
    check_eq(panel_lines()[1], '二つ目?')
  end)

  it('未回答の質問ではlを押しても次へ進まない', function()
    panel_request = {
      kind = 'question',
      id = 'qnav2',
      sessionId = 's1',
      questions = {
        { id = 'qq1', question = '一つ目?', options = { { label = 'A' } } },
        { id = 'qq2', question = '二つ目?', options = { { label = 'B' } } },
      },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'l'))
    check_eq(panel_lines()[1], '一つ目?')
  end)

  it('戻って選び直しても送信する回答は質問順に重複しない', function()
    panel_request = {
      kind = 'question',
      id = 'qnav3',
      sessionId = 's1',
      questions = {
        { id = 'qq1', question = '一つ目?', options = { { label = 'A' }, { label = 'B' } } },
        { id = 'qq2', question = '二つ目?', options = { { label = 'C' } } },
      },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_true(press('n', 'h'))
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    check_eq(#responded[1].answers, 2)
    check_eq(responded[1].answers[1], { questionId = 'qq1', selected = { 'B' } })
    check_eq(responded[1].answers[2], { questionId = 'qq2', selected = { 'C' } })
  end)

  it('自由入力で答えた後に移動してもcustomを最終送信に含める', function()
    panel_request = {
      kind = 'question',
      id = 'qnav4',
      sessionId = 's1',
      questions = {
        { id = 'qq1', question = '一つ目?', options = { { label = 'A' } } },
        { id = 'qq2', question = '二つ目?', options = { { label = 'B' } } },
      },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '自由1' })
    vim.cmd('write')
    check_eq(panel_lines()[1], '二つ目?')
    check_true(press('n', 'h'))
    check_eq(panel_lines()[3], '✓ 自由入力')
    check_true(press('n', 'l'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    check_eq(responded[1].answers[1], { questionId = 'qq1', selected = {}, custom = '自由1' })
    check_eq(responded[1].answers[2], { questionId = 'qq2', selected = { 'B' } })
  end)

  it('hで戻ってmultiSelectの選択を外すと送信する回答も外れた状態になる', function()
    panel_request = {
      kind = 'question',
      id = 'qnav5',
      sessionId = 's1',
      questions = {
        { id = 'qq1', question = '一つ目?', multiSelect = true, options = { { label = 'A' }, { label = 'B' } } },
        { id = 'qq2', question = '二つ目?', options = { { label = 'C' } } },
      },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(panel_lines()[1], '二つ目?')
    check_true(press('n', 'h'))
    check_eq(panel_lines()[2], '✓ A')
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(panel_lines()[2], 'A')
    check_true(press('n', 'l'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    check_eq(responded[1].answers[1], { questionId = 'qq1', selected = {} })
    check_eq(responded[1].answers[2], { questionId = 'qq2', selected = { 'C' } })
  end)

  it('承認パネルではh/lが質問移動をせず既定の左右移動になる', function()
    panel_request = { kind = 'approval', id = 'anav', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    local lines = panel_lines()
    check_true(press('n', 'l'))
    check_true(vim.api.nvim_win_get_cursor(panel_wins())[2] > 0)
    check_true(press('n', 'h'))
    check_eq(vim.api.nvim_win_get_cursor(panel_wins())[2], 0)
    check_eq(panel_lines(), lines)
    check_eq(responded, {})
  end)

  it('送信中にh/lを押しても質問を移動せず送信中を知らせる', function()
    panel_request = {
      kind = 'question',
      id = 'qnav6',
      sessionId = 's1',
      questions = {
        { id = 'qq1', question = '一つ目?', options = { { label = 'A' } } },
        { id = 'qq2', question = '二つ目?', options = { { label = 'B' } } },
      },
    }
    responded = {}
    respond_ok = true
    defer_respond = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    local before = #chat_notified
    check_true(press('n', 'h'))
    check_eq(panel_lines()[1], '二つ目?')
    check_eq(#chat_notified, before + 1)
    check_true(chat_notified[#chat_notified]:find('送信中です', 1, true) ~= nil)
    check_true(pending_respond_cb ~= nil)
    pending_respond_cb(true)
    pending_respond_cb = nil
    defer_respond = false
  end)

  it('送信失敗後に戻って回答を変えても再送の回答が欠けず重複しない', function()
    panel_request = {
      kind = 'question',
      id = 'qnav7',
      sessionId = 's1',
      questions = {
        { id = 'qq1', question = '一つ目?', options = { { label = 'A' }, { label = 'B' } } },
        { id = 'qq2', question = '二つ目?', options = { { label = 'C' } } },
      },
    }
    responded = {}
    respond_ok = false
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    check_true(press('n', 'h'))
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    respond_ok = true
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(#responded, 2)
    check_eq(#responded[2].answers, 2)
    check_eq(responded[2].answers[1], { questionId = 'qq1', selected = { 'B' } })
    check_eq(responded[2].answers[2], { questionId = 'qq2', selected = { 'C' } })
  end)

  it('送信成功でも次の質問のパネル窓が残る', function()
    panel_request = {
      kind = 'question',
      id = 'qm2',
      sessionId = 's1',
      questions = {
        { id = 'qq1', question = '一つ目?', options = { { label = 'A' } } },
        { id = 'qq2', question = '二つ目?', options = { { label = 'B' } } },
      },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_true(panel_wins() ~= nil)
    local lines = panel_lines()
    check_eq(lines[1], '二つ目?')
  end)

  it('送信失敗後のリトライで回答が重複しない', function()
    panel_request = {
      kind = 'question',
      id = 'qf',
      sessionId = 's1',
      questions = { { id = 'qq', question = '失敗?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = false
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    check_true(panel_wins() ~= nil)
    respond_ok = true
    check_true(press('n', '<CR>'))
    check_eq(#responded, 2)
    check_eq(responded[2], { id = 'qf', outcome = 'answered', answers = { { questionId = 'qq', selected = { 'A' } } } })
  end)

  it('自由入力を選んでいなければ:wは通常promptとして送る', function()
    panel_request = {
      kind = 'question',
      id = 'qp',
      sessionId = 's1',
      questions = { { id = 'qq', question = '答え?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    submit_result = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    local input_buf = nil
    for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
      if name:sub(-#'dsh-nvim-input') == 'dsh-nvim-input' then
        input_buf = vim.api.nvim_win_get_buf(winid)
      end
    end
    check_true(input_buf ~= nil)
    vim.api.nvim_set_current_win(panel_wins())
    vim.cmd('wincmd p')
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { 'ふつうの発言' })
    vim.cmd('write')
    check_eq(responded, {})
    check_eq(submitted, { 'ふつうの発言' })
    check_true(panel_wins() ~= nil)
  end)

  it('承認パネルに自由入力行はない', function()
    panel_request = { kind = 'approval', id = 'ap', sessionId = 's1', toolName = 'bash' }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    local lines = panel_lines()
    check_true(lines ~= nil)
    check_eq(lines[2], '許可（1回だけ）')
    check_eq(lines[3], '拒否')
    check_eq(#lines, 3)
  end)

  it('パネル窓を手で閉じると保留に戻り:wが横取りされない', function()
    panel_request = {
      kind = 'question',
      id = 'qc',
      sessionId = 's1',
      questions = { { id = 'qq', question = '閉じる?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    submit_result = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    local winid = panel_wins()
    check_true(winid ~= nil)
    vim.api.nvim_win_close(winid, true)
    check_eq(panel_wins(), nil)
    local input_buf = nil
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w))
      if name:sub(-#'dsh-nvim-input') == 'dsh-nvim-input' then
        input_buf = vim.api.nvim_win_get_buf(w)
      end
    end
    check_true(input_buf ~= nil)
    vim.api.nvim_set_current_win(input_buf and vim.fn.bufwinid(input_buf) or 0)
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '通常発言' })
    vim.cmd('write')
    check_eq(responded, {})
    check_eq(submitted, { '通常発言' })
  end)

  it('チャットタブが裏にある時の通知でタブもフォーカスも移らない', function()
    panel_request = {
      kind = 'question',
      id = 'qb',
      sessionId = 's1',
      questions = { { id = 'qq', question = '裏側?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local chat_tab = vim.api.nvim_get_current_tabpage()
    vim.cmd('tabnew')
    local other_tab = vim.api.nvim_get_current_tabpage()
    local other_win = vim.api.nvim_get_current_win()
    check_true(chat.on_pending ~= nil)
    chat.on_pending()
    check_eq(vim.api.nvim_get_current_tabpage(), other_tab)
    check_eq(vim.api.nvim_get_current_win(), other_win)
    check_true(panel_request ~= nil)
    vim.api.nvim_set_current_tabpage(chat_tab)
    chat.on_pending()
    check_true(panel_wins() ~= nil)
  end)

  it('Escで後回しにした同じ質問は保留通知で再表示しない', function()
    panel_request = {
      kind = 'question',
      id = 'qe',
      sessionId = 's1',
      questions = { { id = 'qq', question = '保留?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    check_true(press('n', '<Esc>'))
    check_eq(panel_wins(), nil)
    chat.on_pending()
    check_eq(panel_wins(), nil)
    check_eq(responded, {})
  end)

  it('自由入力は成功するまで入力欄に残る', function()
    panel_request = {
      kind = 'question',
      id = 'qkeep',
      sessionId = 's1',
      questions = { { id = 'qq', question = '残す?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = false
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '残したい文' })
    vim.cmd('write')
    check_eq(#responded, 1)
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '残したい文' })
    check_true(panel_wins() ~= nil)
  end)

  it('同じバッファを再度表示しても進行中のパネルを捨てない', function()
    panel_request = {
      kind = 'question',
      id = 'qsame',
      sessionId = 's1',
      questions = { { id = 'qq', question = '残る?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    chat.show(transcript_buf)
    check_true(panel_wins() ~= nil)
    local lines = panel_lines()
    check_eq(lines[1], '残る?')
  end)

  it('送信中は選択確定を二重に送らない', function()
    panel_request = {
      kind = 'question',
      id = 'qg',
      sessionId = 's1',
      questions = { { id = 'qq', question = '一度だけ?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    defer_respond = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    vim.api.nvim_win_set_cursor(panel_wins(), { 2, 0 })
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    check_true(pending_respond_cb ~= nil)
    pending_respond_cb(true)
    pending_respond_cb = nil
    defer_respond = false
    check_eq(panel_wins(), nil)
    check_eq(#responded, 1)
  end)

  it('送信中にパネルを手で閉じても成功コールバックが窓を作り直さない', function()
    panel_request = {
      kind = 'question',
      id = 'qfc',
      sessionId = 's1',
      questions = { { id = 'qq', question = '閉じる?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    defer_respond = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    vim.api.nvim_win_set_cursor(panel_wins(), { 2, 0 })
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    local winid = panel_wins()
    check_true(winid ~= nil)
    vim.api.nvim_win_close(winid, true)
    check_eq(panel_wins(), nil)
    check_true(pending_respond_cb ~= nil)
    pending_respond_cb(true)
    pending_respond_cb = nil
    defer_respond = false
    check_eq(panel_wins(), nil)
    check_eq(#responded, 1)
  end)

  it('不正な形のリクエストではパネルを出さない', function()
    panel_request = { kind = 'question', id = 'bad', sessionId = 's1', questions = {} }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_eq(panel_wins(), nil)
    panel_request = nil
  end)

  it('戻り先タブが無効ならtabpreviousへ戻る', function()
    panel_request = nil
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    local home_tab = vim.api.nvim_get_current_tabpage()
    chat.open()
    local chat_tab = vim.api.nvim_get_current_tabpage()
    vim.cmd('tabnew')
    vim.api.nvim_set_current_tabpage(home_tab)
    vim.cmd('tabclose')
    vim.api.nvim_set_current_tabpage(chat_tab)
    chat.toggle()
    check_true(vim.api.nvim_get_current_tabpage() ~= chat_tab)
  end)

  it('他のセッションの質問ではパネルを出さない', function()
    panel_request = {
      kind = 'question',
      id = 'q9',
      sessionId = 's2',
      questions = { { id = 'qq', question = '他?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_eq(panel_wins(), nil)
  end)

  it('Escで後回しにした質問をチャットタブへ戻ると再表示する', function()
    panel_request = {
      kind = 'question',
      id = 'qret1',
      sessionId = 's1',
      questions = { { id = 'qq', question = '戻す?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local chat_tab = vim.api.nvim_get_current_tabpage()
    chat.on_pending()
    check_true(panel_wins() ~= nil)
    check_true(press('n', '<Esc>'))
    check_eq(panel_wins(), nil)
    chat.on_pending()
    check_eq(panel_wins(), nil)
    vim.cmd('tabnew')
    vim.api.nvim_set_current_tabpage(chat_tab)
    vim.api.nvim_exec_autocmds('TabEnter', {})
    check_true(panel_wins() ~= nil)
    check_eq(panel_lines()[1], '戻す?')
  end)

  it('手で閉じたパネルをチャットタブへ戻ると再表示する', function()
    panel_request = {
      kind = 'question',
      id = 'qret2',
      sessionId = 's1',
      questions = { { id = 'qq', question = '戻す2?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local chat_tab = vim.api.nvim_get_current_tabpage()
    chat.on_pending()
    local winid = panel_wins()
    check_true(winid ~= nil)
    vim.api.nvim_win_close(winid, true)
    check_eq(panel_wins(), nil)
    vim.cmd('tabnew')
    vim.api.nvim_set_current_tabpage(chat_tab)
    vim.api.nvim_exec_autocmds('TabEnter', {})
    check_true(panel_wins() ~= nil)
    check_eq(panel_lines()[1], '戻す2?')
  end)

  it('セッション切替でも途中回答と自由入力下書きを保持する', function()
    panel_request = {
      kind = 'question',
      id = 'qkeepstate',
      sessionId = 's1',
      questions = {
        { id = 'qq1', question = '一つ目?', options = { { label = 'A' } } },
        { id = 'qq2', question = '二つ目?', multiSelect = true, options = { { label = 'B' }, { label = 'C' } } },
      },
    }
    responded = {}
    respond_ok = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> one' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(panel_lines()[1], '二つ目?')
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    local input_buf = nil
    for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
      if name:sub(-#'dsh-nvim-input') == 'dsh-nvim-input' then
        input_buf = vim.api.nvim_win_get_buf(winid)
      end
    end
    check_true(input_buf ~= nil)
    local other = make_transcript({ '> two' })
    package.loaded['dsh_nvim'].session_id_for_buffer = function(bufnr)
      if bufnr == transcript_buf then
        return 's1'
      elseif bufnr == other then
        return 's2'
      end
      return nil
    end
    chat.show(other)
    check_eq(panel_wins(), nil)
    chat.show(transcript_buf)
    vim.api.nvim_exec_autocmds('TabEnter', {})
    local lines = panel_lines()
    check_true(lines ~= nil)
    check_eq(lines[1], '二つ目?')
    check_true(lines[2]:find('✓', 1, true) ~= nil)
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '保持した文' })
    check_true(panel_wins() ~= nil)
    vim.api.nvim_set_current_win(vim.fn.bufwinid(input_buf))
    vim.cmd('write')
    check_eq(responded[1].answers[1], { questionId = 'qq1', selected = { 'A' } })
    check_eq(responded[1].answers[2], { questionId = 'qq2', selected = { 'B' }, custom = '保持した文' })
  end)

  it('飛行中の後回し後に成功しても入力欄の下書きを消さない', function()
    panel_request = {
      kind = 'question',
      id = 'qflight',
      sessionId = 's1',
      questions = { { id = 'qq', question = '飛行?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    defer_respond = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    local input_buf = vim.api.nvim_get_current_buf()
    check_true(vim.api.nvim_buf_get_name(input_buf):sub(-#'dsh-nvim-input') == 'dsh-nvim-input')
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '残したいもの' })
    vim.cmd('write')
    check_true(press('n', '<Esc>'))
    check_true(pending_respond_cb ~= nil)
    pending_respond_cb(true)
    pending_respond_cb = nil
    defer_respond = false
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '残したいもの' })
  end)

  it('前リクエストの失敗表示を別リクエストへ残さない', function()
    panel_request = {
      kind = 'question',
      id = 'qerr1',
      sessionId = 's1',
      questions = { { id = 'qq', question = '一つ目?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = false
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_true(panel_lines()[#panel_lines()]:find('応答を送れませんでした', 1, true) ~= nil)
    panel_request = {
      kind = 'question',
      id = 'qerr2',
      sessionId = 's1',
      questions = { { id = 'qq', question = '二つ目?', options = { { label = 'B' } } } },
    }
    chat.on_pending()
    local lines = panel_lines()
    check_true(lines ~= nil)
    check_eq(lines[1], '二つ目?')
    for _, line in ipairs(lines) do
      check_true(line:find('応答を送れませんでした', 1, true) == nil)
    end
  end)

  it('送信中にEnterとwを押しても通知して弾く', function()
    panel_request = {
      kind = 'question',
      id = 'qbusy',
      sessionId = 's1',
      questions = { { id = 'qq', question = '忙しい?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    defer_respond = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    check_true(#chat_notified >= 0)
    check_true(press('n', '<CR>'))
    local enter_index = nil
    for index, message in ipairs(chat_notified) do
      if message:find('送信中', 1, true) ~= nil then
        enter_index = index
      end
    end
    check_true(enter_index ~= nil)
    check_eq(chat_notified_levels[enter_index], vim.log.levels.WARN)
    local input_buf = nil
    for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
      if name:sub(-#'dsh-nvim-input') == 'dsh-nvim-input' then
        input_buf = vim.api.nvim_win_get_buf(winid)
      end
    end
    check_true(input_buf ~= nil)
    vim.api.nvim_set_current_win(vim.fn.bufwinid(input_buf))
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '通常' })
    vim.cmd('write')
    local write_index = nil
    for index, message in ipairs(chat_notified) do
      if message:find('送信中', 1, true) ~= nil then
        write_index = index
      end
    end
    check_true(write_index ~= nil)
    check_eq(chat_notified_levels[write_index], vim.log.levels.WARN)
    check_eq(#responded, 1)
    check_true(pending_respond_cb ~= nil)
    pending_respond_cb(true)
    pending_respond_cb = nil
    defer_respond = false
  end)

  it('送信中の再送通知はエラーではなく警告にする', function()
    panel_request = {
      kind = 'question',
      id = 'qbusy2',
      sessionId = 's1',
      questions = { { id = 'qq', question = '忙しい?', options = { { label = 'A' } } } },
    }
    responded = {}
    respond_ok = true
    defer_respond = true
    local chat = fresh_chat()
    set_panel_fake()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    chat.on_pending()
    check_true(press('n', 'j'))
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    local before = #chat_notified
    check_true(press('n', '<CR>'))
    check_eq(#responded, 1)
    check_eq(#chat_notified, before + 1)
    check_true(chat_notified[#chat_notified]:find('送信中です', 1, true) ~= nil)
    check_eq(chat_notified_levels[#chat_notified], vim.log.levels.WARN)
    check_true(pending_respond_cb ~= nil)
    pending_respond_cb(true)
    pending_respond_cb = nil
    defer_respond = false
    panel_request = nil
  end)
end)

describe('chat message queue', function()
  local function input_buffer()
    local _, input = chat_wins()
    return vim.api.nvim_win_get_buf(input)
  end

  local function open_chat()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    package.loaded['dsh_nvim'].open_session_id = function()
      return 's1'
    end
    chat.open()
    local bufnr = input_buffer()
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '' })
    return chat
  end

  local function input_statusline()
    local _, input = chat_wins()
    return vim.api.nvim_get_option_value('statusline', { win = input })
  end

  local function queue_panel_anywhere()
    for _, winid in ipairs(vim.api.nvim_list_wins()) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
      if name:sub(-#'dsh-nvim-queue') == 'dsh-nvim-queue' then
        return winid
      end
    end
    return nil
  end

  local function queue_panel_wins()
    for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
      if name:sub(-#'dsh-nvim-queue') == 'dsh-nvim-queue' then
        return winid
      end
    end
    return nil
  end

  it('キューの高さも履歴末尾の余白に含める', function()
    local chat = open_chat()
    local hist = chat_wins()
    local ns = vim.api.nvim_get_namespaces()['dsh_nvim_history_padding']
    local function padding_count()
      local marks = vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(hist), ns, 0, -1, { details = true })
      return marks[1] ~= nil and #marks[1][4].virt_lines or 0
    end
    local before = padding_count()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.open_queue_panel()
    check_true(padding_count() > before)
    queue_items = {}
    chat.refresh_queue()
    check_eq(padding_count(), before)
  end)

  local function panel_lines()
    local winid = queue_panel_wins()
    if winid == nil then
      return nil
    end
    return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(winid), 0, -1, false)
  end

  local function press(mode, lhs)
    local winid = queue_panel_wins()
    if winid == nil then
      return false
    end
    local map = keymap_of(vim.api.nvim_win_get_buf(winid), mode, lhs)
    if map == nil or type(map.callback) ~= 'function' then
      return false
    end
    map.callback()
    return true
  end

  it('キューがあるとパネルを自動で開きフォーカスは移さない', function()
    local chat = open_chat()
    local _, input = chat_wins()
    queue_items = {
      { id = 'q1', text = '一つ目', attachments = {}, editable = true },
      { id = 'q2', text = '二つ目', attachments = { 'image' }, editable = false },
    }
    chat.refresh_queue()
    check_true(queue_panel_wins() ~= nil)
    check_eq(vim.api.nvim_get_current_win(), input)
    local lines = panel_lines()
    check_true(lines[1]:find('一つ目', 1, true) ~= nil)
    check_true(lines[2]:find('[画像] 二つ目', 1, true) ~= nil)
  end)

  it('キューが空になると閉じてフォーカスを入力欄へ戻す', function()
    local chat = open_chat()
    local _, input = chat_wins()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.refresh_queue()
    vim.api.nvim_set_current_win(queue_panel_wins())
    queue_items = {}
    chat.refresh_queue()
    check_eq(queue_panel_wins(), nil)
    check_eq(vim.api.nvim_get_current_win(), input)
  end)

  it('編集中は自動で開かない', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.open_queue_panel()
    press('n', 'e')
    check_eq(queue_panel_wins(), nil)
    chat.refresh_queue()
    check_eq(queue_panel_wins(), nil)
  end)

  it('open_queue_panelはパネルにフォーカスする', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    check_true(chat.open_queue_panel())
    check_eq(vim.api.nvim_get_current_win(), queue_panel_wins())
  end)

  it('Ctrl-j/kで入力欄・キュー・履歴を上下に移動する', function()
    local chat = open_chat()
    local hist, input = chat_wins()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.open_queue_panel()
    local queue_win = queue_panel_wins()
    check_true(queue_win ~= nil)
    local function press_key(winid, lhs)
      local map = keymap_of(vim.api.nvim_win_get_buf(winid), 'n', lhs)
      check_true(map ~= nil and type(map.callback) == 'function')
      map.callback()
    end
    vim.api.nvim_set_current_win(input)
    press_key(input, '<C-k>')
    check_eq(vim.api.nvim_get_current_win(), queue_win)
    press_key(queue_win, '<C-k>')
    check_eq(vim.api.nvim_get_current_win(), hist)
    press_key(hist, '<C-j>')
    check_eq(vim.api.nvim_get_current_win(), queue_win)
    press_key(queue_win, '<C-j>')
    check_eq(vim.api.nvim_get_current_win(), input)
  end)

  it('手動で閉じても次のキュー更新で開き直す', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.refresh_queue()
    check_true(queue_panel_wins() ~= nil)
    press('n', 'q')
    check_eq(queue_panel_wins(), nil)
    chat.refresh_queue()
    check_true(queue_panel_wins() ~= nil)
  end)

  it('キュー追加で自動オープンしてもモードとカレント窓を変えない', function()
    local chat = open_chat()
    local _, input = chat_wins()
    vim.cmd('startinsert')
    local mode_before = vim.api.nvim_get_mode().mode
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.refresh_queue()
    check_true(queue_panel_wins() ~= nil)
    check_eq(vim.api.nvim_get_mode().mode, mode_before)
    check_eq(vim.api.nvim_get_current_win(), input)
    vim.cmd('stopinsert')
  end)

  it('非フォーカスのパネルは空になってもカレント窓を動かさない', function()
    local chat = open_chat()
    local hist = chat_wins()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.refresh_queue()
    vim.api.nvim_set_current_win(hist)
    queue_items = {}
    chat.refresh_queue()
    check_eq(queue_panel_wins(), nil)
    check_eq(vim.api.nvim_get_current_win(), hist)
  end)

  it('パネルを:closeで閉じても再び開ける', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.refresh_queue()
    vim.api.nvim_set_current_win(queue_panel_wins())
    vim.cmd('close')
    check_eq(queue_panel_wins(), nil)
    chat.refresh_queue()
    check_true(queue_panel_wins() ~= nil)
  end)

  it('編集中のタブ復帰では自動で開かない', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.open_queue_panel()
    press('n', 'e')
    check_eq(queue_panel_wins(), nil)
    local chat_tab = vim.api.nvim_get_current_tabpage()
    vim.cmd('tabnew')
    vim.api.nvim_set_current_tabpage(chat_tab)
    vim.api.nvim_exec_autocmds('TabEnter', {})
    check_eq(queue_panel_wins(), nil)
  end)

  it('裏タブでは自動で開かずタブ復帰で開く', function()
    local chat = open_chat()
    local chat_tab = vim.api.nvim_get_current_tabpage()
    vim.cmd('tabnew')
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.refresh_queue()
    check_eq(queue_panel_anywhere(), nil)
    vim.api.nvim_set_current_tabpage(chat_tab)
    vim.api.nvim_exec_autocmds('TabEnter', {})
    check_true(queue_panel_anywhere() ~= nil)
  end)

  it('パネルを開いてj/kで選択を動かす', function()
    local chat = open_chat()
    queue_items = {
      { id = 'q1', text = 'one', attachments = {}, editable = true },
      { id = 'q2', text = 'two', attachments = {}, editable = true },
    }
    check_true(chat.open_queue_panel())
    check_true(queue_panel_wins() ~= nil)
    check_eq(vim.api.nvim_win_get_cursor(queue_panel_wins())[1], 1)
    check_true(press('n', 'j'))
    check_eq(vim.api.nvim_win_get_cursor(queue_panel_wins())[1], 2)
    check_true(press('n', 'j'))
    check_eq(vim.api.nvim_win_get_cursor(queue_panel_wins())[1], 2)
    check_true(press('n', 'k'))
    check_eq(vim.api.nvim_win_get_cursor(queue_panel_wins())[1], 1)
  end)

  it('実行中はCRで即時送信する', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    queue_state = { status = 'busy' }
    chat.open_queue_panel()
    check_true(press('n', '<CR>'))
    check_eq(#queue_actions, 1)
    check_eq(queue_actions[1].id, 'q1')
    check_eq(queue_actions[1].action, 'steer')
  end)

  it('実行中でなければCRは即時送信せず警告する', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    queue_state = { status = 'idle' }
    chat.open_queue_panel()
    check_true(press('n', '<CR>'))
    check_eq(#queue_actions, 0)
    check_true(chat_notified[#chat_notified]:find('実行中のみ', 1, true) ~= nil)
  end)

  it('dで削除する', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.open_queue_panel()
    check_true(press('n', 'd'))
    check_eq(queue_actions[1].id, 'q1')
    check_eq(queue_actions[1].action, 'remove')
  end)

  it('qで閉じる', function()
    local chat = open_chat()
    chat.open_queue_panel()
    check_true(press('n', 'q'))
    check_eq(queue_panel_wins(), nil)
  end)

  it('eで入力欄に読み込んで:wで保存する', function()
    local chat = open_chat()
    queue_items = {
      { id = 'q1', text = '元の文', attachments = {}, editable = true },
      { id = 'q2', text = '次の文', attachments = {}, editable = true },
    }
    chat.open_queue_panel()
    check_true(press('n', 'e'))
    check_eq(queue_panel_wins(), nil)
    local bufnr = input_buffer()
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '元の文' })
    check_true(input_statusline():find('編集中 #1', 1, true) ~= nil)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '直した文' })
    vim.cmd('write')
    check_eq(#queue_actions, 1)
    check_eq(queue_actions[1].action, 'edit')
    check_eq(queue_actions[1].text, '直した文')
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '' })
    check_true(input_statusline():find('編集中', 1, true) == nil)
    check_true(queue_panel_wins() ~= nil)
  end)

  it('保存に失敗したら編集モードを続けて再:wで再送する', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = '元の文', attachments = {}, editable = true } }
    chat.open_queue_panel()
    press('n', 'e')
    local bufnr = input_buffer()
    queue_action_result = false
    queue_action_error = { message = '処理済みです' }
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '失敗する文' })
    vim.cmd('write')
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '失敗する文' })
    check_true(chat_notified[#chat_notified]:find('処理済みです', 1, true) ~= nil)
    check_true(input_statusline():find('編集中', 1, true) ~= nil)
    queue_action_result = true
    vim.cmd('write')
    check_eq(#queue_actions, 2)
    check_eq(queue_actions[2].action, 'edit')
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '' })
  end)

  it('保存中に項目が消えたら成功しても本文を消さない', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = '元の文', attachments = {}, editable = true } }
    chat.open_queue_panel()
    press('n', 'e')
    local bufnr = input_buffer()
    defer_queue_action = true
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '保存中の文' })
    vim.cmd('write')
    queue_items = {}
    chat.refresh_queue()
    pending_queue_action_cb(true)
    pending_queue_action_cb = nil
    defer_queue_action = false
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '保存中の文' })
  end)

  it('ノーマルモードのEscで編集モードを中止し開始前の内容に戻す', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = '元の文', attachments = {}, editable = true } }
    chat.open_queue_panel()
    local bufnr = input_buffer()
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '下書き' })
    press('n', 'e')
    local map = keymap_of(bufnr, 'n', '<Esc>')
    map.callback()
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '下書き' })
    check_true(input_statusline():find('編集中', 1, true) == nil)
    check_true(queue_panel_wins() ~= nil)
  end)

  it('編集中のstatuslineに全セグメントを並べる', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.open_queue_panel()
    press('n', 'e')
    check_eq(
      input_statusline(),
      status_line({
        { 'DshNvimStatusBusy', '編集中 #1（:w 保存 / Esc 中止）' },
        { 'DshNvimStatusIdle', '待機中' },
        { 'DshNvimStatusContext', 'ctx --' },
        { 'DshNvimStatusSpeed', '-- tok/s' },
      })
    )
  end)

  it('編集中に順序が変わるとstatuslineの番号を追随する', function()
    local chat = open_chat()
    queue_items = {
      { id = 'q1', text = 'one', attachments = {}, editable = true },
      { id = 'q2', text = 'two', attachments = {}, editable = true },
    }
    chat.open_queue_panel()
    vim.api.nvim_win_set_cursor(queue_panel_wins(), { 2, 0 })
    press('n', 'e')
    check_true(input_statusline():find('編集中 #2', 1, true) ~= nil)
    queue_items = { { id = 'q2', text = 'two', attachments = {}, editable = true } }
    chat.refresh_queue()
    check_true(input_statusline():find('編集中 #1', 1, true) ~= nil)
  end)

  it('編集中の項目がキューから消えたら通知して解除する', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = '元の文', attachments = {}, editable = true } }
    chat.open_queue_panel()
    press('n', 'e')
    local bufnr = input_buffer()
    queue_items = {}
    chat.refresh_queue()
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '元の文' })
    check_true(chat_notified[#chat_notified]:find('キューから消えました', 1, true) ~= nil)
  end)

  it('テキスト以外を含む項目は編集しない', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = '画像', attachments = { 'image' }, editable = false } }
    chat.open_queue_panel()
    check_true(press('n', 'e'))
    check_eq(#queue_actions, 0)
    check_true(chat_notified[#chat_notified]:find('編集できません', 1, true) ~= nil)
    check_true(queue_panel_wins() ~= nil)
  end)

  it('カーソルを動かした位置の項目を操作する', function()
    local chat = open_chat()
    queue_items = {
      { id = 'q1', text = 'one', attachments = {}, editable = true },
      { id = 'q2', text = 'two', attachments = {}, editable = true },
      { id = 'q3', text = 'three', attachments = {}, editable = true },
    }
    chat.open_queue_panel()
    vim.api.nvim_win_set_cursor(queue_panel_wins(), { 3, 0 })
    local panel_buf = vim.api.nvim_win_get_buf(queue_panel_wins())
    vim.api.nvim_exec_autocmds('CursorMoved', { buffer = panel_buf })
    local lines = vim.api.nvim_buf_get_lines(panel_buf, 0, -1, false)
    check_eq(lines[1]:sub(1, 1), ' ')
    check_eq(lines[3]:sub(1, 1), '>')
    check_true(press('n', 'd'))
    check_eq(queue_actions[1].id, 'q3')
  end)

  it('空のキューではCRとdとeが何もしない', function()
    local chat = open_chat()
    queue_items = {}
    queue_state = { status = 'busy' }
    chat.open_queue_panel()
    check_true(press('n', '<CR>'))
    check_true(press('n', 'd'))
    check_true(press('n', 'e'))
    check_eq(#queue_actions, 0)
  end)

  it('複数行の項目を編集して保存すると改行を保って送る', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = '一行目\n二行目', attachments = {}, editable = true } }
    chat.open_queue_panel()
    press('n', 'e')
    local bufnr = input_buffer()
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '一行目', '二行目' })
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '一行目', '二行目 追記' })
    vim.cmd('write')
    check_eq(queue_actions[1].text, '一行目\n二行目 追記')
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '' })
  end)

  it('送信中はeもCR連打も弾く', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    queue_state = { status = 'busy' }
    defer_queue_action = true
    chat.open_queue_panel()
    press('n', '<CR>')
    check_eq(#queue_actions, 1)
    press('n', '<CR>')
    press('n', 'e')
    check_eq(#queue_actions, 1)
    check_true(chat_notified[#chat_notified]:find('送信中です', 1, true) ~= nil)
    pending_queue_action_cb(true)
    pending_queue_action_cb = nil
    defer_queue_action = false
  end)

  it('入力欄に下書きがあるとeで編集を始めない', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    local bufnr = input_buffer()
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '下書き' })
    chat.open_queue_panel()
    press('n', 'e')
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '下書き' })
    check_true(chat_notified[#chat_notified]:find('下書きがあります', 1, true) ~= nil)
  end)

  it('セッション切替で編集を中止し本文も消す', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = '元の文', attachments = {}, editable = true } }
    chat.open_queue_panel()
    press('n', 'e')
    local bufnr = input_buffer()
    package.loaded['dsh_nvim'].open_session_id = function()
      return 's2'
    end
    chat.refresh_queue()
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '' })
    check_true(chat_notified[#chat_notified]:find('セッションを切り替えた', 1, true) ~= nil)
    check_true(input_statusline():find('編集中', 1, true) == nil)
  end)

  it('セッションが閉じたら編集を中止して開始前の内容に戻す', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = '元の文', attachments = {}, editable = true } }
    chat.open_queue_panel()
    press('n', 'e')
    local bufnr = input_buffer()
    package.loaded['dsh_nvim'].open_session_id = function()
      return nil
    end
    queue_items = {}
    chat.refresh_queue()
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '' })
    check_true(chat_notified[#chat_notified]:find('セッションが閉じた', 1, true) ~= nil)
    check_true(input_statusline():find('編集中', 1, true) == nil)
  end)

  it('挿入モードのEscは編集を中止しない', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = '元の文', attachments = {}, editable = true } }
    chat.open_queue_panel()
    press('n', 'e')
    local bufnr = input_buffer()
    local map = keymap_of(bufnr, 'i', '<Esc>')
    map.callback()
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '元の文' })
    check_true(input_statusline():find('編集中', 1, true) ~= nil)
  end)

  it('項目が減ると選択を末尾にclampする', function()
    local chat = open_chat()
    queue_items = {
      { id = 'q1', text = 'one', attachments = {}, editable = true },
      { id = 'q2', text = 'two', attachments = {}, editable = true },
      { id = 'q3', text = 'three', attachments = {}, editable = true },
    }
    chat.open_queue_panel()
    vim.api.nvim_win_set_cursor(queue_panel_wins(), { 3, 0 })
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.refresh_queue()
    check_eq(vim.api.nvim_win_get_cursor(queue_panel_wins())[1], 1)
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(queue_panel_wins()), 0, -1, false)
    check_eq(lines[1]:sub(1, 1), '>')
  end)

  it('パネルが別バッファを表示しているときは操作しない', function()
    local chat = open_chat()
    queue_items = { { id = 'q1', text = 'one', attachments = {}, editable = true } }
    chat.open_queue_panel()
    local queue_buf = vim.api.nvim_win_get_buf(queue_panel_wins())
    local other = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(queue_panel_wins(), other)
    local map = keymap_of(queue_buf, 'n', 'd')
    map.callback()
    check_eq(#queue_actions, 0)
  end)

  it('パネルの高さは10行までに抑える', function()
    local chat = open_chat()
    queue_items = {}
    for i = 1, 12 do
      queue_items[i] = { id = 'q' .. i, text = 'item ' .. i, attachments = {}, editable = true }
    end
    chat.open_queue_panel()
    check_eq(vim.api.nvim_win_get_height(queue_panel_wins()), 10)
  end)

  it('キューパネルを開いたままチャットを閉じても残らない', function()
    local chat = open_chat()
    chat.open_queue_panel()
    local _, input = chat_wins()
    vim.api.nvim_win_close(input, true)
    vim.wait(1000, function()
      return queue_panel_wins() == nil
    end)
    check_eq(queue_panel_wins(), nil)
  end)
end)

describe('slash commands', function()
  local function input_buffer()
    return vim.api.nvim_get_current_buf()
  end

  it('スラッシュ行はコマンドとして送る', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input = input_buffer()
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { '/compact' })
    vim.cmd('write')
    check_eq(run_command_lines, { '/compact' })
    check_eq(submitted, {})
    check_eq(vim.api.nvim_buf_get_lines(input, 0, -1, false), { '' })
  end)

  it('不明なコマンドは下書きを戻す', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    run_command_result = false
    chat.open()
    local input = input_buffer()
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { '/nope' })
    vim.cmd('write')
    check_eq(run_command_lines, { '/nope' })
    check_eq(submitted, {})
    check_eq(vim.api.nvim_buf_get_lines(input, 0, -1, false), { '/nope' })
    check_eq(vim.api.nvim_get_option_value('modified', { buf = input }), false)
  end)

  it('複数行のスラッシュ行はプロンプトとして送る', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input = input_buffer()
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { '/compact', 'arg' })
    vim.cmd('write')
    check_eq(run_command_lines, {})
    check_eq(submitted, { '/compact\narg' })
  end)

  it('ローカルコマンドはホストに送らない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input = input_buffer()
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { '/model' })
    vim.cmd('write')
    check_eq(local_command_name, 'model')
    check_eq(local_command_ran, true)
    check_eq(run_command_lines, {})
    check_eq(submitted, {})
    check_eq(vim.api.nvim_buf_get_lines(input, 0, -1, false), { '' })
  end)

  it('ローカルコマンドに引数を渡す', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input = input_buffer()
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { '/permission workspace-write' })
    vim.cmd('write')
    check_eq(local_command_name, 'permission')
    check_eq(local_command_ran, true)
    check_eq(local_command_args, 'workspace-write')
    check_eq(run_command_lines, {})
  end)

  it('コマンドの二重実行の判断はrun_commandに任せる', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    defer_command = true
    chat.open()
    local input = input_buffer()
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { '/compact' })
    vim.cmd('write')
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { '/compact' })
    vim.cmd('write')
    check_eq(#run_command_lines, 2)
    pending_command_cb(true)
    pending_command_cb = nil
    defer_command = false
  end)

  it('/ だけでは送らない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input = input_buffer()
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { '/' })
    vim.cmd('write')
    check_eq(run_command_lines, {})
    check_eq(submitted, {})
    check_eq(vim.api.nvim_buf_get_lines(input, 0, -1, false), { '/' })
  end)

  it('先頭に空白を置いた行はプロンプトとして送る', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input = input_buffer()
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { ' /compact' })
    vim.cmd('write')
    check_eq(run_command_lines, {})
    check_eq(submitted, { ' /compact' })
  end)

  it('CRLFの行末を取り除いてコマンドにする', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input = input_buffer()
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { '/compact\r' })
    vim.cmd('write')
    check_eq(run_command_lines, { '/compact' })
  end)

  it('別セッションに切り替わったら下書きを戻さない', function()
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    local session_id = 's1'
    package.loaded['dsh_nvim'].open_session_id = function()
      return session_id
    end
    defer_command = true
    chat.open()
    local input = input_buffer()
    vim.api.nvim_buf_set_lines(input, 0, -1, false, { '/nope' })
    vim.cmd('write')
    session_id = 's2'
    pending_command_cb(false)
    pending_command_cb = nil
    defer_command = false
    check_eq(vim.api.nvim_buf_get_lines(input, 0, -1, false), { '' })
  end)

  it('スラッシュ補完はローカルを先に出す', function()
    local chat = fresh_chat()
    local items = chat._command_candidates('/')
    check_eq(items[1].word, '/model')
    check_eq(items[2].word, '/permission')
    check_eq(items[3].word, '/compact')
    check_eq(items[1].kind, 'local')
    check_eq(items[3].kind, 'command')
  end)

  it('スラッシュ補完は前置きで絞り、入力済みの語は出さない', function()
    local chat = fresh_chat()
    check_eq(#chat._command_candidates('/co'), 1)
    check_eq(chat._command_candidates('/compact'), {})
  end)
end)

describe('chat statusline', function()
  local function open_with_state(state_fn)
    local chat = fresh_chat()
    transcript_buf = make_transcript({ '> hi' })
    package.loaded['dsh_nvim'].open_session_id = function()
      return 's1'
    end
    package.loaded['dsh_nvim'].open_session_state = state_fn
    chat.open()
    local hist, input = chat_wins()
    return chat, input, hist
  end

  it('状態と経過時間を組み立てる', function()
    local chat = fresh_chat()
    check_eq(chat._statusline_text(nil, 0), '--')
    check_eq(chat._statusline_text({ status = 'idle' }, 0), '待機中  ctx --  -- tok/s')
    check_eq(
      chat._statusline_text({ status = 'busy', turn_started_at = 1000 }, 42000),
      '実行中 41秒  ctx --  -- tok/s'
    )
    check_eq(
      chat._statusline_text({ status = 'busy', turn_started_at = 1000 }, 181000),
      '実行中 3分  ctx --  -- tok/s'
    )
    check_eq(chat._statusline_text({ status = 'busy' }, 0), '実行中  ctx --  -- tok/s')
    check_eq(chat._statusline_text({ status = 'error' }, 0), 'エラー  ctx --  -- tok/s')
  end)

  it('負の経過時間は0秒に丸める', function()
    local chat = fresh_chat()
    check_eq(
      chat._statusline_text({ status = 'busy', turn_started_at = 5000 }, 1000),
      '実行中 0秒  ctx --  -- tok/s'
    )
  end)

  it('セグメントを分けて返す', function()
    local chat = fresh_chat()
    check_eq(chat._statusline_segments({ status = 'idle' }, 0), { '待機中', 'ctx --', '-- tok/s' })
  end)

  it('コンテキストの割合とトークン数を組み立てる', function()
    local chat = fresh_chat()
    local state = {
      status = 'idle',
      metrics = { prompt_tokens = 12345, context_window = 128000, tokens_per_second = 12.34 },
    }
    check_eq(chat._statusline_text(state, 0), '待機中  ctx 10% 12.3k/128k  12.3 tok/s')
  end)

  it('100万以上のトークンはMで表す', function()
    local chat = fresh_chat()
    check_eq(
      chat._statusline_text({ status = 'idle', metrics = { prompt_tokens = 1500000, context_window = 2000000 } }, 0),
      '待機中  ctx 75% 1.5M/2M  -- tok/s'
    )
  end)

  it('片方だけの数値は残して表示する', function()
    local chat = fresh_chat()
    check_eq(
      chat._statusline_text({ status = 'idle', metrics = { prompt_tokens = 999 } }, 0),
      '待機中  ctx 999  -- tok/s'
    )
    check_eq(
      chat._statusline_text({ status = 'idle', metrics = { context_window = 64000 } }, 0),
      '待機中  ctx --/64k  -- tok/s'
    )
  end)

  it('速度0は0として表示する', function()
    local chat = fresh_chat()
    check_eq(
      chat._statusline_text({ status = 'idle', metrics = { tokens_per_second = 0 } }, 0),
      '待機中  ctx --  0 tok/s'
    )
  end)

  it('不正なmetrics値は無視する', function()
    local chat = fresh_chat()
    local nan = 0 / 0
    check_eq(
      chat._statusline_text(
        { status = 'idle', metrics = { prompt_tokens = -1, context_window = 0, tokens_per_second = nan } },
        0
      ),
      '待機中  ctx --  -- tok/s'
    )
  end)

  it('丸めで1000になる数は上の単位に上げる', function()
    local chat = fresh_chat()
    check_eq(
      chat._statusline_text({ status = 'idle', metrics = { prompt_tokens = 999949, context_window = 1000000 } }, 0),
      '待機中  ctx 100% 999.9k/1M  -- tok/s'
    )
    check_eq(
      chat._statusline_text({ status = 'idle', metrics = { prompt_tokens = 999950, context_window = 1000000 } }, 0),
      '待機中  ctx 100% 1M/1M  -- tok/s'
    )
  end)

  it('metrics入りのstatuslineを%をエスケープして設定する', function()
    local chat, input = open_with_state(function()
      return {
        status = 'busy',
        turn_started_at = os.time() * 1000 - 125000,
        metrics = { prompt_tokens = 12345, context_window = 128000, tokens_per_second = 12.5 },
      }
    end)
    check_eq(
      vim.api.nvim_get_option_value('statusline', { win = input }),
      status_line({
        { 'DshNvimStatusBusy', '実行中 2分' },
        { 'DshNvimStatusContext', 'ctx 10%% 12.3k/128k' },
        { 'DshNvimStatusSpeed', '12.5 tok/s' },
      })
    )
    chat._stop_status_timer()
  end)

  it('入力欄のstatuslineに表示する', function()
    local chat, input = open_with_state(function()
      return { status = 'busy', turn_started_at = os.time() * 1000 - 125000 }
    end)
    check_eq(
      vim.api.nvim_get_option_value('statusline', { win = input }),
      status_line({
        { 'DshNvimStatusBusy', '実行中 2分' },
        { 'DshNvimStatusContext', 'ctx --' },
        { 'DshNvimStatusSpeed', '-- tok/s' },
      })
    )
    chat._stop_status_timer()
  end)

  it('セッション未 open なら -- を出す', function()
    local _, input = open_with_state(function()
      return nil
    end)
    check_eq(
      vim.api.nvim_get_option_value('statusline', { win = input }),
      status_line({ { 'DshNvimStatusUnknown', '--' } })
    )
  end)

  it('更新で表示が変わる', function()
    local session_state = { status = 'idle' }
    local chat, input = open_with_state(function()
      return session_state
    end)
    check_eq(
      vim.api.nvim_get_option_value('statusline', { win = input }),
      status_line({
        { 'DshNvimStatusIdle', '待機中' },
        { 'DshNvimStatusContext', 'ctx --' },
        { 'DshNvimStatusSpeed', '-- tok/s' },
      })
    )
    session_state = { status = 'busy', turn_started_at = os.time() * 1000 - 61000 }
    chat.update_statusline()
    check_eq(
      vim.api.nvim_get_option_value('statusline', { win = input }),
      status_line({
        { 'DshNvimStatusBusy', '実行中 1分' },
        { 'DshNvimStatusContext', 'ctx --' },
        { 'DshNvimStatusSpeed', '-- tok/s' },
      })
    )
    chat._stop_status_timer()
  end)

  it('実行中だけタイマーを回す', function()
    local session_state = { status = 'busy', turn_started_at = os.time() * 1000 }
    local chat = open_with_state(function()
      return session_state
    end)
    check_true(chat._status_timer_active())
    session_state = { status = 'idle' }
    chat.update_statusline()
    check_true(not chat._status_timer_active())
    chat._stop_status_timer()
  end)

  it('statuslineは入力欄の窓だけに設定する', function()
    local _, input, hist = open_with_state(function()
      return { status = 'idle' }
    end)
    check_eq(
      vim.api.nvim_get_option_value('statusline', { win = input }),
      status_line({
        { 'DshNvimStatusIdle', '待機中' },
        { 'DshNvimStatusContext', 'ctx --' },
        { 'DshNvimStatusSpeed', '-- tok/s' },
      })
    )
    check_true(vim.api.nvim_get_option_value('statusline', { win = hist }):find('待機中', 1, true) == nil)
    check_eq(float_wins(), {})
  end)

  it('セッションが閉じたら -- に戻してタイマーを止める', function()
    local session_state = { status = 'busy', turn_started_at = os.time() * 1000 }
    local chat, input = open_with_state(function()
      return session_state
    end)
    check_true(chat._status_timer_active())
    session_state = nil
    chat.update_statusline()
    check_eq(
      vim.api.nvim_get_option_value('statusline', { win = input }),
      status_line({ { 'DshNvimStatusUnknown', '--' } })
    )
    check_true(not chat._status_timer_active())
  end)

  it('入力欄を閉じるとタイマーを止める', function()
    local chat, input = open_with_state(function()
      return { status = 'busy', turn_started_at = os.time() * 1000 }
    end)
    check_true(chat._status_timer_active())
    vim.api.nvim_win_close(input, true)
    chat.update_statusline()
    check_true(not chat._status_timer_active())
    vim.cmd('tabclose')
  end)

  it('タブを閉じるとタイマーを止める', function()
    local chat = open_with_state(function()
      return { status = 'busy', turn_started_at = os.time() * 1000 }
    end)
    check_true(chat._status_timer_active())
    vim.cmd('tabclose')
    chat.update_statusline()
    check_true(not chat._status_timer_active())
  end)
end)
