local ui = require('dsh_nvim.ui')

local function rendered(items)
  local bufnr = ui.ensure_buffer({}, 's1')
  ui.render(bufnr, items)
  return bufnr
end

describe('ui.render', function()
  it('render後は書換不可になる', function()
    local bufnr = rendered({
      { kind = 'user', id = 'e2', seq = 2, text = 'hello' },
    })
    check_eq(vim.api.nvim_get_option_value('modifiable', { buf = bufnr }), false)
  end)

  it('描画に失敗しても書換不可へ戻して例外を出す', function()
    local bufnr = ui.ensure_buffer({}, 's1')
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'orig' })
    local saved = vim.api.nvim_buf_set_lines
    vim.api.nvim_buf_set_lines = function()
      error('boom')
    end
    local ok, err = pcall(ui.render, bufnr, {
      { kind = 'user', id = 'e2', seq = 2, text = 'hello' },
    })
    vim.api.nvim_buf_set_lines = saved
    check_eq(ok, false)
    check_true(tostring(err):find('boom', 1, true) ~= nil)
    check_eq(vim.api.nvim_get_option_value('modifiable', { buf = bufnr }), false)
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'orig' })
  end)

  it('thinkingを見出しと本文で描く', function()
    local bufnr = rendered({
      { kind = 'thinking', id = 'e3:thinking', seq = 3, text = 'why\nbecause', streaming = false },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'thinking', 'why', 'because' })
  end)

  it('行種別をbuffer変数に記録する', function()
    local bufnr = rendered({
      { kind = 'user', id = 'e2', seq = 2, text = 'hello\nworld' },
      { kind = 'thinking', id = 'e3:thinking', seq = 3, text = 'why\nbecause', streaming = false },
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'done', text = 'out1\nout2' },
      { kind = 'assistant', id = 'e5', seq = 5, text = 'done', streaming = false },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), {
      '> hello',
      '> world',
      'thinking',
      'why',
      'because',
      '- tool bash (done)',
      '  out1',
      '  out2',
      'done',
    })
    check_eq(vim.b[bufnr].dsh_line_kinds, {
      'other',
      'other',
      'fold_head',
      'fold_body',
      'fold_body',
      'fold_head',
      'fold_body',
      'fold_body',
      'other',
    })
  end)

  it('実行中のthinkingも見出しと本文で描く', function()
    local bufnr = rendered({
      { kind = 'thinking', id = 'live-thinking:a1', seq = 3, text = 'half', streaming = true },
    })
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    check_eq(lines[1], 'thinking …')
    check_true(lines[2]:sub(1, 4) == 'half')
    check_eq(vim.b[bufnr].dsh_line_kinds, { 'fold_head', 'fold_body' })
  end)

  it('toolの見出しにtitleを出す', function()
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'done', title = 'list files', text = 'out' },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '- tool list files (done)', '  out' })
  end)

  it('titleの無いtoolは名前で出す', function()
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'done', text = 'out' },
      { kind = 'tool', id = 'tool:c2', seq = 5, name = 'bash', status = 'done', title = '', text = 'out' },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), {
      '- tool bash (done)',
      '  out',
      '- tool bash (done)',
      '  out',
    })
  end)

  it('空白だけのtitleは名前で出す', function()
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'done', title = '  \t ', text = 'out' },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '- tool bash (done)', '  out' })
  end)
end)

describe('ui.ensure_buffer', function()
  it('履歴バッファをmarkdownで作りTreesitterハイライトを有効にする', function()
    local bufnr = ui.ensure_buffer({}, 's1')
    check_eq(vim.api.nvim_get_option_value('filetype', { buf = bufnr }), 'markdown')
    check_true(vim.treesitter.highlighter.active[bufnr] ~= nil)
  end)

  it('Treesitterが使えない場合は組み込みシンタックスへ落とす', function()
    local bufnr = vim.api.nvim_create_buf(false, true)
    local saved = vim.treesitter.start
    vim.treesitter.start = function()
      error('no parser')
    end
    local ok, err = pcall(ui.enable_highlight, bufnr)
    vim.treesitter.start = saved
    check_true(ok)
    check_eq(err, nil)
    check_eq(vim.api.nvim_get_option_value('syntax', { buf = bufnr }), 'markdown')
  end)

  it('同じセッションでは同じバッファを返す', function()
    local buffers = {}
    local first = ui.ensure_buffer(buffers, 's1')
    local second = ui.ensure_buffer(buffers, 's1')
    check_eq(second, first)
  end)
end)

