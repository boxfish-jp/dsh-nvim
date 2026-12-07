local ui = require('dsh_nvim.ui')

local neotree = {
  name = 'dsh_sessions',
  display_name = ' DSH ',
}

neotree.default_config = {
  renderers = {
    dsh_root = { { 'indent' }, { 'name' } },
    dsh_session = { { 'indent' }, { 'name' } },
    dsh_empty = { { 'indent' }, { 'name' } },
  },
}

local common_ok, common_components = pcall(require, 'neo-tree.sources.common.components')
neotree.components = common_ok and common_components or {}

local function to_nodes(entries, empty_name)
  local children = {}
  for _, entry in ipairs(entries) do
    children[#children + 1] = {
      id = entry.id or entry.sessionId or '?',
      name = ui.session_label(entry),
      type = 'dsh_session',
    }
  end
  if #children == 0 then
    children[1] = { id = 'dsh_sessions_empty', name = empty_name, type = 'dsh_empty' }
  end
  return {
    { id = 'dsh://sessions', name = 'Sessions', type = 'dsh_root', children = children, loaded = true },
  }
end

neotree.to_nodes = to_nodes

neotree.commands = {
  open_session = function(state)
    local node = state.tree:get_node()
    if type(node) == 'table' and node.type == 'dsh_session' then
      require('dsh_nvim').open(node:get_id())
    end
  end,
}

neotree.setup = function(config, global_config)
  if not pcall(require, 'neo-tree.sources.manager') then
    ui.show_error('neo-tree がありません')
  end
end

neotree.navigate = function(state, path, path_to_reveal, callback, async)
  local renderer = require('neo-tree.ui.renderer')
  local settled = false
  local function done()
    if type(callback) == 'function' then
      vim.schedule(callback)
    end
  end
  require('dsh_nvim').sessions(function(entries)
    settled = true
    renderer.show_nodes(to_nodes(entries), state)
    done()
  end)
  if not settled then
    renderer.show_nodes(to_nodes({}, '未接続です。:DshConnect <url> で接続してください'), state)
    done()
  end
end

return neotree
