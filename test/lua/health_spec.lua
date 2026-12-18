package.loaded['dsh_nvim.bridge'] = nil
package.loaded['dsh_nvim.rpc'] = nil
package.loaded['dsh_nvim'] = nil
package.loaded['dsh_nvim.init'] = nil
package.loaded['dsh_nvim.health'] = nil

local health = require('dsh_nvim.health')

local reported
local started_with

local function stub_health(fn)
  local saved = {
    start = vim.health.start,
    ok = vim.health.ok,
    warn = vim.health.warn,
    error = vim.health.error,
    info = vim.health.info,
  }
  reported = {}
  started_with = nil
  local function record(level)
    return function(message)
      reported[#reported + 1] = { level = level, message = message }
    end
  end
  vim.health.start = function(name)
    started_with = name
  end
  vim.health.ok = record('ok')
  vim.health.warn = record('warn')
  vim.health.error = record('error')
  vim.health.info = record('info')
  local ok, err = pcall(fn)
  vim.health.start = saved.start
  vim.health.ok = saved.ok
  vim.health.warn = saved.warn
  vim.health.error = saved.error
  vim.health.info = saved.info
  if not ok then
    error(err, 2)
  end
end

local function with_fn_stubs(stubs, fn)
  local saved = {}
  for name in pairs(stubs) do
    saved[name] = vim.fn[name]
    vim.fn[name] = stubs[name]
  end
  local ok, err = pcall(fn)
  for name in pairs(stubs) do
    vim.fn[name] = saved[name]
  end
  if not ok then
    error(err, 2)
  end
end

local function with_env(values, fn)
  local saved = {}
  for name in pairs(values) do
    saved[name] = vim.env[name]
    vim.env[name] = values[name]
  end
  local ok, err = pcall(fn)
  for name in pairs(values) do
    vim.env[name] = saved[name]
  end
  if not ok then
    error(err, 2)
  end
end

local function without_env(names, fn)
  local saved = {}
  for _, name in ipairs(names) do
    saved[name] = vim.env[name]
    vim.env[name] = nil
  end
  local ok, err = pcall(fn)
  for _, name in ipairs(names) do
    vim.env[name] = saved[name]
  end
  if not ok then
    error(err, 2)
  end
end

local function fresh_setup(config)
  package.loaded['dsh_nvim'] = nil
  package.loaded['dsh_nvim.init'] = nil
  package.loaded['dsh_nvim.bridge'] = nil
  package.loaded['dsh_nvim.rpc'] = nil
  local fresh = require('dsh_nvim')
  if config ~= nil then
    fresh.setup(config)
  end
  return fresh
end

local function find_report(level, needle)
  for _, entry in ipairs(reported) do
    if entry.level == level and entry.message:find(needle, 1, true) ~= nil then
      return entry
    end
  end
  return nil
end

local function node_ok_stubs(version)
  return {
    executable = function()
      return 1
    end,
    system = function()
      return version
    end,
  }
end

describe('health.check', function()
  it('nodeとbridgeが揃えばokにする', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      stub_health(function()
        with_fn_stubs(node_ok_stubs('v24.22.3\n'), function()
          fresh_setup({ node_cmd = '/x/node', bridge_entry = 'test/lua/run.lua', token_url = 'http://x/?token=s3cr3t' })
          health.check()
          check_eq(started_with, 'dsh_nvim')
          check_true(find_report('ok', 'v24.22.3') ~= nil)
          check_true(find_report('ok', 'test/lua/run.lua') ~= nil)
          check_true(find_report('ok', 'token_url') ~= nil)
          for _, entry in ipairs(reported) do
            check_true(entry.message:find('s3cr3t', 1, true) == nil)
          end
        end)
      end)
    end)
  end)

  it('nodeが見つからなければerrorにする', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      stub_health(function()
        with_fn_stubs({
          exepath = function()
            return ''
          end,
        }, function()
          fresh_setup({ bridge_entry = 'test/lua/run.lua' })
          health.check()
          local entry = find_report('error', 'node が見つかりません')
          check_true(entry ~= nil)
          check_true(entry.message:find('DSH_NVIM_NODE', 1, true) ~= nil)
          check_true(entry.message:find('node_cmd', 1, true) ~= nil)
        end)
      end)
    end)
  end)

  it('実行できないnodeをerrorにする', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      stub_health(function()
        with_fn_stubs({
          executable = function()
            return 0
          end,
        }, function()
          fresh_setup({ node_cmd = '/no/such/node', bridge_entry = 'test/lua/run.lua' })
          health.check()
          local entry = find_report('error', '/no/such/node')
          check_true(entry ~= nil)
        end)
      end)
    end)
  end)

  it('nodeのバージョンが範囲外ならerrorにする', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      stub_health(function()
        with_fn_stubs(node_ok_stubs('v22.9.0'), function()
          fresh_setup({ node_cmd = '/x/node', bridge_entry = 'test/lua/run.lua' })
          health.check()
          local entry = find_report('error', 'バージョンが足りません')
          check_true(entry ~= nil)
          check_true(entry.message:find('^24.22.3', 1, true) ~= nil)
        end)
      end)
    end)
  end)

  it('24系の下限未満と25系をerrorにする', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      stub_health(function()
        with_fn_stubs(node_ok_stubs('v24.22.2'), function()
          fresh_setup({ node_cmd = '/x/node', bridge_entry = 'test/lua/run.lua' })
          health.check()
          check_true(find_report('error', 'バージョンが足りません') ~= nil)
        end)
        with_fn_stubs(node_ok_stubs('v25.0.0'), function()
          fresh_setup({ node_cmd = '/x/node', bridge_entry = 'test/lua/run.lua' })
          health.check()
          check_true(find_report('error', 'バージョンが足りません') ~= nil)
        end)
      end)
    end)
  end)

  it('26系の下限を通す', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      stub_health(function()
        with_fn_stubs(node_ok_stubs('v26.13.1'), function()
          fresh_setup({ node_cmd = '/x/node', bridge_entry = 'test/lua/run.lua' })
          health.check()
          check_true(find_report('ok', 'v26.13.1') ~= nil)
        end)
      end)
    end)
  end)

  it('バージョンを読めなければwarnにする', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      stub_health(function()
        with_fn_stubs(node_ok_stubs(''), function()
          fresh_setup({ node_cmd = '/x/node', bridge_entry = 'test/lua/run.lua' })
          health.check()
          check_true(find_report('warn', 'バージョンを読み取れません') ~= nil)
        end)
      end)
    end)
  end)

  it('bridgeが無ければerrorにする', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      stub_health(function()
        with_fn_stubs(node_ok_stubs('v24.22.3'), function()
          fresh_setup({ node_cmd = '/x/node', bridge_entry = 'no/such/startup.ts' })
          health.check()
          local entry = find_report('error', 'bridge が見つかりません')
          check_true(entry ~= nil)
          check_true(entry.message:find('bridge_entry', 1, true) ~= nil)
          check_true(entry.message:find('DSH_NVIM_BRIDGE', 1, true) ~= nil)
        end)
      end)
    end)
  end)

  it('token_url未設定を知らせる', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      stub_health(function()
        with_fn_stubs(node_ok_stubs('v24.22.3'), function()
          fresh_setup({ node_cmd = '/x/node', bridge_entry = 'test/lua/run.lua' })
          health.check()
          check_true(find_report('info', 'token_url 未設定') ~= nil)
        end)
      end)
    end)
  end)

  it('doctor.tsへの案内を出す', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      stub_health(function()
        with_fn_stubs(node_ok_stubs('v24.22.3'), function()
          fresh_setup({ node_cmd = '/x/node', bridge_entry = 'test/lua/run.lua' })
          health.check()
          check_true(find_report('info', 'src/doctor.ts') ~= nil)
        end)
      end)
    end)
  end)

  it('envのDSH_NVIM_NODEを拾う', function()
    with_env({ DSH_NVIM_NODE = '/env/node' }, function()
      without_env({ 'DSH_NVIM_BRIDGE' }, function()
        stub_health(function()
          with_fn_stubs(node_ok_stubs('v24.22.3'), function()
            fresh_setup(nil)
            health.check()
            check_true(find_report('ok', '/env/node') ~= nil)
            check_true(find_report('ok', 'src/runtime/startup.ts') ~= nil)
          end)
        end)
      end)
    end)
  end)

  it('setup未呼び出しでenvも無ければsetup不足をerrorにする', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      stub_health(function()
        with_fn_stubs({
          exepath = function()
            return '/x/node'
          end,
          executable = function()
            return 1
          end,
          system = function()
            return 'v24.22.3'
          end,
        }, function()
          fresh_setup(nil)
          health.check()
          local entry = find_report('error', 'setup が呼ばれていません')
          check_true(entry ~= nil)
          check_true(entry.message:find('DSH_NVIM_BRIDGE', 1, true) ~= nil)
          check_eq(find_report('ok', 'bridge:'), nil)
        end)
      end)
    end)
  end)
end)

describe('init config', function()
  it('設定を書き換えずenvフォールバックで既定bridgeを返す', function()
    with_env({ DSH_NVIM_NODE = '/env/node' }, function()
      without_env({ 'DSH_NVIM_BRIDGE' }, function()
        local fresh = fresh_setup(nil)
        local resolved = fresh.config()
        check_true(resolved.bridge_entry ~= nil)
        check_true(resolved.bridge_entry:find('src/runtime/startup.ts', 1, true) ~= nil)
        check_eq(resolved.node_cmd, '/env/node')
      end)
    end)
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      local fresh = require('dsh_nvim')
      local resolved = fresh.config()
      check_eq(resolved.bridge_entry, nil)
    end)
  end)

  it('token_urlの実値ではなく有無だけを返す', function()
    without_env({ 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }, function()
      local fresh = fresh_setup({ bridge_entry = 'test/lua/run.lua', token_url = 'http://x/?token=s3cr3t' })
      local resolved = fresh.config()
      check_eq(resolved.token_url, nil)
      check_eq(resolved.has_token_url, true)
      local bare = fresh_setup({ bridge_entry = 'test/lua/run.lua' })
      check_eq(bare.config().has_token_url, false)
    end)
  end)
end)
