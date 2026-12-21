local health = {}

local REQUIRED_NODE = '^24.22.3 || >=26.13.1'

local required_ranges = {}
for clause in REQUIRED_NODE:gmatch('[^|]+') do
  local range = vim.version.range(vim.trim(clause))
  if range ~= nil then
    required_ranges[#required_ranges + 1] = range
  end
end

local function plugin_root()
  local source = debug.getinfo(1, 'S').source:sub(2)
  return vim.fn.fnamemodify(source, ':h:h:h')
end

local function node_satisfies(version)
  for _, range in ipairs(required_ranges) do
    if range:has(version) then
      return true
    end
  end
  return false
end

function health.check()
  vim.health.start('dsh_nvim')
  local resolved = require('dsh_nvim').config()
  local node_cmd = resolved.node_cmd
  if node_cmd == nil or node_cmd == '' then
    vim.health.error(
      'node が見つかりません: setup({ node_cmd = ... }) か環境変数 DSH_NVIM_NODE を設定してください'
    )
  elseif vim.fn.executable(node_cmd) == 0 then
    vim.health.error('node を実行できません: ' .. node_cmd)
  else
    local version = vim.fn.trim(vim.fn.system({ node_cmd, '--version' }))
    local parsed = vim.version.parse(version)
    if parsed == nil then
      vim.health.warn('node のバージョンを読み取れません: ' .. node_cmd .. ' (' .. version .. ')')
    elseif node_satisfies(parsed) then
      vim.health.ok('node: ' .. version .. ' (' .. node_cmd .. ')')
    else
      vim.health.error(
        'node のバージョンが足りません: ' .. version .. '（' .. REQUIRED_NODE .. ' が必要です）'
      )
    end
  end
  if resolved.bridge_entry == nil then
    vim.health.error(
      'setup が呼ばれていません。setup({ node_cmd = ..., bridge_entry = ... }) か環境変数 DSH_NVIM_NODE / DSH_NVIM_BRIDGE を設定してください（--clean を外すと同梱ラッパーの setup が走ります）'
    )
  elseif vim.fn.filereadable(resolved.bridge_entry) == 1 then
    vim.health.ok('bridge: ' .. resolved.bridge_entry)
  else
    vim.health.error(
      'bridge が見つかりません: '
        .. resolved.bridge_entry
        .. '（bridge_entry / DSH_NVIM_BRIDGE を確認してください）'
    )
  end
  if resolved.has_token_url then
    vim.health.ok('token_url が設定されています')
  else
    vim.health.info('token_url 未設定（:DshConnect <url> で指定できます）')
  end
  vim.health.info('DSH surface の import 確認は ' .. plugin_root() .. '/src/doctor.ts を参照してください')
end

return health
