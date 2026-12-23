vim.g.startup_time = vim.uv.now()
vim.loader.enable()

require('globals')
require('options')
require('matugen')
require('plugins.mini_icons')
require('plugins.mini_pairs')
require('plugins.mini_ai')
require('plugins.snacks')
require('mappings')
require('plugins.neotree')
require('plugins.which_key')
require('plugins.flash')
require('plugins.yanky')
require('plugins.noice')
require('plugins.lualine')
require('plugins.bufferline')
require('plugins.gitsigns')
require('plugins.trouble')

vim.schedule(function()
  vim.o.clipboard = 'unnamedplus'
end)

if vim.env.NVIM_TERM == '1' and vim.fn.argc() == 0 then
  vim.api.nvim_create_autocmd('VimEnter', {
    once = true,
    callback = function()
      vim.defer_fn(function()
        local cmd = vim.env.NVIM_TERM_CMD
        require('snacks').terminal(cmd, {
          count = 1,
          env = { SNACKS_TERM = 'bottom' },
          win = { position = 'bottom', wo = { winbar = '' } },
        })
        if not cmd then
          vim.cmd.startinsert()
        end
      end, 50)
    end,
  })
end
