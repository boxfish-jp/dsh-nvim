local ui = require('dsh_nvim.ui')
local icons = require('dsh_nvim.icons')
local highlights = require('dsh_nvim.highlights')

local neotree = {
  name = 'dsh_sessions',
  display_name = ' DSH ',
}

neotree.default_config = {
  renderers = {
    dsh_root = { { 'indent' }, { 'name' } },
    dsh_dir = { { 'indent' }, { 'dsh_icon' }, { 'name' } },
    dsh_session = { { 'indent' }, { 'dsh_icon' }, { 'name' } },
    dsh_more = { { 'indent' }, { 'name' } },
    dsh_empty = { { 'indent' }, { 'name' } },
  },
  window = {
    mappings = {
      ['<cr>'] = 'open_session',
      ['<space>'] = 'none',
      ['C'] = 'close_dir',
      ['z'] = 'close_all_dirs',
      ['<C-s>'] = 'none',
      ['<Tab>'] = 'none',
      ['<C-S-i>'] = 'none',
      ['<C-;>'] = 'none',
      ['<2-LeftMouse>'] = 'none',
      ['P'] = 'none',
      ['<C-f>'] = 'none',
      ['<C-b>'] = 'none',
      ['l'] = 'none',
      ['S'] = 'none',
      ['s'] = 'none',
      ['t'] = 'none',
      ['w'] = 'none',
      ['a'] = 'new_session',
      ['A'] = 'none',
      ['d'] = 'none',
      ['T'] = 'none',
      ['u'] = 'none',
      ['U'] = 'none',
      ['r'] = 'none',
      ['y'] = 'none',
      ['x'] = 'none',
      ['p'] = 'none',
      ['<C-r>'] = 'none',
      ['c'] = 'none',
      ['m'] = 'none',
    },
  },
}

local DEFAULT_LIMIT = 5
local LIMIT_STEP = 5
local NODE_PREFIX = { dir = 'cwd://', more = 'more://' }
local limits = {}

local function node_id(kind, cwd)
  return NODE_PREFIX[kind] .. cwd
end

