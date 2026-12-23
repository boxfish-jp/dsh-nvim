local opts = {
  preset = 'helix',
  spec = {
    {
      mode = { 'n', 'x' },
      { '<leader>e', desc = 'DSH セッション一覧' },
      { '<leader>c', desc = 'DSH チャット' },
      { '<leader>D', desc = 'DSH コマンド' },
      { '<leader><tab>', group = 'tabs' },
      { '<leader>f', group = 'file/find' },
      { '<leader>g', group = 'git' },
      { '<leader>gh', group = 'hunks' },
      { '<leader>s', group = 'search' },
      { '<leader>u', group = 'ui' },
      { '<leader>x', group = 'diagnostics/quickfix' },
      { '[', group = 'prev' },
      { ']', group = 'next' },
      { 'g', group = 'goto' },
      { 'gs', group = 'surround' },
      { 'z', group = 'fold' },
      {
        '<leader>b',
        group = 'buffer',
        expand = function()
          return require('which-key.extras').expand.buf()
        end,
      },
      {
        '<leader>w',
        group = 'windows',
        proxy = '<c-w>',
        expand = function()
          return require('which-key.extras').expand.win()
        end,
      },
      { 'gx', desc = 'Open with system app' },
    },
  },
}

require('which-key').setup(opts)
