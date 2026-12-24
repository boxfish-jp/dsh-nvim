local ui = require('dsh_nvim.ui')
local mirror_state = require('dsh_nvim.state')

local function rendered(items)
  local bufnr = ui.ensure_buffer({}, 's1')
  ui.render(bufnr, items)
  return bufnr
end

local function user_sign_lines(bufnr)
  local placed = vim.fn.sign_getplaced(bufnr, { group = 'dsh_nvim_user' })[1]
  local lnums = {}
  for _, sign in ipairs(placed.signs) do
    lnums[#lnums + 1] = sign.lnum
  end
  table.sort(lnums)
  return lnums
end

local function user_marks(bufnr)
  local ns = vim.api.nvim_get_namespaces()['dsh_nvim_user_marks']
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
  local seen = {}
  for _, mark in ipairs(marks) do
    if mark[4].hl_group ~= nil then
      seen[#seen + 1] = {
        line = mark[2] + 1,
        end_row = mark[4].end_row,
        end_col = mark[4].end_col,
        hl_group = mark[4].hl_group,
        hl_eol = mark[4].hl_eol,
        priority = mark[4].priority,
      }
    end
  end
  table.sort(seen, function(left, right)
    return left.line < right.line
  end)
  return seen
end

local function user_virt_marks(bufnr)
  local ns = vim.api.nvim_get_namespaces()['dsh_nvim_user_marks']
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
  local seen = {}
  for _, mark in ipairs(marks) do
    if mark[4].virt_lines ~= nil then
      local chunks = {}
      for _, chunk in ipairs(mark[4].virt_lines[1] or {}) do
        chunks[#chunks + 1] = { text = chunk[1], hl = chunk[2] }
      end
      seen[#seen + 1] = {
        line = mark[2] + 1,
        above = mark[4].virt_lines_above == true,
        count = #mark[4].virt_lines,
        chunks = chunks,
      }
    end
  end
  table.sort(seen, function(left, right)
    if left.line ~= right.line then
      return left.line < right.line
    end
    return left.above and not right.above
  end)
  return seen
end

local function virt_names(marks)
  local names = {}
  for _, mark in ipairs(marks) do
    names[#names + 1] = mark.line .. (mark.above and ':above' or ':below')
  end
  return names
end

local function transcript_marks(bufnr)
  local ns = vim.api.nvim_get_namespaces()['dsh_nvim_transcript_marks']
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
  local seen = {}
  for _, mark in ipairs(marks) do
    seen[#seen + 1] = {
      line = mark[2] + 1,
      start = mark[3],
      finish = mark[4].end_col,
      group = mark[4].hl_group,
    }
  end
  table.sort(seen, function(left, right)
    if left.line ~= right.line then
      return left.line < right.line
    end
    return left.start < right.start
  end)
  return seen
end

local function marked_text(bufnr, mark)
  local line = vim.api.nvim_buf_get_lines(bufnr, mark.line - 1, mark.line, false)[1]
  return line:sub(mark.start + 1, mark.finish)
end

local function mark_names(marks)
  local names = {}
  for _, mark in ipairs(marks) do
    names[#names + 1] = mark.line .. ':' .. mark.hl_group
  end
  return names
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

  it('描画に失敗したら行種別を前の値へ戻す', function()
    local bufnr = ui.ensure_buffer({}, 's1')
    ui.render(bufnr, {
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'done', text = 'out' },
    })
    local before = vim.b[bufnr].dsh_line_kinds
    local saved = vim.api.nvim_buf_set_lines
    vim.api.nvim_buf_set_lines = function()
      error('boom')
    end
    local ok = pcall(ui.render, bufnr, {
      { kind = 'assistant', id = 'e5', seq = 5, text = 'done', streaming = false },
    })
    vim.api.nvim_buf_set_lines = saved
    check_eq(ok, false)
    check_eq(vim.b[bufnr].dsh_line_kinds, before)
    vim.api.nvim_set_current_buf(bufnr)
    check_eq(ui.fold_expr(1), '>1')
  end)

  it('thinkingを見出しと本文で描く', function()
    local bufnr = rendered({
      { kind = 'thinking', id = 'e3:thinking', seq = 3, text = 'why\nbecause', streaming = false },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { ' thinking', ' why', ' because' })
  end)

  it('agentメッセージを見出しと本文の折り畳みで描く', function()
    local bufnr = rendered({
      { kind = 'agent', id = 'e2', seq = 2, text = 'Agent lead sent a message: task\nsecond line' },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), {
      ' - agent: Agent lead sent a message: task',
      ' Agent lead sent a message: task',
      ' second line',
    })
    check_eq(vim.b[bufnr].dsh_line_kinds, { 'fold_head', 'fold_body', 'fold_body' })
    check_eq(user_sign_lines(bufnr), {})
    check_eq(user_marks(bufnr), {})
    vim.api.nvim_set_current_buf(bufnr)
    check_eq(ui.fold_expr(1), '>1')
    check_eq(ui.fold_expr(2), '1')
  end)

  it('行種別をbuffer変数に記録する', function()
    local bufnr = rendered({
      { kind = 'user', id = 'e2', seq = 2, text = 'hello\nworld' },
      { kind = 'thinking', id = 'e3:thinking', seq = 3, text = 'why\nbecause', streaming = false },
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'done', text = 'out1\nout2' },
      { kind = 'assistant', id = 'e5', seq = 5, text = 'done', streaming = false },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), {
      ' > hello',
      ' > world',
      ' thinking',
      ' why',
      ' because',
      ' - bash (done)',
      '   out1',
      '   out2',
      ' done',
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
    check_eq(lines[1], ' thinking …')
    check_true(lines[2]:sub(2, 5) == 'half')
    check_eq(vim.b[bufnr].dsh_line_kinds, { 'fold_head', 'fold_body' })
  end)

  it('toolの見出しにtitleを出す', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'bash',
        status = 'done',
        args = '{}',
        title = 'list files',
        text = 'out',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { ' - bash: list files (done)', '   out' })
  end)

  it('titleの無いtoolは種別名だけ出す', function()
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'done', args = '{}', text = 'out' },
      { kind = 'tool', id = 'tool:c2', seq = 5, name = 'bash', status = 'done', args = '{}', title = '', text = 'out' },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), {
      ' - bash (done)',
      '   out',
      ' - bash (done)',
      '   out',
    })
  end)

  it('空白だけのtitleは名前で出す', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'bash',
        status = 'done',
        args = '{}',
        title = '  \t ',
        text = 'out',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { ' - bash (done)', '   out' })
  end)

  it('bashの引数のdescriptionをcommandより先に出す', function()
    local args = '{"command":"ls -la","description":"list files"}'
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'bash',
        status = 'running',
        args = args,
        text = args,
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - bash: list files (running)' })
  end)

  it('bashのdescriptionが無ければcommandを出す', function()
    local args = '{"command":"ls -la"}'
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'running', args = args, text = args },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - bash: ls -la (running)' })
  end)

  it('pwshもbashの種別で出す', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'pwsh',
        status = 'done',
        args = '{"command":"dir"}',
        text = 'out',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - bash: dir (done)' })
  end)

  it('editのpathを見出しに出す', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'edit',
        status = 'done',
        args = '{"file_path":"lua/dsh_nvim/ui.lua","old_string":"a","new_string":"b"}',
        text = 'applied',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - edit: lua/dsh_nvim/ui.lua (done)' })
  end)

  it('apply_patchもeditの種別でpathを出す', function()
    local args = '{"input":"*** Begin Patch\\n*** Update File: lua/dsh_nvim/state.lua\\n@@\\n-a\\n+b\\n*** End Patch"}'
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'apply_patch',
        status = 'done',
        args = args,
        text = 'Done!',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - edit: lua/dsh_nvim/state.lua (done)' })
  end)

  it('readのfile_pathを見出しに出す', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'read',
        status = 'done',
        args = '{"file_path":"README.md"}',
        text = 'content',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - read: README.md (done)' })
  end)

  it('web_fetchもreadの種別でurlを出す', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'web_fetch',
        status = 'done',
        args = '{"url":"https://example.com/page"}',
        text = 'page',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - read: https://example.com/page (done)' })
  end)

  it('searchのqueriesを連結して出す', function()
    local args = '{"queries":["tool labels","fold header"]}'
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'web_search',
        status = 'running',
        args = args,
        text = args,
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - search: tool labels, fold header (running)' })
  end)

  it('searchのqueriesが空ならqueryを出す', function()
    local args = '{"queries":[],"query":"push_tool"}'
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'grep',
        status = 'running',
        args = args,
        text = args,
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - search: push_tool (running)' })
  end)

  it('引数の要約は最初の行だけ出す', function()
    local args = '{"command":"ls\\n-la"}'
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'bash',
        status = 'running',
        args = args,
        text = args,
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - bash: ls (running)' })
  end)

  it('othersはツール名を出し引数の最初の文字列を添える', function()
    local args = '{"prompt":"テストを調査する"}'
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'subagent',
        status = 'running',
        args = args,
        text = args,
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - subagent: テストを調査する (running)' })
  end)

  it('othersで引数が無ければツール名だけ出す', function()
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'list_agents', status = 'done', args = '{}', text = '' },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - list_agents (done)' })
  end)

  it('複数のtoolを種別ごとのラベルで区別する', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'bash',
        status = 'done',
        args = '{"command":"ls"}',
        text = 'a.txt',
      },
      {
        kind = 'tool',
        id = 'tool:c2',
        seq = 5,
        name = 'edit',
        status = 'done',
        args = '{"path":"a.lua"}',
        text = 'ok',
      },
      {
        kind = 'tool',
        id = 'tool:c3',
        seq = 6,
        name = 'read',
        status = 'done',
        args = '{"path":"b.txt"}',
        text = 'body',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), {
      ' - bash: ls (done)',
      '   a.txt',
      ' - edit: a.lua (done)',
      '   ok',
      ' - read: b.txt (done)',
      '   body',
    })
  end)

  it('errorの状態も見出しに出す', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'bash',
        status = 'error',
        args = '{"command":"false"}',
        text = 'Error: exit 1',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - bash: false (error)' })
  end)

  it('完了したtoolは出力を引数として解析しない', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'bash',
        status = 'done',
        args = '{}',
        text = '{"path":"output.json","command":"not args"}',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - bash (done)' })
  end)

  it('argsの無い実行中のtoolはtextを引数として解析する', function()
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'running', text = '{"command":"ls"}' },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - bash: ls (running)' })
  end)

  it('argsの無い完了したtoolはtextを引数として解析しない', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'bash',
        status = 'done',
        text = '{"path":"output.json"}',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - bash (done)' })
  end)

  it('titleより引数の要約を優先する', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:c1',
        seq = 4,
        name = 'bash',
        status = 'running',
        args = '{"command":"ls"}',
        title = 'list files',
        text = '{"command":"ls"}',
      },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - bash: ls (running)' })
  end)

  it('引数の要約から制御文字を除く', function()
    local args = '{"command":"ls\\u0007-la"}'
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'running', args = args, text = args },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - bash: ls -la (running)' })
  end)

  it('長い引数の要約を表示幅200で切り詰める', function()
    local saved = vim.o.ambiwidth
    local ok, err = pcall(function()
      for _, ambiwidth in ipairs({ 'single', 'double' }) do
        vim.o.ambiwidth = ambiwidth
        local args = '{"command":"' .. string.rep('あ', 300) .. '"}'
        local bufnr = rendered({
          { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'running', args = args, text = args },
        })
        local header = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
        local summary = header:match('^%s*%- bash: (.*) %(running%)$')
        check_true(summary ~= nil)
        check_true(summary:match('…$') ~= nil)
        check_true(vim.fn.strdisplaywidth(summary) <= 200)
      end
    end)
    vim.o.ambiwidth = saved
    if not ok then
      error(err, 2)
    end
  end)

  it('要約は200セルまで切り詰めず201セルから切り詰める', function()
    local function summary_of(command)
      local args = '{"command":"' .. command .. '"}'
      local bufnr = rendered({
        { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'running', args = args, text = args },
      })
      local header = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
      return header:match('^%s*%- bash: (.*) %(running%)$')
    end
    check_eq(summary_of(string.rep('x', 200)), string.rep('x', 200))
    local over = summary_of(string.rep('x', 201))
    check_true(over:match('…$') ~= nil)
    check_eq(vim.fn.strdisplaywidth(over), 200)
  end)

  it('apply_patchは複数の対象pathを並べる', function()
    local args =
      '{"input":"*** Begin Patch\\n*** Update File: a.lua\\n*** Add File: b.lua\\n*** Move to: c.lua\\n*** End Patch"}'
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'apply_patch', status = 'done', args = args, text = 'Done!' },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false), { ' - edit: a.lua, b.lua, c.lua (done)' })
  end)

  it('ユーザー行にだけサインを置く', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'e1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'e2', seq = 2, text = 'hello\nworld' },
      { kind = 'thinking', id = 'e3:thinking', seq = 3, text = 'why', streaming = false },
    })
    local placed = vim.fn.sign_getplaced(bufnr, { group = 'dsh_nvim_user' })[1]
    for _, sign in ipairs(placed.signs) do
      check_eq(sign.name, 'DshNvimUser')
    end
    check_eq(user_sign_lines(bufnr), { 2, 3 })
  end)

  it('toolとnoticeの行にはサインを置かない', function()
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'done', text = 'out' },
      { kind = 'notice', id = 'notify:1', seq = 5, level = 'warn', text = 'careful' },
    })
    check_eq(user_sign_lines(bufnr), {})
  end)

  it('別のバッファのサインを消さない', function()
    local first = rendered({
      { kind = 'user', id = 'e2', seq = 2, text = 'one' },
    })
    local second = rendered({
      { kind = 'user', id = 'e3', seq = 3, text = 'two' },
    })
    ui.render(first, {
      { kind = 'assistant', id = 'e1', seq = 1, text = 'a', streaming = false },
    })
    check_eq(user_sign_lines(first), {})
    check_eq(user_sign_lines(second), { 1 })
  end)

  it('再描画で前のユーザーサインを残さない', function()
    local bufnr = rendered({
      { kind = 'user', id = 'e2', seq = 2, text = 'hello' },
    })
    check_eq(user_sign_lines(bufnr), { 1 })
    ui.render(bufnr, {
      { kind = 'assistant', id = 'e1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'e3', seq = 3, text = 'next' },
    })
    check_eq(user_sign_lines(bufnr), { 2 })
  end)

  it('ユーザー行にだけユーザー用のハイライトを付ける', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'e1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'e2', seq = 2, text = 'hello\nworld' },
      { kind = 'thinking', id = 'e3:thinking', seq = 3, text = 'why', streaming = false },
      { kind = 'tool', id = 'tool:c1', seq = 4, name = 'bash', status = 'done', text = 'out' },
    })
    local marks = user_marks(bufnr)
    check_eq(mark_names(marks), { '2:DshNvimUserText', '3:DshNvimUserText' })
    local expected_priority = (vim.highlight and vim.highlight.priorities and vim.highlight.priorities.user) or 200
    for _, mark in ipairs(marks) do
      check_eq(mark.end_row, mark.line)
      check_eq(mark.end_col, 0)
      check_eq(mark.hl_eol, true)
      check_eq(mark.priority, expected_priority)
    end
  end)

  it('再描画で前のユーザー用ハイライトを残さない', function()
    local bufnr = rendered({
      { kind = 'user', id = 'e2', seq = 2, text = 'hello' },
    })
    check_eq(mark_names(user_marks(bufnr)), { '1:DshNvimUserText' })
    ui.render(bufnr, {
      { kind = 'assistant', id = 'e1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'e3', seq = 3, text = 'next' },
    })
    check_eq(mark_names(user_marks(bufnr)), { '2:DshNvimUserText' })
    ui.render(bufnr, {
      { kind = 'assistant', id = 'e1', seq = 1, text = 'a', streaming = false },
    })
    check_eq(user_marks(bufnr), {})
  end)

  it('別のバッファのユーザー用ハイライトを消さない', function()
    local first = rendered({
      { kind = 'user', id = 'e2', seq = 2, text = 'one' },
    })
    local second = rendered({
      { kind = 'user', id = 'e3', seq = 3, text = 'two' },
    })
    ui.render(first, {
      { kind = 'assistant', id = 'e1', seq = 1, text = 'a', streaming = false },
    })
    check_eq(user_marks(first), {})
    check_eq(mark_names(user_marks(second)), { '1:DshNvimUserText' })
  end)

  it('ユーザー用ハイライトをインラインコードと違う色に繋ぐ', function()
    local function hl(name)
      return vim.api.nvim_get_hl(0, { name = name, link = false })
    end
    local inline_code_fg = hl('@markup.raw').fg
    local sign_fg = hl('DshNvimUserSign').fg
    check_true(sign_fg ~= nil)
    if inline_code_fg ~= nil then
      check_true(sign_fg ~= inline_code_fg)
    end
    check_eq(hl('DshNvimUserText').fg, sign_fg)
    check_eq(hl('DshNvimUserText').bg, hl('DshNvimUserLine').bg)
    check_eq(vim.fn.synIDtrans(vim.fn.hlID('DshNvimUserLine')), vim.fn.hlID('CursorLine'))
  end)

  it('サインのハイライトをDshNvimUserSignにする', function()
    check_eq(vim.fn.sign_getdefined('DshNvimUser')[1].texthl, 'DshNvimUserSign')
  end)

  it('複数のユーザー発言と最終行までハイライトする', function()
    local bufnr = rendered({
      { kind = 'user', id = 'u1', seq = 1, text = 'one' },
      { kind = 'assistant', id = 'a1', seq = 2, text = 'two', streaming = false },
      { kind = 'user', id = 'u2', seq = 3, text = 'three\nfour' },
    })
    check_eq(mark_names(user_marks(bufnr)), {
      '1:DshNvimUserText',
      '3:DshNvimUserText',
      '4:DshNvimUserText',
    })
  end)

  it('空のユーザー発言も1行としてハイライトする', function()
    local bufnr = rendered({
      { kind = 'user', id = 'u1', seq = 1, text = '' },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { ' >' })
    check_eq(mark_names(user_marks(bufnr)), { '1:DshNvimUserText' })
  end)

  it('改行だけのユーザー発言も描いた行すべてをハイライトする', function()
    local bufnr = rendered({
      { kind = 'user', id = 'u1', seq = 1, text = '\n' },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { ' > ', ' > ' })
    check_eq(mark_names(user_marks(bufnr)), { '1:DshNvimUserText', '2:DshNvimUserText' })
  end)

  it('ユーザー発言の最初の行の上と最後の行の下に空行を入れる', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'u1', seq = 2, text = 'hello\nworld' },
      { kind = 'assistant', id = 'a2', seq = 3, text = 'b', streaming = false },
    })
    local marks = user_virt_marks(bufnr)
    check_eq(virt_names(marks), { '2:above', '3:below' })
    for _, mark in ipairs(marks) do
      check_eq(mark.count, 1)
      check_eq(mark.chunks, { { text = ' ', hl = 'Normal' } })
    end
  end)

  it('1行のユーザー発言は上下の両方に空行を入れる', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'u1', seq = 2, text = 'hello' },
      { kind = 'assistant', id = 'a2', seq = 3, text = 'b', streaming = false },
    })
    check_eq(virt_names(user_virt_marks(bufnr)), { '2:above', '2:below' })
  end)

  it('連続するユーザー発言は1つのまとまりにする', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'u1', seq = 2, text = 'one' },
      { kind = 'user', id = 'u2', seq = 3, text = 'two' },
      { kind = 'assistant', id = 'a2', seq = 4, text = 'b', streaming = false },
    })
    check_eq(virt_names(user_virt_marks(bufnr)), { '2:above', '3:below' })
  end)

  it('連続する複数行のユーザー発言では上下の空行を入れない', function()
    local bufnr = rendered({
      { kind = 'user', id = 'u1', seq = 1, text = 'one\ntwo' },
      { kind = 'user', id = 'u2', seq = 2, text = 'three' },
    })
    check_eq(vim.api.nvim_buf_line_count(bufnr), 3)
    check_eq(user_virt_marks(bufnr), {})
  end)

  it('ユーザー以外の行には空行を入れない', function()
    local bufnr = rendered({
      { kind = 'thinking', id = 't1', seq = 1, text = 'why', streaming = false },
      { kind = 'tool', id = 'tool:c1', seq = 2, name = 'bash', status = 'done', text = 'out' },
      { kind = 'notice', id = 'n1', seq = 3, level = 'warn', text = 'careful' },
      { kind = 'assistant', id = 'a1', seq = 4, text = 'done', streaming = false },
    })
    check_eq(user_virt_marks(bufnr), {})
  end)

  it('先頭行と最終行の外側には空行を入れない', function()
    local at_top = rendered({
      { kind = 'user', id = 'u1', seq = 1, text = 'one' },
      { kind = 'assistant', id = 'a1', seq = 2, text = 'two' },
    })
    check_eq(virt_names(user_virt_marks(at_top)), { '1:below' })
    local at_bottom = rendered({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'u2', seq = 2, text = 'two' },
    })
    check_eq(virt_names(user_virt_marks(at_bottom)), { '2:above' })
    local only = rendered({
      { kind = 'user', id = 'u3', seq = 1, text = 'solo' },
    })
    check_eq(user_virt_marks(only), {})
  end)

  it('再描画で前の空行を残さない', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'u1', seq = 2, text = 'hello' },
      { kind = 'assistant', id = 'a2', seq = 3, text = 'b', streaming = false },
    })
    check_eq(virt_names(user_virt_marks(bufnr)), { '2:above', '2:below' })
    ui.render(bufnr, {
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
    })
    check_eq(user_virt_marks(bufnr), {})
  end)

  it('別のバッファの空行を消さない', function()
    local first = rendered({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'u1', seq = 2, text = 'hello' },
      { kind = 'assistant', id = 'a2', seq = 3, text = 'b', streaming = false },
    })
    local second = rendered({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'u1', seq = 2, text = 'hello' },
      { kind = 'assistant', id = 'a2', seq = 3, text = 'b', streaming = false },
    })
    check_eq(virt_names(user_virt_marks(first)), { '2:above', '2:below' })
    ui.render(first, {
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
    })
    check_eq(user_virt_marks(first), {})
    check_eq(virt_names(user_virt_marks(second)), { '2:above', '2:below' })
  end)

  it('ユーザーサインの文字は幅1で表示する', function()
    local saved = vim.o.ambiwidth
    vim.o.ambiwidth = 'double'
    local ok, err = pcall(function()
      local text = vim.fn.sign_getdefined('DshNvimUser')[1].text
      check_eq(vim.fn.strdisplaywidth(text:match('^(%S+)')), 1)
    end)
    vim.o.ambiwidth = saved
    if not ok then
      error(err, 2)
    end
  end)

  it('長い履歴へ描き直しても畳みが閉じたままになる', function()
    local bufnr = ui.ensure_buffer({}, 's1')
    local winid = vim.api.nvim_open_win(bufnr, false, {
      relative = 'editor',
      width = 40,
      height = 10,
      row = 1,
      col = 1,
    })
    ui.render(bufnr, {
      { kind = 'tool', id = 'tool:c1', seq = 1, name = 'bash', status = 'done', text = 'a' },
    })
    ui.apply_folds(winid)
    local items = {}
    for index = 1, 20 do
      items[index] = {
        kind = 'tool',
        id = 'tool:c' .. index,
        seq = index,
        name = 'bash',
        status = 'done',
        text = 'out' .. index,
      }
    end
    ui.render(bufnr, items)
    local kinds = vim.b[bufnr].dsh_line_kinds
    local fold_heads = {}
    local unfolded = 0
    vim.api.nvim_win_call(winid, function()
      for lnum, kind in ipairs(kinds) do
        if kind == 'fold_head' then
          fold_heads[#fold_heads + 1] = lnum
          if vim.fn.foldlevel(lnum) == 0 then
            unfolded = unfolded + 1
          end
        end
      end
    end)
    check_true(#fold_heads > 0)
    check_eq(unfolded, 0)
    vim.api.nvim_win_call(winid, function()
      for _, lnum in ipairs(fold_heads) do
        check_eq(vim.fn.foldclosed(lnum), lnum)
      end
    end)
    vim.api.nvim_win_close(winid, true)
  end)
end)

describe('ui.render assistant time', function()
  local ended_at = os.time({ year = 2026, month = 3, day = 4, hour = 9, min = 5, sec = 0 }) * 1000

  local function is_clock_line(line)
    return line:match('^ %d%d:%d%d$') ~= nil
      or line:match('^ %d%d/%d%d %d%d:%d%d$') ~= nil
      or line:match('^ %d%d%d%d/%d%d/%d%d %d%d:%d%d$') ~= nil
  end

  it('assistantの後に終了時刻を別の行で描く', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'done', streaming = false, turnEndedAt = ended_at },
    })
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    check_eq(#lines, 2)
    check_eq(lines[1]:match('^%s*(.-)%s*$'), 'done')
    check_true(is_clock_line(lines[2]))
    check_eq(vim.b[bufnr].dsh_line_kinds, { 'other', 'other' })
  end)

  it('終了時刻の行をassistant時刻のハイライトでmarkする', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'done', streaming = false, turnEndedAt = ended_at },
    })
    local marks = transcript_marks(bufnr)
    check_eq(#marks, 1)
    check_eq(marks[1].group, 'DshNvimAssistantTime')
    local clock_line = vim.api.nvim_buf_get_lines(bufnr, 1, 2, false)[1]
    check_eq(marked_text(bufnr, marks[1]), clock_line:sub(2))
  end)

  it('turnEndedAtが無ければ時刻の行を足さない', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'done', streaming = false },
    })
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { ' done' })
    check_eq(transcript_marks(bufnr), {})
  end)
