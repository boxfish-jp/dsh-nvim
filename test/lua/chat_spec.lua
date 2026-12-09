local submitted
local submit_result
local defer_submit
local pending_submit_cb
local cancel_calls
local transcript_buf

local function close_extra_tabs()
  local tabs = vim.api.nvim_list_tabpages()
  for i = #tabs, 2, -1 do
    vim.api.nvim_set_current_tabpage(tabs[i])
    vim.cmd('tabclose')
  end
  if tabs[1] ~= nil then
    vim.api.nvim_set_current_tabpage(tabs[1])
  end
end

local function make_transcript(lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  return buf
end

local function fresh_chat()
  close_extra_tabs()
  package.loaded['dsh_nvim.chat'] = nil
  submitted = {}
  submit_result = true
  defer_submit = false
  pending_submit_cb = nil
  cancel_calls = 0
  transcript_buf = nil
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
    current_transcript_buffer = function()
      return transcript_buf
    end,
  }
  package.loaded['dsh_nvim'] = fake
  package.loaded['dsh_nvim.init'] = fake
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
    else
      hist = winid
    end
  end
  return hist, input
end

local function keymap_of(bufnr, mode, lhs)
  for _, map in ipairs(vim.api.nvim_buf_get_keymap(bufnr, mode)) do
    if map.lhs:lower() == lhs:lower() then
      return map
    end
  end
  return nil
end

describe('chat window', function()
  it('開くと2窓のタブができて入力にフォーカスする', function()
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

  it('開いているセッションが無ければ案内を表示する', function()
    local chat = fresh_chat()
    chat.open()
    local hist = chat_wins()
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(hist), 0, -1, false)
    check_true(#lines >= 1)
    check_true(lines[1]:find('セッション') ~= nil)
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
    vim.cmd('write')
    check_eq(submitted, { '残る' })
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '残る' })
    check_true(vim.wait(1000, function()
      return vim.api.nvim_get_option_value('modified', { buf = input_buf })
    end))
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

  it('非同期で失敗したら本文を残してmodifiedを立てる', function()
    local chat = fresh_chat()
    defer_submit = true
    transcript_buf = make_transcript({ '> hi' })
    chat.open()
    local input_buf = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { '残るはず' })
    vim.cmd('write')
    pending_submit_cb(false)
    check_eq(vim.api.nvim_buf_get_lines(input_buf, 0, -1, false), { '残るはず' })
    check_true(vim.wait(1000, function()
      return vim.api.nvim_get_option_value('modified', { buf = input_buf })
    end))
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
    local hist, input = chat_wins()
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
    vim.api.nvim_exec_autocmds('WinScrolled', {})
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
end)
