local health = {}

local REQUIRED_NODE = '^24.22.3 || >=26.13.1'

local function plugin_root()
  local source = debug.getinfo(1, 'S').source:sub(2)
  return vim.fn.fnamemodify(source, ':h:h:h')
end

local function parse_version(version)
  local major, minor, patch = tostring(version):match('v?(%d+)%.?(%d*)%.?(%d*)')
  if major == nil then
    return nil
  end
  return { major = tonumber(major), minor = tonumber(minor) or 0, patch = tonumber(patch) or 0 }
end

local function compare_versions(left, right)
  if left.major ~= right.major then
    return left.major < right.major and -1 or 1
  end
  if left.minor ~= right.minor then
    return left.minor < right.minor and -1 or 1
  end
  if left.patch ~= right.patch then
    return left.patch < right.patch and -1 or 1
  end
  return 0
end

local function satisfies_clause(version, clause)
  clause = vim.trim(clause)
  if clause == '' then
    return true
  end
  local operator, rest = clause:match('^([%^~<>=]*)(.*)$')
  local base = parse_version(rest)
  if base == nil then
    return false
  end
  local order = compare_versions(version, base)
  if operator == '^' then
    return order >= 0 and version.major == base.major
  end
  if operator == '~' then
    return order >= 0 and version.major == base.major and version.minor == base.minor
  end
  if operator == '>=' then
    return order >= 0
  end
  if operator == '>' then
    return order > 0
  end
  if operator == '<=' then
    return order <= 0
  end
  if operator == '<' then
    return order < 0
  end
  return order == 0
end

local function node_satisfies(version, range)
  local parsed = parse_version(version)
  if parsed == nil then
    return false
  end
  for clause in (range .. '||'):gmatch('(.-)||') do
    if satisfies_clause(parsed, clause) then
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
    if parse_version(version) == nil then
      vim.health.warn('node のバージョンを読み取れません: ' .. node_cmd .. ' (' .. version .. ')')
    elseif node_satisfies(version, REQUIRED_NODE) then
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