describe('ui.fold_expr', function()
  it('行種別で折りたたみレベルを返す', function()
    local bufnr = rendered({
      { kind = 'user', id = 'e2', seq = 2, text = 'hello' },
      { kind = 'thinking', id = 'e3:thinking', seq = 3, text = 'why', streaming = false },
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'done', text = 'out' },
    })
    vim.api.nvim_set_current_buf(bufnr)
    check_eq(ui.fold_expr(1), '0')
    check_eq(ui.fold_expr(2), '>1')
    check_eq(ui.fold_expr(3), '1')
    check_eq(ui.fold_expr(4), '>1')
    check_eq(ui.fold_expr(5), '1')
    check_eq(ui.fold_expr(99), '0')
  end)

  it('行種別の無いbufferでは0を返す', function()
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'plain' })
    vim.api.nvim_set_current_buf(bufnr)
    check_eq(ui.fold_expr(1), '0')
  end)

  it('foldexpr用のグローバル関数を定義する', function()
    check_true(_G.dsh_nvim_fold_expr == ui.fold_expr)
  end)

  it('行種別はキャッシュからも読める', function()
    local bufnr = rendered({
      { kind = 'thinking', id = 'e3:thinking:0', seq = 3, text = 'why', streaming = false },
    })
    vim.b[bufnr].dsh_line_kinds = nil
    vim.api.nvim_set_current_buf(bufnr)
    check_eq(ui.fold_expr(1), '>1')
    check_eq(ui.fold_expr(2), '1')
  end)
end)

describe('ui.fold_text', function()
  it('foldexpr用のグローバル関数を定義する', function()
    check_true(_G.dsh_nvim_fold_text == ui.fold_text)
  end)

  it('開始行のテキストだけを返す', function()
    local bufnr = rendered({
      { kind = 'thinking', id = 'e3:thinking:0', seq = 3, text = 'why\nbecause', streaming = false },
    })
    vim.api.nvim_set_current_buf(bufnr)
    check_eq(ui.fold_text(1), 'thinking')
  end)
end)

describe('ui.apply_folds', function()
  it('窓へ折りたたみ設定を当てる', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'e5', seq = 5, text = 'done', streaming = false },
    })
    local winid = vim.api.nvim_open_win(bufnr, false, {
      relative = 'editor',
      width = 40,
      height = 10,
      row = 1,
      col = 1,
    })
    ui.apply_folds(winid)
    check_eq(vim.api.nvim_get_option_value('foldmethod', { win = winid }), 'expr')
    check_true(vim.api.nvim_get_option_value('foldexpr', { win = winid }):find('dsh_nvim_fold_expr', 1, true) ~= nil)
    check_true(vim.api.nvim_get_option_value('foldtext', { win = winid }):find('dsh_nvim_fold_text', 1, true) ~= nil)
    check_eq(vim.api.nvim_get_option_value('foldlevel', { win = winid }), 0)
    vim.api.nvim_win_close(winid, true)
  end)

  it('自前のfoldexprとfoldtextがある窓では再適用しない', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'e5', seq = 5, text = 'done', streaming = false },
    })
    local winid = vim.api.nvim_open_win(bufnr, false, {
      relative = 'editor',
      width = 40,
      height = 10,
      row = 1,
      col = 1,
    })
    ui.apply_folds(winid)
    vim.api.nvim_set_option_value('foldlevel', 5, { win = winid })
    ui.apply_folds(winid)
    check_eq(vim.api.nvim_get_option_value('foldlevel', { win = winid }), 5)
    vim.api.nvim_win_close(winid, true)
  end)

  it('他人のfoldexprがある窓へは上書きする', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'e5', seq = 5, text = 'done', streaming = false },
    })
    local winid = vim.api.nvim_open_win(bufnr, false, {
      relative = 'editor',
      width = 40,
      height = 10,
      row = 1,
      col = 1,
    })
    vim.api.nvim_set_option_value('foldmethod', 'expr', { win = winid })
    vim.api.nvim_set_option_value('foldexpr', '1', { win = winid })
    vim.api.nvim_set_option_value('foldlevel', 3, { win = winid })
    ui.apply_folds(winid)
    check_eq(vim.api.nvim_get_option_value('foldmethod', { win = winid }), 'expr')
    check_true(vim.api.nvim_get_option_value('foldexpr', { win = winid }):find('dsh_nvim_fold_expr', 1, true) ~= nil)
    check_eq(vim.api.nvim_get_option_value('foldlevel', { win = winid }), 0)
    vim.api.nvim_win_close(winid, true)
  end)

  it('自前のfoldexprでも他人のfoldtextがある窓へは上書きする', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'e5', seq = 5, text = 'done', streaming = false },
    })
    local winid = vim.api.nvim_open_win(bufnr, false, {
      relative = 'editor',
      width = 40,
      height = 10,
      row = 1,
      col = 1,
    })
    ui.apply_folds(winid)
    vim.api.nvim_set_option_value('foldtext', 'other(v:foldstart)', { win = winid })
    vim.api.nvim_set_option_value('foldlevel', 5, { win = winid })
    ui.apply_folds(winid)
    check_true(vim.api.nvim_get_option_value('foldtext', { win = winid }):find('dsh_nvim_fold_text', 1, true) ~= nil)
    check_eq(vim.api.nvim_get_option_value('foldlevel', { win = winid }), 0)
    vim.api.nvim_win_close(winid, true)
  end)

  it('畳んだfoldの見出しに行数表示が含まれない', function()
    local bufnr = rendered({
      { kind = 'thinking', id = 'e3:thinking:0', seq = 3, text = 'why\nbecause', streaming = false },
    })
    vim.api.nvim_set_current_buf(bufnr)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    local winid = vim.api.nvim_get_current_win()
    ui.apply_folds(winid)
    check_eq(vim.fn.foldclosed(1), 1)
    check_eq(ui.fold_text(1), 'thinking')
  end)

  it('無効な窓では例外を出さない', function()
    local ok = pcall(ui.apply_folds, 99999)
    check_true(ok)
  end)
