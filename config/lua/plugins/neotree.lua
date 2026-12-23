local neo_tree = require('neo-tree')
local command = require('neo-tree.command')
local events = require('neo-tree.events')

local function on_move(data)
  local ok, snacks = pcall(require, 'snacks')
  if ok and snacks.rename then
    snacks.rename.on_rename_file(data.source, data.destination)
  end
end

local function copy_path(state)
  local node = state.tree:get_node()
  if node == nil or node.path == nil then
    return
  end
  vim.fn.setreg('+', node.path, 'c')
end

local function open_with_system_app(state)
  local node = state.tree:get_node()
  if node == nil or node.path == nil then
    return
  end
  vim.ui.open(node.path)
end

neo_tree.setup({
  sources = { 'filesystem', 'buffers', 'git_status', 'document_symbols', 'dsh_nvim.neotree' },
  open_files_do_not_replace_types = { 'terminal', 'Trouble', 'trouble', 'qf', 'Outline' },
  filesystem = {
    bind_to_cwd = false,
    follow_current_file = { enabled = true },
    use_libuv_file_watcher = true,
  },
  window = {
    mappings = {
      ['l'] = 'open',
      ['h'] = 'close_node',
      ['<space>'] = 'none',
      ['Y'] = { copy_path, desc = 'Copy Path to Clipboard' },
      ['O'] = { open_with_system_app, desc = 'Open with System Application' },
      ['P'] = { 'toggle_preview', config = { use_float = false } },
    },
  },
  default_component_configs = {
    indent = {
      with_expanders = true,
      expander_collapsed = '',
      expander_expanded = '',
      expander_highlight = 'NeoTreeExpander',
    },
    git_status = {
      symbols = {
        unstaged = '󰄱',
        staged = '󰱒',
      },
    },
  },
  event_handlers = {
    { event = events.FILE_MOVED, handler = on_move },
    { event = events.FILE_RENAMED, handler = on_move },
  },
})

vim.api.nvim_create_autocmd('TermClose', {
  pattern = '*lazygit',
  callback = function()
    if package.loaded['neo-tree.sources.git_status'] then
      require('neo-tree.sources.git_status').refresh()
    end
  end,
})

vim.api.nvim_create_autocmd('BufEnter', {
  group = vim.api.nvim_create_augroup('Neotree_start_directory', { clear = true }),
  desc = 'Start Neo-tree with directory',
  once = true,
  callback = function()
    if package.loaded['neo-tree'] then
      return
    end
    local stats = vim.uv.fs_stat(vim.fn.argv(0))
    if stats and stats.type == 'directory' then
      require('neo-tree')
    end
  end,
})

vim.keymap.set('n', '<leader>fe', function()
  command.execute({ toggle = true, dir = vim.fn.getcwd() })
end, { desc = 'Explorer NeoTree (Root Dir)' })

vim.keymap.set('n', '<leader>fE', function()
  command.execute({ toggle = true, dir = vim.uv.cwd() })
end, { desc = 'Explorer NeoTree (cwd)' })

vim.keymap.set('n', '<leader>E', '<leader>fE', { desc = 'Explorer NeoTree (cwd)', remap = true })
vim.keymap.set('n', '<leader>ge', function()
  command.execute({ source = 'git_status', toggle = true })
end, { desc = 'Git Explorer' })
vim.keymap.set('n', '<leader>be', function()
  command.execute({ source = 'buffers', toggle = true })
end, { desc = 'Buffer Explorer' })

vim.api.nvim_create_user_command('NeotreeDeactivate', function()
  vim.cmd([[Neotree close]])
end, {})
