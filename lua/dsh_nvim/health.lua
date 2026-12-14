local health = {}

local REQUIRED_NODE_MAJOR = 24

local function plugin_root()
  local source = debug.getinfo(1, 'S').source:sub(2)
  return vim.fn.fnamemodify(source, ':h:h:h')
end

local function node_major_of(version)
  local digits = version:match('v?(%d+)')
  if digits == nil then
    return nil
  end
  return tonumber(digits)
end

function health.check()
  vim.health.start('dsh_nvim')
  local resolved = require('dsh_nvim').config()
  local node_cmd = resolved.node_cmd
  if node_cmd == nil or node_cmd == '' then
    vim.health.error('node が見つかりません: setup({ node_cmd = ... }) か環境変数 DSH_NVIM_NODE を設定してください')
  elseif vim.fn.executable(node_cmd) == 0 then
    vim.health.error('node を実行できません: ' .. node_cmd)
  else
    local version = vim.fn.trim(vim.fn.system({ node_cmd, '--version' }))
    local major = node_major_of(version)
    if major == nil then
      vim.health.warn('node のバージョンを読み取れません: ' .. node_cmd .. ' (' .. version .. ')')
    elseif major >= REQUIRED_NODE_MAJOR then
      vim.health.ok('node: ' .. version .. ' (' .. node_cmd .. ')')
    else
      vim.health.error('node の major が足りません: ' .. version .. '（major ' .. REQUIRED_NODE_MAJOR .. ' 以上が必要です）')
    end
  end
  if vim.fn.filereadable(resolved.bridge_entry) == 1 then
    vim.health.ok('bridge: ' .. resolved.bridge_entry)
  else
    vim.health.error('bridge が見つかりません: ' .. resolved.bridge_entry .. '（bridge_entry / DSH_NVIM_BRIDGE を確認してください）')
  end
  if resolved.token_url ~= nil and resolved.token_url ~= '' then
    vim.health.ok('token_url が設定されています')
  else
    vim.health.info('token_url 未設定（:DshConnect <url> で指定できます）')
  end
  vim.health.info('DSH surface の import 確認は ' .. plugin_root() .. '/src/doctor.ts を参照してください')
end

return health
