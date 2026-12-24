local snacks = require('snacks')

vim.keymap.set('n', '<S-h>', '<cmd>bprevious<cr>', { desc = 'Prev Buffer' })
vim.keymap.set('n', '<S-l>', '<cmd>bnext<cr>', { desc = 'Next Buffer' })
vim.keymap.set('n', '[b', '<cmd>bprevious<cr>', { desc = 'Prev Buffer' })
vim.keymap.set('n', ']b', '<cmd>bnext<cr>', { desc = 'Next Buffer' })
vim.keymap.set('n', '<leader>bd', function()
  snacks.bufdelete()
end, { desc = 'Delete Buffer' })
vim.keymap.set('n', '<leader>bo', function()
  snacks.bufdelete.other()
end, { desc = 'Delete Other Buffers' })
vim.keymap.set('n', '<leader>bi', function()
  snacks.bufdelete({
    filter = function(buf)
      return vim.bo[buf].buflisted and #vim.fn.win_findbuf(buf) == 0
    end,
  })
end, { desc = 'Delete Invisible Buffers' })
vim.keymap.set('n', '<leader>bD', '<cmd>:bd<cr>', { desc = 'Delete Buffer and Window' })
vim.keymap.set('n', '<C-h>', '<C-w><C-h>', { desc = '左のウィンドウにフォーカスを移動' })
vim.keymap.set('n', '<C-l>', '<C-w><C-l>', { desc = '右のウィンドウにフォーカスを移動' })
vim.keymap.set('n', '<C-j>', '<C-w><C-j>', { desc = '下のウィンドウにフォーカスを移動' })
vim.keymap.set('n', '<C-k>', '<C-w><C-k>', { desc = '上のウィンドウにフォーカスを移動' })