end)

describe('ui notification', function()
  it('空の通知を文言付きにする', function()
    local saved_notify = vim.notify
    local seen = {}
    vim.notify = function(message)
      seen[#seen + 1] = message
    end
    local ok, err = pcall(function()
      ui.show_error('')
      ui.show_error('dsh-nvim: bridge を起動できませんでした')
      ui.show_info('dsh-nvim: 接続しました')
    end)
    vim.notify = saved_notify
    if not ok then
      error(err, 2)
    end
    check_eq(seen, {
      'dsh-nvim: エラーが発生しました',
      'dsh-nvim: bridge を起動できませんでした',
      'dsh-nvim: 接続しました',
    })
  end)

  it('通知のtokenを伏字にする', function()
    local saved_notify = vim.notify
    local seen = {}
    vim.notify = function(message)
      seen[#seen + 1] = message
    end
    local ok, err = pcall(function()
      ui.show_error('failed at http://127.0.0.1:9/?token=secret123&x=1')
      ui.show_error('failed at http://x/?TOKEN%3Dsecret456')
      ui.show_error('failed at http://x/?token%3dsecret789')
    end)
    vim.notify = saved_notify
    if not ok then
      error(err, 2)
    end
    check_eq(seen, {
      'dsh-nvim: failed at http://127.0.0.1:9/?token=[redacted]&x=1',
      'dsh-nvim: failed at http://x/?TOKEN%3D[redacted]',
      'dsh-nvim: failed at http://x/?token%3d[redacted]',
    })
  end)
end)

describe('ui.key_lines', function()
  local function contains(lines, needle)
    for _, line in ipairs(lines) do
      if line:find(needle, 1, true) ~= nil then
        return true
      end
    end
    return false
  end

  it('絞り込みなしではコマンドとキーの全行を返す', function()
    local lines = ui.key_lines(nil)
    check_true(contains(lines, ':DshConnect'))
    check_true(contains(lines, ':DshKeys'))
    check_true(contains(lines, ':w'))
    check_true(contains(lines, '<C-c>'))
    check_true(contains(lines, 'ダブルEsc'))
    check_true(contains(lines, '履歴 <CR>'))
    check_true(contains(lines, 'パネル <Esc>'))
    check_eq(ui.key_lines(''), lines)
  end)

  it('部分一致で絞り込む', function()
    local lines = ui.key_lines('パネル')
    check_eq(#lines, 4)
    for _, line in ipairs(lines) do
      check_true(line:find('パネル', 1, true) ~= nil)
    end
    local commands = ui.key_lines(':Dsh')
    check_eq(#commands, 17)
    for _, line in ipairs(commands) do
      check_true(line:find(':Dsh', 1, true) ~= nil)
    end
  end)

  it('一致しなければ空を返す', function()
    check_eq(ui.key_lines('存在しない語xyz'), {})
  end)

  it('neo-tree aの行を含む', function()
    check_true(contains(ui.key_lines(nil), 'neo-tree a'))
  end)
end)

describe('ui.show_keys', function()
  it('絞り込んだ行を書換不可バッファで開く', function()
    local bufnr = ui.show_keys('パネル')
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    check_eq(lines, ui.key_lines('パネル'))
    check_eq(vim.api.nvim_get_option_value('buftype', { buf = bufnr }), 'nofile')
    check_eq(vim.api.nvim_get_option_value('modifiable', { buf = bufnr }), false)
    check_true(vim.api.nvim_buf_get_name(bufnr):sub(-#'dsh-nvim-keys') == 'dsh-nvim-keys')
    local winid = vim.fn.bufwinid(bufnr)
    if winid ~= -1 then
      vim.api.nvim_win_close(winid, true)
    end
  end)
end)

describe('ui.show_sessions', function()
  it('0件では知らせてnilを返す', function()
    local saved_notify = vim.notify
    local notified = {}
    vim.notify = function(message)
      notified[#notified + 1] = message
    end
    local got = 'unchanged'
    ui.show_sessions({}, function(choice)
      got = choice
    end)
    vim.notify = saved_notify
    check_eq(got, nil)
    check_eq(#notified, 1)
    check_true(notified[1]:find('セッションがありません', 1, true) ~= nil)
  end)
end)
describe('ui.status_string', function()
  it('別セッションがbusyのとき件数をbusy:Nで出す', function()
    check_eq(ui.status_string(true, { status = 'idle' }, 0, 2), 'dsh:idle busy:2')
  end)
  it('busyの別セッションが無ければbusy:Nを出さない', function()
    check_eq(ui.status_string(true, { status = 'idle' }, 0, 0), 'dsh:idle')
    check_eq(ui.status_string(true, { status = 'idle' }, 0), 'dsh:idle')
  end)
end)
