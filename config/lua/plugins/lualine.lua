local lualine_require = require('lualine_require')
lualine_require.require = require

local icons = {
  git = {
    added = ' ',
    modified = ' ',
    removed = ' ',
  },
}

local function get_snacks_color(group)
  local ok, snacks = pcall(require, 'snacks')
  if ok and snacks.util and snacks.util.color then
    return { fg = snacks.util.color(group) }
  end
  return {}
end

require('lualine').setup({
  options = {
    theme = 'auto',
    globalstatus = vim.o.laststatus == 3,
    disabled_filetypes = { statusline = { 'dashboard', 'alpha', 'snacks_dashboard' } },
  },
  sections = {
    lualine_a = { 'mode' },
    lualine_b = { 'branch' },
    lualine_c = {
      {
        function()
          return require('dsh_nvim').statusline_highlighted()
        end,
        cond = function()
          return require('dsh_nvim').open_session_state() ~= nil
        end,
        separator = '',
      },
      {
        function()
          local root = vim.fn.getcwd()
          local root_name = vim.fn.fnamemodify(root, ':t')
          return '󰉋 ' .. root_name
        end,
        cond = function()
          return vim.fn.getcwd() ~= vim.env.HOME
        end,
        color = { fg = '#FF9E64' },
      },
      { 'filetype', icon_only = true, separator = '', padding = { left = 1, right = 0 } },
      {
        function()
          if vim.bo.buftype == 'terminal' then
            return ' Terminal'
          end
          local filename = vim.fn.expand('%:.')
          if filename == '' then
            return '[No Name]'
          end
          local modified = vim.bo.modified and ' +' or ''
          return filename .. modified
        end,
      },
    },
    lualine_x = {
      {
        function()
          return require('noice').api.status.command.get()
        end,
        cond = function()
          return package.loaded['noice'] and require('noice').api.status.command.has()
        end,
        color = function()
          return get_snacks_color('Statement')
        end,
      },
      {
        function()
          return require('noice').api.status.mode.get()
        end,
        cond = function()
          return package.loaded['noice'] and require('noice').api.status.mode.has()
        end,
        color = function()
          return get_snacks_color('Constant')
        end,
      },
      {
        'diff',
        symbols = {
          added = icons.git.added,
          modified = icons.git.modified,
          removed = icons.git.removed,
        },
        source = function()
          local gitsigns = vim.b.gitsigns_status_dict
          if gitsigns then
            return {
              added = gitsigns.added,
              modified = gitsigns.changed,
              removed = gitsigns.removed,
            }
          end
        end,
      },
    },
    lualine_y = {
      { 'progress', separator = ' ', padding = { left = 1, right = 0 } },
      { 'location', padding = { left = 0, right = 1 } },
    },
    lualine_z = {
      function()
        return ' ' .. os.date('%R')
      end,
    },
  },
  extensions = { 'neo-tree' },
})
