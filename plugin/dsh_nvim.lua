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

vim.api.nvim_create_user_command('DshNew', function()
  init().new_session()
end, { nargs = 0, desc = '新規セッションを作って開く' })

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
