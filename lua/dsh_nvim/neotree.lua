local ui = require('dsh_nvim.ui')

local neotree = {
  name = 'dsh_sessions',
  display_name = ' DSH ',
}

neotree.default_config = {
  renderers = {
    dsh_root = { { 'indent' }, { 'name' } },
    dsh_dir = { { 'indent' }, { 'name' } },
    dsh_session = { { 'indent' }, { 'name' } },
    dsh_more = { { 'indent' }, { 'name' } },
    dsh_empty = { { 'indent' }, { 'name' } },
  },
}

local DEFAULT_LIMIT = 5
local LIMIT_STEP = 5
local MORE_PREFIX = 'more://'
local limits = {}

local common_ok, common_components = pcall(require, 'neo-tree.sources.common.components')
neotree.components = common_ok and common_components or {}

local function session_node(entry)
  return {
    id = entry.id or entry.sessionId or '?',
    name = ui.session_label(entry, false),
    type = 'dsh_session',
  }
end

local function cwd_key(entry)
  local cwd = entry.cwd
  if type(cwd) ~= 'string' or cwd == '' then
    return ''
  end
  if #cwd > 1 and cwd:sub(-1) == '/' then
    return cwd:sub(1, -2)
  end
  return cwd
end

local function dir_limit(limits, cwd)
  local value = limits and limits[cwd]
  if type(value) == 'number' and value > 0 then
    return value
  end
  return DEFAULT_LIMIT
end

local function more_node(cwd, hidden)
  return {
    id = MORE_PREFIX .. cwd,
    name = string.format('… 他 %d 件', hidden),
    type = 'dsh_more',
  }
end

local function to_nodes(entries, empty_name, limits)
  local by_cwd = {}
  local dirs = {}
  for _, entry in ipairs(entries) do
    local cwd = cwd_key(entry)
    local dir = by_cwd[cwd]
    if dir == nil then
      dir = {
        id = 'cwd://' .. cwd,
        cwd = cwd,
        name = cwd ~= '' and cwd or '(作業場所なし)',
        type = 'dsh_dir',
        loaded = true,
        children = {},
      }
      by_cwd[cwd] = dir
      dirs[#dirs + 1] = dir
    end
    dir.children[#dir.children + 1] = session_node(entry)
  end
  for _, dir in ipairs(dirs) do
    local limit = dir_limit(limits, dir.cwd)
    local total = #dir.children
    if total > limit then
      local kept = {}
      for i = 1, limit do
        kept[i] = dir.children[i]
      end
      kept[#kept + 1] = more_node(dir.cwd, total - limit)
      dir.children = kept
    end
  end
  if #dirs == 0 then
    dirs[1] = { id = 'dsh_sessions_empty', name = empty_name or '(セッションなし)', type = 'dsh_empty' }
  end
  return {
    { id = 'dsh://sessions', name = 'Sessions', type = 'dsh_root', children = dirs, loaded = true },
  }
end

neotree.to_nodes = to_nodes

local refreshing = false

local function refresh_source()
  if refreshing then
    return
  end
  local manager_ok, manager = pcall(require, 'neo-tree.sources.manager')
  if not manager_ok then
    return
  end
  refreshing = true
  local ok = pcall(manager.navigate, 'dsh_sessions', nil, nil, nil)
  if not ok then
    refreshing = false
  end
end

neotree.commands = {
  open_session = function(state)
    local node = state.tree:get_node()
    if type(node) ~= 'table' then
      return
    end
    if node.type == 'dsh_more' then
      local id = node:get_id()
      local cwd = type(id) == 'string' and id:sub(#MORE_PREFIX + 1) or ''
      limits[cwd] = dir_limit(limits, cwd) + LIMIT_STEP
      refresh_source()
      return
    end
    if node.type == 'dsh_dir' then
      local commands_ok, commands = pcall(require, 'neo-tree.sources.common.commands')
      if not commands_ok then
        ui.show_error('neo-tree の commands がありません')
        return
      end
      local toggled, toggle_err = pcall(commands.toggle_node, state)
      if not toggled then
        ui.show_error(tostring(toggle_err))
      end
      return
    end
    if node.type == 'dsh_session' then
      require('dsh_nvim').open(node:get_id())
    end
  end,
}

local event_def = nil
local connect_unwatch = nil

local function own_window_exists()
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
  if not events_ok then
    return
  end
  if event_def ~= nil then
    pcall(events.unsubscribe, event_def)
  end
  event_def = { event = 'neo_tree_buffer_enter', handler = on_buffer_enter }
  events.subscribe(event_def)
  if type(connect_unwatch) == 'function' then
    connect_unwatch()
  end
  connect_unwatch = require('dsh_nvim').on_connected(function()
    if own_window_exists() then
      refresh_source()
    end
  end)
end

neotree.navigate = function(state, path, path_to_reveal, callback, async)
  local renderer = require('neo-tree.ui.renderer')
  local function done()
    if type(callback) == 'function' then
      vim.schedule(callback)
    end
  end
  local dispatched = require('dsh_nvim').sessions(function(entries, err)
    refreshing = false
    if err == nil then
      renderer.show_nodes(to_nodes(entries, nil, limits), state)
    end
    done()
  end)
  if not dispatched then
    refreshing = false
    renderer.show_nodes(to_nodes({}, '未接続です。:DshConnect <url> で接続してください', limits), state)
    done()
  end
end

return neotree