end)

describe('ui.render transcript marks', function()
  it('thinking見出しとstreamingの…に色を付ける', function()
    local bufnr = rendered({
      { kind = 'thinking', id = 't1', seq = 1, text = 'why', streaming = true },
    })
    local marks = transcript_marks(bufnr)
    check_eq(#marks, 3)
    check_eq(marks[1].group, 'DshNvimThinking')
    check_eq(marked_text(bufnr, marks[1]), 'thinking …')
    check_eq(marks[2].group, 'DshNvimStreaming')
    check_eq(marked_text(bufnr, marks[2]), '…')
    check_eq(marks[3].group, 'DshNvimStreaming')
    check_eq(marked_text(bufnr, marks[3]), '…')
  end)

  it('tool見出しと状態に色を付ける', function()
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:1', seq = 1, name = 'bash', status = 'done', text = 'out' },
      { kind = 'tool', id = 'tool:2', seq = 2, name = 'bash', status = 'running', text = 'out' },
      { kind = 'tool', id = 'tool:3', seq = 3, name = 'bash', status = 'error', text = 'out' },
    })
    local marks = transcript_marks(bufnr)
    local groups = {}
    local statuses = {}
    for _, mark in ipairs(marks) do
      groups[#groups + 1] = mark.group
      if mark.group:find('Tool', 1, true) ~= nil and mark.group ~= 'DshNvimToolHeader' then
        statuses[#statuses + 1] = marked_text(bufnr, mark)
      end
    end
    check_eq(groups, {
      'DshNvimToolHeader',
      'DshNvimToolDone',
      'DshNvimToolHeader',
      'DshNvimToolRunning',
      'DshNvimToolHeader',
      'DshNvimToolError',
    })
    check_eq(statuses, { '(done)', '(running)', '(error)' })
  end)

  it('noticeのレベルに色を付ける', function()
    local bufnr = rendered({
      { kind = 'notice', id = 'n1', seq = 1, level = 'info', text = 'info text' },
      { kind = 'notice', id = 'n2', seq = 2, level = 'warn', text = 'warn text' },
      { kind = 'notice', id = 'n3', seq = 3, level = 'error', text = 'error text' },
    })
    local marks = transcript_marks(bufnr)
    check_eq(#marks, 3)
    check_eq(marks[1].group, 'DshNvimNoticeInfo')
    check_eq(marks[2].group, 'DshNvimNoticeWarn')
    check_eq(marks[3].group, 'DshNvimNoticeError')
    check_eq(marked_text(bufnr, marks[1]), '! [info]')
    check_eq(marked_text(bufnr, marks[2]), '! [warn]')
    check_eq(marked_text(bufnr, marks[3]), '! [error]')
  end)

  it('assistantのstreamingの…に色を付ける', function()
    local bufnr = rendered({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'half', streaming = true },
    })
    local marks = transcript_marks(bufnr)
    check_eq(#marks, 1)
    check_eq(marks[1].group, 'DshNvimStreaming')
    check_eq(marked_text(bufnr, marks[1]), '…')
  end)

  it('日本語の行でもバイト位置でextmarkを置く', function()
    local bufnr = rendered({
      {
        kind = 'tool',
        id = 'tool:1',
        seq = 1,
        name = 'bash',
        status = 'done',
        args = '{"command":"日本語のコマンド"}',
        text = '',
      },
      { kind = 'notice', id = 'n1', seq = 2, level = 'warn', text = '注意' },
    })
    local marks = transcript_marks(bufnr)
    check_eq(marks[1].group, 'DshNvimToolHeader')
    check_eq(marks[1].start, 1)
    check_eq(marked_text(bufnr, marks[1]), '- bash: 日本語のコマンド (done)')
    check_eq(marks[2].group, 'DshNvimToolDone')
    check_eq(marked_text(bufnr, marks[2]), '(done)')
    check_eq(marks[3].group, 'DshNvimNoticeWarn')
    check_eq(marked_text(bufnr, marks[3]), '! [warn]')
  end)

  it('ユーザー行のextmarkとは別のnamespaceに置く', function()
    local bufnr = rendered({
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
      { kind = 'tool', id = 'tool:1', seq = 2, name = 'bash', status = 'done', text = 'out' },
    })
    check_eq(mark_names(user_marks(bufnr)), { '1:DshNvimUserText' })
    for _, mark in ipairs(transcript_marks(bufnr)) do
      check_true(mark.group ~= 'DshNvimUserText')
    end
  end)

  it('再描画で前の装飾を残さない', function()
    local bufnr = rendered({
      { kind = 'tool', id = 'tool:1', seq = 1, name = 'bash', status = 'done', text = 'out' },
    })
    check_true(#transcript_marks(bufnr) > 0)
    ui.render(bufnr, {
      { kind = 'assistant', id = 'a1', seq = 1, text = 'plain', streaming = false },
    })
    check_eq(transcript_marks(bufnr), {})
  end)
end)

describe('ui.render alignment', function()
  local function rendered_in_window(items, width)
    local bufnr = ui.ensure_buffer({}, 's1')
    local winid = vim.api.nvim_open_win(bufnr, false, {
      relative = 'editor',
      width = width,
      height = 10,
      row = 1,
      col = 1,
    })
    vim.api.nvim_set_option_value('signcolumn', 'yes:1', { win = winid })
    ui.render(bufnr, items)
    return bufnr, winid, vim.api.nvim_win_get_width(winid) - vim.fn.getwininfo(winid)[1].textoff
  end

  local function line_padding(bufnr, lnum)
    local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1]
    return #line:match('^ *')
  end

  local function trailing_padding(bufnr, lnum)
    local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1]
    return #line:match(' *$')
  end

  local function text_offset(winid)
    return vim.fn.getwininfo(winid)[1].textoff
  end

  it('通常行は左右に同じ幅の余白を持つ', function()
    local bufnr, winid = rendered_in_window({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'hello', streaming = false },
    }, 40)
    check_eq(line_padding(bufnr, 1), 1)
    check_eq(trailing_padding(bufnr, 1), text_offset(winid) + 1)
    vim.api.nvim_win_close(winid, true)
  end)

  it('右寄せのユーザー行も右端に同じ幅の余白を残す', function()
    local bufnr, winid, available = rendered_in_window({
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
    }, 40)
    local line = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
    check_eq(trailing_padding(bufnr, 1), text_offset(winid) + 1)
    check_eq(vim.fn.strdisplaywidth(line), available)
    vim.api.nvim_win_close(winid, true)
  end)

  it('日本語の行も左右に同じ幅の余白を取る', function()
    local bufnr, winid = rendered_in_window({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'こんにちは', streaming = false },
    }, 40)
    check_eq(line_padding(bufnr, 1), 1)
    check_eq(trailing_padding(bufnr, 1), text_offset(winid) + 1)
    vim.api.nvim_win_close(winid, true)
  end)

  it('窓幅いっぱいの行には右余白を足さない', function()
    local _, width_win, available = rendered_in_window({}, 40)
    vim.api.nvim_win_close(width_win, true)
    local bufnr, winid = rendered_in_window({
      { kind = 'assistant', id = 'a1', seq = 1, text = string.rep('x', available - 1), streaming = false },
    }, 40)
    check_eq(line_padding(bufnr, 1), 1)
    check_eq(vim.fn.strdisplaywidth(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]), available)
    check_eq(trailing_padding(bufnr, 1), 0)
    vim.api.nvim_win_close(winid, true)
  end)

  it('窓幅に合わせてユーザー行だけを右寄せする', function()
    local bufnr, winid, available = rendered_in_window({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'u1', seq = 2, text = 'hello' },
    }, 40)
    check_eq(line_padding(bufnr, 1), 1)
    check_eq(line_padding(bufnr, 2), available - text_offset(winid) - 1 - vim.fn.strdisplaywidth('> hello'))
    vim.api.nvim_win_close(winid, true)
  end)

  it('複数行のユーザー発言は最長行に合わせる', function()
    local bufnr, winid, available = rendered_in_window({
      { kind = 'user', id = 'u1', seq = 1, text = 'hi\nlonger line' },
    }, 40)
    local expected = available - text_offset(winid) - 1 - vim.fn.strdisplaywidth('> longer line')
    check_eq(line_padding(bufnr, 1), expected)
    check_eq(line_padding(bufnr, 2), expected)
    vim.api.nvim_win_close(winid, true)
  end)

  it('窓幅に収まらない行は余白を入れない', function()
    local bufnr, winid = rendered_in_window({
      { kind = 'user', id = 'u1', seq = 1, text = string.rep('x', 60) },
    }, 20)
    check_eq(line_padding(bufnr, 1), 0)
    vim.api.nvim_win_close(winid, true)
  end)

  it('表示中の窓が無いときは先頭に1つだけ空ける', function()
    local bufnr = rendered({
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
    })
    check_eq(line_padding(bufnr, 1), 1)
  end)

  it('窓幅を変えてrerenderすると右寄せし直してビューを保つ', function()
    local bufnr, winid = rendered_in_window({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
      { kind = 'user', id = 'u1', seq = 2, text = 'hello' },
    }, 40)
    local before = line_padding(bufnr, 2)
    vim.api.nvim_win_set_cursor(winid, { 2, 3 })
    vim.api.nvim_win_set_width(winid, 60)
    local available = vim.api.nvim_win_get_width(winid) - vim.fn.getwininfo(winid)[1].textoff
    ui.rerender(bufnr)
    check_true(line_padding(bufnr, 2) ~= before)
    check_eq(line_padding(bufnr, 2), available - text_offset(winid) - 1 - vim.fn.strdisplaywidth('> hello'))
    check_eq(vim.api.nvim_win_get_cursor(winid), { 2, 3 })
    vim.api.nvim_win_close(winid, true)
  end)

  it('複数のユーザー発言をそれぞれ右寄せする', function()
    local bufnr, winid, available = rendered_in_window({
      { kind = 'user', id = 'u1', seq = 1, text = 'short' },
      { kind = 'assistant', id = 'a1', seq = 2, text = 'a', streaming = false },
      { kind = 'user', id = 'u2', seq = 3, text = 'a much longer message' },
    }, 40)
    check_eq(line_padding(bufnr, 1), available - text_offset(winid) - 1 - vim.fn.strdisplaywidth('> short'))
    check_eq(line_padding(bufnr, 2), 1)
    check_eq(
      line_padding(bufnr, 3),
      available - text_offset(winid) - 1 - vim.fn.strdisplaywidth('> a much longer message')
    )
    vim.api.nvim_win_close(winid, true)
  end)

  it('ユーザー行が無ければすべて1つだけ空ける', function()
    local bufnr, winid = rendered_in_window({
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
      { kind = 'notice', id = 'n1', seq = 2, level = 'info', text = 'note' },
    }, 40)
    check_eq(line_padding(bufnr, 1), 1)
    check_eq(line_padding(bufnr, 2), 1)
    vim.api.nvim_win_close(winid, true)
  end)

  it('空の履歴でも描画できる', function()
    local bufnr, winid = rendered_in_window({}, 40)
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '' })
    local ok = pcall(ui.rerender, bufnr)
    check_true(ok)
    vim.api.nvim_win_close(winid, true)
  end)

  it('numberやfoldcolumnの分だけ右寄せの基準を狭める', function()
    local bufnr, winid = rendered_in_window({
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
    }, 40)
    local before = line_padding(bufnr, 1)
    vim.api.nvim_set_option_value('number', true, { win = winid })
    vim.api.nvim_set_option_value('foldcolumn', '2', { win = winid })
    ui.rerender(bufnr)
    local available = vim.api.nvim_win_get_width(winid) - vim.fn.getwininfo(winid)[1].textoff
    check_true(line_padding(bufnr, 1) < before)
    check_eq(line_padding(bufnr, 1), available - text_offset(winid) - 1 - vim.fn.strdisplaywidth('> hello'))
    vim.api.nvim_win_close(winid, true)
  end)

  it('窓の無いバッファでもrerenderできる', function()
    local bufnr = rendered({
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
    })
    local ok = pcall(ui.rerender, bufnr)
    check_true(ok)
    check_eq(line_padding(bufnr, 1), 1)
  end)

  it('2回目のrenderの内容でrerenderする', function()
    local bufnr = rendered({
      { kind = 'user', id = 'u1', seq = 1, text = 'first' },
    })
    ui.render(bufnr, {
      { kind = 'user', id = 'u2', seq = 2, text = 'second' },
    })
    ui.rerender(bufnr)
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { ' > second' })
  end)

  it('rerenderはカーソルとtoplineを復元する', function()
    local items = {}
    for index = 1, 12 do
      items[index] = { kind = 'assistant', id = 'a' .. index, seq = index, text = 'line ' .. index, streaming = false }
    end
    local bufnr, winid = rendered_in_window(items, 40)
    vim.api.nvim_win_set_cursor(winid, { 8, 0 })
    vim.api.nvim_win_call(winid, function()
      vim.cmd('normal! zt')
    end)
    local topline = vim.api.nvim_win_call(winid, function()
      return vim.fn.winsaveview().topline
    end)
    vim.api.nvim_win_set_width(winid, 60)
    ui.rerender(bufnr)
    check_eq(vim.api.nvim_win_get_cursor(winid), { 8, 0 })
    check_eq(
      vim.api.nvim_win_call(winid, function()
        return vim.fn.winsaveview().topline
      end),
      topline
    )
    vim.api.nvim_win_close(winid, true)
  end)

  it('forget_bufferの後はバッファを破棄してrerenderで戻さない', function()
    local buffers = {}
    local bufnr = ui.ensure_buffer(buffers, 's1')
    ui.render(bufnr, {
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
    })
    ui.forget_buffer(buffers, 's1')
    check_eq(vim.api.nvim_buf_is_valid(bufnr), false)
    local ok = pcall(ui.rerender, bufnr)
    check_true(ok)
    check_eq(buffers.s1, nil)
  end)
