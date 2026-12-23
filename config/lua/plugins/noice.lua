local noice = require('noice')

noice.setup({
  routes = {
    {
      filter = {
        event = 'msg_show',
        any = {
          { find = '%d+L, %d+B' },
          { find = '; after #%d+' },
          { find = '; before #%d+' },
        },
      },
      view = 'mini',
    },
  },
  presets = {
    bottom_search = true,
    command_palette = true,
    long_message_to_split = true,
  },
})

vim.keymap.set('n', '<leader>sn', '', { desc = '+noice' })
vim.keymap.set('c', '<S-Enter>', function()
  noice.redirect(vim.fn.getcmdline())
end, { desc = 'Redirect Cmdline' })
vim.keymap.set('n', '<leader>snl', function()
  noice.cmd('last')
end, { desc = 'Noice Last Message' })
vim.keymap.set('n', '<leader>snh', function()
  noice.cmd('history')
end, { desc = 'Noice History' })
vim.keymap.set('n', '<leader>sna', function()
  noice.cmd('all')
end, { desc = 'Noice All' })
vim.keymap.set('n', '<leader>snd', function()
  noice.cmd('dismiss')
end, { desc = 'Dismiss All' })
