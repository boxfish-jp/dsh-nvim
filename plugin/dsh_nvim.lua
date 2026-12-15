if vim.g.loaded_dsh_nvim ~= nil then
  return
end
vim.g.loaded_dsh_nvim = true

local function init()
  return require('dsh_nvim')
end

vim.api.nvim_create_user_command('DshConnect', function(options)
  init().connect(options.args)
end, { nargs = '?' })

vim.api.nvim_create_user_command('DshList', function()
  init().list()
end, { nargs = 0 })

vim.api.nvim_create_user_command('DshRefresh', function()
  init().refresh()
end, { nargs = 0 })

vim.api.nvim_create_user_command('DshNew', function()
  init().new_session()
end, { nargs = 0 })

vim.api.nvim_create_user_command('DshSearch', function(options)
  init().search(options.args)
end, { nargs = '?' })

vim.api.nvim_create_user_command('DshOpen', function(options)
  init().open(options.args)
end, { nargs = '?' })

vim.api.nvim_create_user_command('DshRelease', function()
  init().release()
end, { nargs = 0 })

vim.api.nvim_create_user_command('DshPrompt', function()
  init().prompt()
end, { nargs = 0 })

vim.api.nvim_create_user_command('DshChat', function()
  require('dsh_nvim.chat').toggle()
end, { nargs = 0 })

vim.api.nvim_create_user_command('DshCancel', function()
  init().cancel()
end, { nargs = 0 })

vim.api.nvim_create_user_command('DshOlder', function()
  init().older()
end, { nargs = 0 })

vim.api.nvim_create_user_command('DshRename', function(options)
  init().rename(options.args)
end, { nargs = '?' })

vim.api.nvim_create_user_command('DshShutdown', function()
  init().shutdown()
end, { nargs = 0 })

vim.api.nvim_create_user_command('DshKeys', function(options)
  init().keys(options.args)
end, { nargs = '?' })