end)

describe('ui.render_from', function()
  local function open(items)
    local bufnr = ui.ensure_buffer({}, 's1')
    local winid = vim.api.nvim_open_win(bufnr, false, {
      relative = 'editor',
      width = 40,
      height = 12,
      row = 1,
      col = 1,
    })
    vim.api.nvim_set_option_value('signcolumn', 'yes:1', { win = winid })
    ui.render(bufnr, items)
    return bufnr, winid
  end

  local function snapshot(bufnr)
    return {
      lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false),
      user_marks = user_marks(bufnr),
      user_virt = user_virt_marks(bufnr),
      transcript = transcript_marks(bufnr),
      signs = user_sign_lines(bufnr),
    }
  end

  local function check_matches_full_render(bufnr, items)
    local reference, winid = open(items)
    check_eq(snapshot(bufnr), snapshot(reference))
    vim.api.nvim_win_close(winid, true)
  end

  it('連続するpatchの後も全描画と一致する', function()
    local items = {
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
      { kind = 'assistant', id = 'a1', seq = 2, text = 'first', streaming = true },
      { kind = 'thinking', id = 't1', seq = 3, text = 'think', streaming = true },
    }
    local bufnr, winid = open(items)
    local steps = {
      {
        from = 2,
        run = function()
          items[2] = { kind = 'assistant', id = 'a1', seq = 2, text = 'first more', streaming = true }
        end,
      },
      {
        from = 3,
        run = function()
          items[3] = { kind = 'thinking', id = 't1', seq = 3, text = 'think\ndeeper', streaming = false }
        end,
      },
      {
        from = 4,
        run = function()
          items[4] = {
            kind = 'tool',
            id = 'tool:1',
            seq = 4,
            name = 'bash',
            status = 'running',
            args = '{"cmd":"ls"}',
            text = '{"cmd":"ls"}',
          }
        end,
      },
      {
        from = 4,
        run = function()
          items[4] = {
            kind = 'tool',
            id = 'tool:1',
            seq = 4,
            name = 'bash',
            status = 'done',
            args = '{"cmd":"ls"}',
            text = string.rep('line\n', 39) .. 'tail',
          }
        end,
      },
      {
        from = 5,
        run = function()
          items[5] = { kind = 'user', id = 'u2', seq = 5, text = '次の質問' }
        end,
      },
      {
        from = 6,
        run = function()
          items[6] = { kind = 'assistant', id = 'a2', seq = 6, text = '答え', streaming = false }
          items[7] = { kind = 'agent', id = 'g1', seq = 7, text = 'relayed message' }
        end,
      },
      {
        from = 2,
        run = function()
          items[2] = { kind = 'user', id = 'u2b', seq = 2, text = '連続ユーザー' }
        end,
      },
      {
        from = 3,
        run = function()
          for index = #items, 4, -1 do
            items[index] = nil
          end
          items[3] = { kind = 'notice', id = 'n1', seq = 3, level = 'info', text = 'short' }
        end,
      },
    }
    for _, step in ipairs(steps) do
      step.run()
      ui.render_from(bufnr, items, step.from)
      check_matches_full_render(bufnr, items)
    end
    vim.api.nvim_win_close(winid, true)
  end)

  it('キャッシュが無いときは全描画へ落とす', function()
    local bufnr = ui.ensure_buffer({}, 's1')
    ui.render_from(bufnr, { { kind = 'user', id = 'u1', seq = 1, text = 'hello' } }, 3)
    check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { ' > hello' })
  end)

  it('未知kindを挟んでも全描画と一致する', function()
    local items = {
      { kind = 'assistant', id = 'a1', seq = 1, text = 'one', streaming = false },
      { kind = 'mystery', id = 'x1', seq = 2, text = 'unknown' },
      { kind = 'assistant', id = 'a2', seq = 3, text = 'two', streaming = false },
    }
    local bufnr, winid = open(items)
    items[3] = { kind = 'assistant', id = 'a2', seq = 3, text = 'two more', streaming = false }
    ui.render_from(bufnr, items, 3)
    check_matches_full_render(bufnr, items)
    vim.api.nvim_win_close(winid, true)
  end)

  it('0行のitemを挟むuserブロックも巻き戻す', function()
    ui.configure({
      renderers = {
        assistant = function() end,
      },
    })
    local ok, err = pcall(function()
      local items = {
        { kind = 'user', id = 'u1', seq = 1, text = 'aa' },
        { kind = 'assistant', id = 'a1', seq = 2, text = 'hidden', streaming = false },
        { kind = 'user', id = 'u2', seq = 3, text = 'bb' },
      }
      local bufnr, winid = open(items)
      items[3] = { kind = 'user', id = 'u2', seq = 3, text = 'bbbb' }
      ui.render_from(bufnr, items, 3)
      check_matches_full_render(bufnr, items)
      vim.api.nvim_win_close(winid, true)
    end)
    ui.reset()
    if not ok then
      error(err)
    end
  end)

  it('変更行以降だけを書き換える', function()
    local items = {
      { kind = 'assistant', id = 'a1', seq = 1, text = 'one', streaming = false },
      { kind = 'assistant', id = 'a2', seq = 2, text = 'two', streaming = false },
    }
    local bufnr, winid = open(items)
    local starts = {}
    local original = vim.api.nvim_buf_set_lines
    vim.api.nvim_buf_set_lines = function(buf, start, finish, strict, lines)
      starts[#starts + 1] = start
      return original(buf, start, finish, strict, lines)
    end
    items[2] = { kind = 'assistant', id = 'a2', seq = 2, text = 'two more', streaming = false }
    local ok, err = pcall(ui.render_from, bufnr, items, 2)
    vim.api.nvim_buf_set_lines = original
    if not ok then
      error(err)
    end
    check_eq(starts, { 1 })
    check_matches_full_render(bufnr, items)
    vim.api.nvim_win_close(winid, true)
  end)

  it('ユーザー行直後のstreaming更新で先頭0から全置換しない', function()
    local items = {
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
      { kind = 'assistant', id = 'a1', seq = 2, text = 'first', streaming = true },
    }
    local bufnr, winid = open(items)
    local calls = {}
    local original = vim.api.nvim_buf_set_lines
    vim.api.nvim_buf_set_lines = function(buf, start, finish, strict, lines)
      calls[#calls + 1] = { start = start, finish = finish }
      return original(buf, start, finish, strict, lines)
    end
    local text = 'first'
    local ok, err
    for _ = 1, 5 do
      text = text .. ' more'
      items[2] = { kind = 'assistant', id = 'a1', seq = 2, text = text, streaming = true }
      ok, err = pcall(ui.render_from, bufnr, items, 2)
      if not ok then
        break
      end
    end
    vim.api.nvim_buf_set_lines = original
    if not ok then
      error(err)
    end
    check_eq(#calls, 5)
    for _, call in ipairs(calls) do
      check_true(call.start > 0)
      check_eq(call.finish, -1)
    end
    check_matches_full_render(bufnr, items)
    vim.api.nvim_win_close(winid, true)
  end)

  it('末尾のアイテムを切り詰めても全描画と一致する', function()
    local items = {
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
      { kind = 'assistant', id = 'a1', seq = 2, text = 'first', streaming = false },
    }
    local bufnr, winid = open(items)
    items[2] = nil
    ui.render_from(bufnr, items, 2)
    check_matches_full_render(bufnr, items)
    vim.api.nvim_win_close(winid, true)
  end)

  it('state.apply_itemsのfirstでrender_fromへ繋ぐ', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', {
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
      { kind = 'assistant', id = 'a1', seq = 2, text = 'first', streaming = true },
    }, 1, { status = 'busy', has_more = false, revision = 1 })
    local bufnr, winid = open(mirror.open.items)
    local changes = {
      {
        kind = 'patch',
        from = 1,
        items = { { kind = 'assistant', id = 'a1', seq = 2, text = 'first more', streaming = true } },
      },
      { kind = 'append', items = { { kind = 'user', id = 'u2', seq = 3, text = 'next' } } },
      {
        kind = 'patch',
        from = 0,
        items = { { kind = 'notice', id = 'n1', seq = 0, level = 'info', text = 'compacted' } },
      },
    }
    for index, change in ipairs(changes) do
      local changed, first = mirror_state.apply_items(mirror, 's1', index + 1, change)
      check_eq(changed, true)
      ui.render_from(bufnr, mirror.open.items, first)
      check_matches_full_render(bufnr, mirror.open.items)
    end
    vim.api.nvim_win_close(winid, true)
  end)

  it('先頭の変更は全描画へ落とす', function()
    local items = {
      { kind = 'assistant', id = 'a1', seq = 1, text = 'a', streaming = false },
      { kind = 'assistant', id = 'a2', seq = 2, text = 'b', streaming = false },
    }
    local bufnr, winid = open(items)
    items[1] = { kind = 'assistant', id = 'a1', seq = 1, text = 'changed', streaming = false }
    ui.render_from(bufnr, items, 1)
    check_matches_full_render(bufnr, items)
    vim.api.nvim_win_close(winid, true)
  end)
end)

