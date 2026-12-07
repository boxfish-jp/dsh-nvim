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

local refreshing = false

local event_def = nil
local sessions_unwatch = nil

local function refresh_source()
  if refreshing then
    return
  end
  local manager_ok, manager = pcall(require, 'neo-tree.sources.manager')
  if not manager_ok then
    return
  end
  refreshing = true
  local ok = pcall(manager.navigate, 'dsh_sessions', nil, nil, function()
    refreshing = false
  end)
  if not ok then
    refreshing = false
  end
end

local function own_window_visible()
  local manager_ok, manager = pcall(require, 'neo-tree.sources.manager')
  local renderer_ok, renderer = pcall(require, 'neo-tree.ui.renderer')
  if not manager_ok or not renderer_ok then
    return false
  end
  local state = manager.get_state(neotree.name)
  return type(state) == 'table' and renderer.window_exists(state)
end

local function on_buffer_enter()
  local manager_ok, manager = pcall(require, 'neo-tree.sources.manager')
  if not manager_ok then
    return
  end
  local state = manager.get_state_for_window()
  if type(state) == 'table' and state.name == neotree.name then
    refresh_source()
  end
end

neotree.setup = function(config, global_config)
  if not pcall(require, 'neo-tree.sources.manager') then
    ui.show_error('neo-tree がありません')
    return
  end
  local events_ok, events = pcall(require, 'neo-tree.events')
  if events_ok then
    if event_def ~= nil then
      pcall(events.unsubscribe, event_def)
    end
    event_def = { event = 'neo_tree_buffer_enter', handler = on_buffer_enter }
    events.subscribe(event_def)
  end
  if type(sessions_unwatch) == 'function' then
    pcall(sessions_unwatch)
  end
  sessions_unwatch = require('dsh_nvim').on_sessions_changed(function()
    if own_window_visible() then
      refresh_source()
    end
  end)
end

neotree.navigate = function(state, path, path_to_reveal, callback, async)
  local renderer = require('neo-tree.ui.renderer')
  local settled = false
  local function done()
    if type(callback) == 'function' then
      vim.schedule(callback)
    end
  end
  local dispatched = require('dsh_nvim').sessions(function(entries)
    settled = true
    renderer.show_nodes(to_nodes(entries), state)
    done()
  end)
  if not dispatched then
    refreshing = false
  end
  if not settled then
    renderer.show_nodes(to_nodes({}, '未接続です。:DshConnect <url> で接続してください'), state)
    done()
  end
end

return neotree
