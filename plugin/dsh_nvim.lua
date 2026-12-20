if vim.g.loaded_dsh_nvim ~= nil then
  return
end
vim.g.loaded_dsh_nvim = true

local function init()
  return require('dsh_nvim')
end

vim.api.nvim_create_user_command('DshConnect', function(options)
  init().connect(options.args)
end, { nargs = '?', desc = 'トークン付き URL に接続する' })

vim.api.nvim_create_user_command('DshList', function()
  init().list()
end, { nargs = 0, desc = 'セッション一覧を選んで開く' })

vim.api.nvim_create_user_command('DshRefresh', function()
  init().refresh()
end, { nargs = 0, desc = 'セッション一覧を更新して選び開く' })

vim.api.nvim_create_user_command('DshNew', function(options)
  init().new_session(options.args)
end, { nargs = '?', desc = '新規セッションを作って開く（[path]で作業場所を指定）' })

vim.api.nvim_create_user_command('DshSearch', function(options)
  init().search(options.args)
end, { nargs = '?', desc = 'セッションを検索して選び開く' })

vim.api.nvim_create_user_command('DshOpen', function(options)
  init().open(options.args)
end, { nargs = '?', desc = '指定セッションを開く' })

vim.api.nvim_create_user_command('DshRelease', function()
  init().release()
end, { nargs = 0, desc = '開いているセッションを閉じる' })

vim.api.nvim_create_user_command('DshPrompt', function()
  init().prompt()
end, { nargs = 0, desc = '入力して送信する' })

vim.api.nvim_create_user_command('DshChat', function()
  require('dsh_nvim.chat').toggle()
end, { nargs = 0, desc = 'チャット画面を開く・戻る' })

vim.api.nvim_create_user_command('DshActivity', function()
  require('dsh_nvim.activity').toggle()
end, { nargs = 0, desc = '右の一覧を開く・閉じる・フォーカスする' })

vim.api.nvim_create_user_command('DshParent', function()
  init().go_parent()
end, { nargs = 0, desc = '親セッションに戻る' })
vim.api.nvim_create_user_command('DshQueue', function()
  require('dsh_nvim.chat').open_queue_panel()
end, { nargs = 0, desc = 'メッセージキューを操作する' })

vim.api.nvim_create_user_command('DshMenu', function()
  require('dsh_nvim.menu').open()
end, { nargs = 0, desc = 'DSH コマンドの一覧から実行する' })

vim.api.nvim_create_user_command('DshCancel', function()
  init().cancel()
end, { nargs = 0, desc = '実行中を取り消す' })

vim.api.nvim_create_user_command('DshOlder', function()
  init().older()
end, { nargs = 0, desc = '古い履歴を読み込む' })

vim.api.nvim_create_user_command('DshRename', function(options)
  init().rename(options.args)
end, { nargs = '?', desc = '開いているセッションに名前を付ける' })

vim.api.nvim_create_user_command('DshShutdown', function()
  init().shutdown()
end, { nargs = 0, desc = '切断する' })

vim.api.nvim_create_user_command('DshKeys', function(options)
  init().keys(options.args)
end, { nargs = '?', desc = 'コマンドとキーマップの一覧を表示する' })

local function complete_command(lead, cmd_line)
  local rest = cmd_line:match('^%S+%s+(.*)$')
  if rest ~= nil and rest:find('%s') ~= nil then
    return {}
  end
  local bare = lead:sub(1, 1) == '/' and lead:sub(2) or lead
  bare = bare:lower()
  local names = {}
  local ok, commands = pcall(function()
    return init().command_list()
  end)
  if not ok then
    return names
  end
  for _, command in ipairs(commands) do
    local word = '/' .. command.name
    if command.name:lower():sub(1, #bare) == bare and word:lower() ~= lead:lower() then
      names[#names + 1] = word
    end
  end
  return names
end

vim.api.nvim_create_user_command('DshCommand', function(options)
  if options.args == '' then
    init().prompt_command()
    return
  end
  init().run_command(options.args)
end, { nargs = '*', complete = complete_command, desc = 'DSH のスラッシュコマンドを実行する' })

vim.api.nvim_create_user_command('DshModel', function(options)
  init().select_model(options.args)
end, { nargs = '*', desc = 'モデルとエフォートを選ぶ' })

vim.api.nvim_create_user_command('DshPermission', function(options)
  if options.args ~= '' then
    init().run_command('/permission ' .. options.args)
    return
  end
  init().select_permission()
end, { nargs = '*', desc = '権限を選ぶ' })