local function cwd_of(kind, id)
  local prefix = NODE_PREFIX[kind]
  if type(id) ~= 'string' or id:sub(1, #prefix) ~= prefix then
    return nil
  end
  return id:sub(#prefix + 1)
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

local FOLDER_CLOSED = '\239\129\187'
local FOLDER_OPEN = '\239\129\188'

local function dsh_icon(_config, node, _state)
  if type(node) ~= 'table' then
    return { text = '', highlight = 'NeoTreeFileIcon' }
  end
  if node.type == 'dsh_dir' then
    local expanded = type(node.is_expanded) == 'function' and node:is_expanded() or false
    return { text = (expanded and FOLDER_OPEN or FOLDER_CLOSED) .. ' ', highlight = 'NeoTreeDirectoryIcon' }
  end
  if node.type == 'dsh_session' then
    local extra = type(node.extra) == 'table' and node.extra or {}
    if extra.pending_icon == '!' then
      return { text = icons.get('session_pending') .. ' ', highlight = highlights.groups.session_pending }
    end
    if extra.pending_icon == '?' then
      return { text = icons.get('session_question') .. ' ', highlight = highlights.groups.session_pending }
    end
    if extra.status == 'busy' then
      return { text = icons.get('session_busy') .. ' ', highlight = highlights.groups.session_busy }
    end
    return { text = icons.get('session_idle') .. ' ', highlight = highlights.groups.session_idle }
  end
  return { text = '', highlight = 'NeoTreeFileIcon' }
end

local common_ok, common_components = pcall(require, 'neo-tree.sources.common.components')
local components = {}
if common_ok and type(common_components) == 'table' then
  for name, component in pairs(common_components) do
    components[name] = component
  end
end
components.dsh_icon = dsh_icon
neotree.components = components

local function session_node(entry, cwd)
  return {
    id = entry.id or entry.sessionId or '?',
    name = ui.session_label(entry, false),
    type = 'dsh_session',
    extra = { status = entry.status, pending_icon = entry.pending_icon, cwd = cwd },
  }
end

local function dir_limit(overrides, cwd)
  local value = overrides and overrides[cwd]
  if type(value) == 'number' and value > 0 then
    return value
  end
  return DEFAULT_LIMIT
end

local function more_node(cwd, hidden)
  return {
    id = node_id('more', cwd),
    name = string.format('… 他 %d 件', hidden),
    type = 'dsh_more',
  }
end

local function to_nodes(entries, empty_name, limit_overrides)
  local by_cwd = {}
  local dirs = {}
  for _, entry in ipairs(entries) do
    if entry.origin ~= 'subagent' then
      local cwd = cwd_key(entry)
      local dir = by_cwd[cwd]
      if dir == nil then
        dir = {
          id = node_id('dir', cwd),
          cwd = cwd,
          name = cwd ~= '' and cwd or '(作業場所なし)',
          type = 'dsh_dir',
          loaded = true,
          children = {},
        }
        by_cwd[cwd] = dir
        dirs[#dirs + 1] = dir
      end
      dir.children[#dir.children + 1] = session_node(entry, cwd)
    end
  end
  for _, dir in ipairs(dirs) do
    local limit = dir_limit(limit_overrides, dir.cwd)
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

local function drop_collapsed_limits(state)
  local dropped = false
  local function walk(node)
    if type(node) ~= 'table' then
      return
    end
    if node.type == 'dsh_dir' and not node:is_expanded() then
      local cwd = cwd_of('dir', node:get_id())
      if cwd ~= nil and limits[cwd] ~= nil then
        limits[cwd] = nil
        dropped = true
      end
    end
    for _, child_id in ipairs(node:get_child_ids()) do
      walk(state.tree:get_node(child_id))
    end
  end
  for _, root in ipairs(state.tree:get_nodes()) do
    walk(root)
  end
  return dropped
end

local function run_command(name, state)
  local commands_ok, commands = pcall(require, 'neo-tree.sources.common.commands')
  if not commands_ok then
    ui.show_error('neo-tree の commands がありません')
    return false
  end
  local ok, err = pcall(commands[name], state)
  if not ok then
    ui.show_error(tostring(err))
    return false
  end
  return true
end

local function collapse_limits(state)
  if drop_collapsed_limits(state) then
    refresh_source()
  end
end

local function toggle_dir(state)
  if not run_command('toggle_node', state) then
    return
  end
  collapse_limits(state)
end

local function close_dir(state)
  if state.tree:get_node() == nil then
    return
  end
  if not run_command('close_node', state) then
    return
  end
  collapse_limits(state)
end

local function close_all_dirs(state)
  if not run_command('close_all_nodes', state) then
    return
  end
  for cwd in pairs(limits) do
    limits[cwd] = nil
  end
  refresh_source()
end

neotree.commands = {
  open_session = function(state)
    local node = state.tree:get_node()
    if type(node) ~= 'table' then
      return
    end
    if node.type == 'dsh_more' then
      local cwd = cwd_of('more', node:get_id())
      if cwd == nil then
        return
      end
      limits[cwd] = dir_limit(limits, cwd) + LIMIT_STEP
      refresh_source()
      return
    end
    if node.type == 'dsh_dir' then
      toggle_dir(state)
      return
    end
    if node.type == 'dsh_session' then
      require('dsh_nvim').open(node:get_id())
    end
  end,
  new_session = function(state)
    local node = state.tree:get_node()
    if type(node) ~= 'table' then
      return
    end
    local cwd = nil
    if node.type == 'dsh_dir' then
      cwd = cwd_of('dir', node:get_id())
    elseif node.type == 'dsh_more' then
      cwd = cwd_of('more', node:get_id())
    elseif node.type == 'dsh_session' then
      local extra = type(node.extra) == 'table' and node.extra or {}
      if type(extra.cwd) == 'string' then
        cwd = extra.cwd
      end
    end
    if cwd == nil or cwd == '' then
      ui.show_error('作業場所が分からない行では新しいセッションを作れません')
      return
    end
    require('dsh_nvim').new_session(cwd)
  end,
  toggle_dir = toggle_dir,
  close_dir = close_dir,
  close_all_dirs = close_all_dirs,
  refresh = function()
    refresh_source()
  end,
}

local common_commands_ok, common_commands = pcall(require, 'neo-tree.sources.common.commands')
if
  common_commands_ok
  and type(common_commands) == 'table'
  and type(common_commands._add_common_commands) == 'function'
then
  common_commands._add_common_commands(neotree.commands, '^close_window$')
  common_commands._add_common_commands(neotree.commands, '^cancel$')
  common_commands._add_common_commands(neotree.commands, '^show_help$')
  common_commands._add_common_commands(neotree.commands, 'source$')
  common_commands._add_common_commands(neotree.commands, '^toggle_auto_expand_width$')
end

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

neotree.setup = function(_config, _global_config)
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
    neotree.refresh()
  end)
end

function neotree.refresh()
  if own_window_exists() then
    refresh_source()
  end
end

neotree.navigate = function(state, _path, _path_to_reveal, callback, _async)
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