describe('ui.ensure_buffer', function()
  it('履歴バッファをmarkdownで作りTreesitterハイライトを有効にする', function()
    local bufnr = ui.ensure_buffer({}, 's1')
    check_eq(vim.api.nvim_get_option_value('filetype', { buf = bufnr }), 'markdown')
    check_true(vim.treesitter.highlighter.active[bufnr] ~= nil)
  end)

  it('undo履歴を残さない設定で履歴バッファを作る', function()
    local bufnr = ui.ensure_buffer({}, 's1')
    check_eq(vim.api.nvim_get_option_value('undolevels', { buf = bufnr }), -1)
    check_eq(vim.api.nvim_get_option_value('undofile', { buf = bufnr }), false)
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

describe('ui.forget_buffer', function()
  it('バッファを破棄して登録を片付ける', function()
    local buffers = {}
    local bufnr = ui.ensure_buffer(buffers, 's1')
    ui.render(bufnr, {
      { kind = 'user', id = 'e2', seq = 2, text = 'hello' },
    })
    check_eq(user_sign_lines(bufnr), { 1 })
    check_eq(mark_names(user_marks(bufnr)), { '1:DshNvimUserText' })
    ui.forget_buffer(buffers, 's1')
    check_eq(vim.api.nvim_buf_is_valid(bufnr), false)
    check_eq(buffers.s1, nil)
  end)

  it('表示中のバッファを破棄しても窓を保つ', function()
    local buffers = {}
    local bufnr = ui.ensure_buffer(buffers, 's1')
    ui.render(bufnr, {
      { kind = 'user', id = 'e2', seq = 2, text = 'hello' },
    })
    local winid = vim.api.nvim_open_win(bufnr, false, {
      relative = 'editor',
      width = 40,
      height = 10,
      row = 1,
      col = 1,
    })
    ui.forget_buffer(buffers, 's1')
    check_eq(vim.api.nvim_buf_is_valid(bufnr), false)
    check_true(vim.api.nvim_win_is_valid(winid))
    check_true(vim.api.nvim_win_get_buf(winid) ~= bufnr)
    vim.api.nvim_win_close(winid, true)
  end)
end)

describe('place_user_signs', function()
  local function open(items)
    local bufnr = ui.ensure_buffer({}, 's1')
    local winid = vim.api.nvim_open_win(bufnr, false, {
      relative = 'editor',
      width = 40,
      height = 12,
      row = 1,
      col = 1,
    })
    vim.api.nvim_set_option_value('signcolumn', 'yes:1', { win = winid })
    ui.render(bufnr, items)
    return bufnr, winid
  end

  local function sign_calls(fn)
    local unplaced = 0
    local placed = 0
    local saved_unplace = vim.fn.sign_unplace
    local saved_placelist = vim.fn.sign_placelist
    vim.fn.sign_unplace = function(group, opts)
      if group == 'dsh_nvim_user' then
        unplaced = unplaced + 1
      end
      return saved_unplace(group, opts)
    end
    vim.fn.sign_placelist = function(signs)
      placed = placed + 1
      return saved_placelist(signs)
    end
    local ok, err = pcall(fn)
    vim.fn.sign_unplace = saved_unplace
    vim.fn.sign_placelist = saved_placelist
    if not ok then
      error(err)
    end
    return unplaced, placed
  end

  it('ユーザー行が変わらなければサインを再配置しない', function()
    local items = {
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
      { kind = 'assistant', id = 'a1', seq = 2, text = 'first', streaming = true },
    }
    local bufnr, winid = open(items)
    local text = 'first'
    local unplaced, placed = sign_calls(function()
      for _ = 1, 5 do
        text = text .. ' more'
        items[2] = { kind = 'assistant', id = 'a1', seq = 2, text = text, streaming = true }
        ui.render_from(bufnr, items, 2)
      end
    end)
    check_eq(unplaced, 0)
    check_eq(placed, 0)
    check_eq(user_sign_lines(bufnr), { 1 })
    vim.api.nvim_win_close(winid, true)
  end)

  it('ユーザー行が増えるとサインを置き直す', function()
    local items = {
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
      { kind = 'assistant', id = 'a1', seq = 2, text = 'first', streaming = false },
    }
    local bufnr, winid = open(items)
    local unplaced, placed = sign_calls(function()
      items[3] = { kind = 'user', id = 'u2', seq = 3, text = 'next' }
      ui.render_from(bufnr, items, 3)
    end)
    check_eq(unplaced, 1)
    check_eq(placed, 1)
    check_eq(user_sign_lines(bufnr), { 1, 3 })
    vim.api.nvim_win_close(winid, true)
  end)

  it('全描画で行が置き換わってもサインを置き直す', function()
    local items = {
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
      { kind = 'assistant', id = 'a1', seq = 2, text = 'first', streaming = false },
    }
    local bufnr, winid = open(items)
    local unplaced, placed = sign_calls(function()
      ui.render(bufnr, items)
    end)
    check_eq(unplaced, 1)
    check_eq(placed, 1)
    check_eq(user_sign_lines(bufnr), { 1 })
    vim.api.nvim_win_close(winid, true)
  end)

  it('サインの配置状態をバッファ変数に二重保持しない', function()
    local items = {
      { kind = 'user', id = 'u1', seq = 1, text = 'hello' },
      { kind = 'assistant', id = 'a1', seq = 2, text = 'first', streaming = true },
    }
    local bufnr, winid = open(items)
    check_eq(vim.b[bufnr].dsh_user_sign_lines, nil)
    items[2] = { kind = 'assistant', id = 'a1', seq = 2, text = 'first more', streaming = true }
    ui.render_from(bufnr, items, 2)
    check_eq(vim.b[bufnr].dsh_user_sign_lines, nil)
    check_eq(user_sign_lines(bufnr), { 1 })
    vim.api.nvim_win_close(winid, true)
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
    check_eq(ui.fold_text(1), ' thinking')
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
    check_eq(ui.fold_text(1), ' thinking')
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
    check_true(contains(lines, 'パネル h/l'))
    check_eq(ui.key_lines(''), lines)
  end)

  it('部分一致で絞り込む', function()
    local lines = ui.key_lines('パネル')
    check_eq(#lines, 10)
    for _, line in ipairs(lines) do
      check_true(line:find('パネル', 1, true) ~= nil)
    end
    local commands = ui.key_lines(':Dsh')
    check_eq(#commands, 21)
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
    check_true(winid ~= -1)
    local config = vim.api.nvim_win_get_config(winid)
    check_eq(config.relative, 'editor')
    check_eq(config.border[1], '╭')
    check_eq(config.title, { { ' DSH Keys ' } })
    check_true(config.footer ~= nil)
    check_true(config.height <= math.floor(vim.o.lines * 0.8))
    vim.api.nvim_win_close(winid, true)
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

  it('状態アイコンと作業場所をformat_itemで渡す', function()
    local saved = ui.select
    local seen = nil
    ui.select = function(items, opts)
      seen = { items = items, opts = opts }
    end
    local ok, err = pcall(function()
      ui.show_sessions({
        { id = 's1', title = 'T', status = 'busy', cwd = '/p' },
        { id = 's2', title = 'U', status = 'idle' },
        { id = 's3', title = 'V', status = 'idle', pending_icon = '?' },
        { id = 's4', title = 'W', status = 'idle', pending_icon = '!' },
        { id = 's5', title = 'X', status = 'idle', unread = true },
      }, function() end)
    end)
    ui.select = saved
    if not ok then
      error(err, 2)
    end
    check_true(seen ~= nil)
    check_eq(seen.opts.format_item(seen.items[1]), '⠋ T /p')
    check_eq(seen.opts.format_item(seen.items[2]), '○ U')
    check_eq(seen.opts.format_item(seen.items[3]), '? V')
    check_eq(seen.opts.format_item(seen.items[4]), '! W')
    check_eq(seen.opts.format_item(seen.items[5]), '● X')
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
