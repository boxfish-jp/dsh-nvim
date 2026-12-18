local ui = {}

local kinds_cache = {}

ui.tool_text_lines = 30

local function split_text(text)
  local lines = {}
  for line in (text .. '\n'):gmatch('([^\n]*)\n') do
    lines[#lines + 1] = line
  end
  return lines
end

local function push_line(lines, kinds, text, kind)
  lines[#lines + 1] = text
  kinds[#kinds + 1] = kind
end

local function push_user(lines, kinds, item)
  local body = split_text(item.text)
  if #body == 0 then
    push_line(lines, kinds, '>', 'other')
    return
  end
  for _, line in ipairs(body) do
    push_line(lines, kinds, '> ' .. line, 'other')
  end
end

local function push_assistant(lines, kinds, item)
  local body = split_text(item.text)
  if #body == 0 then
    body = { '' }
  end
  if item.streaming then
    body[#body] = body[#body] .. ' …'
  end
  for _, line in ipairs(body) do
    push_line(lines, kinds, line, 'other')
  end
end

local function push_thinking(lines, kinds, item)
  push_line(lines, kinds, item.streaming and 'thinking …' or 'thinking', 'fold_head')
  local body = split_text(item.text)
  if item.streaming then
    body[#body] = body[#body] .. ' …'
  end
  for _, line in ipairs(body) do
    push_line(lines, kinds, line, 'fold_body')
  end
end

local function push_tool(lines, kinds, item)
  local name = item.name
  if type(item.title) == 'string' and item.title:find('%S') ~= nil then
    name = item.title
  end
  push_line(lines, kinds, '- tool ' .. name .. ' (' .. item.status .. ')', 'fold_head')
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
    push_line(lines, kinds, '  ' .. line, 'fold_body')
  end
end

local function push_notice(lines, kinds, item)
  for _, line in ipairs(split_text(item.text)) do
    push_line(lines, kinds, '! [' .. item.level .. '] ' .. line, 'other')
  end
end

local pushers = {
  user = push_user,
  assistant = push_assistant,
  thinking = push_thinking,
  tool = push_tool,
  notice = push_notice,
}

function ui.render(bufnr, items)
  local lines = {}
  local kinds = {}
  local idmap = {}
  for _, item in ipairs(items) do
    local push = pushers[item.kind]
    if push ~= nil then
      idmap[item.id] = #lines + 1
      push(lines, kinds, item)
    end
  end
  vim.api.nvim_set_option_value('modifiable', true, { buf = bufnr })
  local ok, err = pcall(vim.api.nvim_buf_set_lines, bufnr, 0, -1, false, lines)
  vim.api.nvim_set_option_value('modifiable', false, { buf = bufnr })
  if not ok then
    error(err, 2)
  end
  vim.b[bufnr].dsh_line_kinds = kinds
  kinds_cache[bufnr] = kinds
  return idmap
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
  bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('swapfile', false, { buf = bufnr })
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = bufnr })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = bufnr })
  vim.api.nvim_set_option_value('filetype', 'markdown', { buf = bufnr })
  ui.enable_highlight(bufnr)
  buffers[session_id] = bufnr
  return bufnr
end

function ui.forget_buffer(buffers, session_id)
  local bufnr = buffers[session_id]
  if bufnr ~= nil then
    kinds_cache[bufnr] = nil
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
  '<C-c> — 生成を取り消す（履歴・入力）',
  'ダブルEsc — 生成を取り消す（500ms以内、履歴・入力、パネル表示中を除く）',
  '履歴 <CR> — 折りたたみを開閉する',
  'パネル j/k — 選択を移動する',
  'パネル <CR> — 決定する',
  'パネル <Esc> — 後回しにする',
  'neo-tree a — 選んだ作業場所で空のセッションを作って開く',
  '※ <leader>e / <leader>c 等は nix run .#full の設定です',
}

function ui.key_lines(filter)
  local lines = {}
  for _, line in ipairs(KEY_LINES) do
    if filter == nil or filter == '' or line:find(filter, 1, true) ~= nil then
      lines[#lines + 1] = line
    end
  end
  return lines
end

function ui.show_keys(filter)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = bufnr })
  vim.api.nvim_set_option_value('bufhidden', 'wipe', { buf = bufnr })
  vim.api.nvim_set_option_value('swapfile', false, { buf = bufnr })
  pcall(vim.api.nvim_buf_set_name, bufnr, 'dsh-nvim-keys')
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, ui.key_lines(filter))
  vim.api.nvim_set_option_value('modifiable', false, { buf = bufnr })
  vim.cmd('split')
  vim.api.nvim_win_set_buf(vim.api.nvim_get_current_win(), bufnr)
  return bufnr
end

function ui.show_sessions(sessions, callback)
  if #sessions == 0 then
    ui.show_error('セッションがありません')
    callback(nil)
    return
  end
  vim.ui.select(sessions, {
    prompt = 'dsh session:',
    format_item = ui.session_label,
  }, function(choice)
    callback(choice)
  end)
end

function ui.prompt_input(callback)
  vim.ui.input({ prompt = 'dsh> ' }, function(text)
    callback(text)
  end)
end

function ui.search_input(callback)
  vim.ui.input({ prompt = 'dsh search> ' }, function(text)
    callback(text)
  end)
end

function ui.title_input(callback)
  vim.ui.input({ prompt = 'dsh title> ' }, function(text)
    callback(text)
  end)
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
  vim.notify(notification_text(text, 'エラーが発生しました'), vim.log.levels.ERROR)
end

function ui.show_warn(text)
  vim.notify('dsh-nvim: ' .. text, vim.log.levels.WARN)
end

function ui.show_info(text)
  vim.notify(notification_text(text, '処理が完了しました'), vim.log.levels.INFO)
end

return ui
