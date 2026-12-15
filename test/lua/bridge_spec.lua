package.loaded['dsh_nvim.rpc'] = nil
package.loaded['dsh_nvim.bridge'] = nil

local fake_responses = {}
local closed_count = 0
local started_options = nil

package.loaded['dsh_nvim.rpc'] = {
  start = function(options)
    started_options = options
    if fake_responses.start_error ~= nil then
      return nil, fake_responses.start_error
    end
    local handle = {
      closed = false,
      requests = {},
    }
    function handle.request(method, params, callback)
      handle.requests[#handle.requests + 1] = { method = method, params = params }
      local scripted = table.remove(fake_responses, 1)
      if scripted ~= nil then
        callback(scripted.err, scripted.result)
      end
    end
    function handle.close()
      handle.closed = true
      closed_count = closed_count + 1
    end
    return handle
  end,
}

local bridge = require('dsh_nvim.bridge')

local function reset_fake(responses)
  fake_responses = responses or {}
  closed_count = 0
  started_options = nil
end

describe('build_command', function()
  it('nodeとentryとurlを並べる', function()
    check_eq(bridge.build_command('node', 'entry', 'url'), { 'node', 'entry', 'url' })
  end)
end)

describe('resolve_node', function()
  it('指定を優先する', function()
    check_eq(bridge.resolve_node('/x/node'), '/x/node')
  end)
end)

describe('bridge open', function()
  it('helloで版を確認して渡す', function()
    reset_fake({ { err = nil, result = { bridge = 'b', dsh = 'd', version = 1 } } })
    local ready_err, ready_handle = nil, nil
    bridge.open({ node_cmd = 'node', bridge_entry = 'e', token_url = 'u' }, function(err, handle)
      ready_err, ready_handle = err, handle
    end)
    check_eq(ready_err, nil)
    check_true(ready_handle ~= nil)
    check_eq(closed_count, 0)
  end)
  it('hello失敗で閉じて落とす', function()
    reset_fake({ { err = { code = -32603, message = 'down' } } })
    local ready_err = nil
    bridge.open({ node_cmd = 'node', bridge_entry = 'e', token_url = 'u' }, function(err)
      ready_err = err
    end)
    check_true(ready_err ~= nil)
    check_eq(closed_count, 1)
  end)
  it('版違いで閉じて落とす', function()
    reset_fake({ { err = nil, result = { bridge = 'b', dsh = 'd', version = 2 } } })
    local ready_err = nil
    bridge.open({ node_cmd = 'node', bridge_entry = 'e', token_url = 'u' }, function(err)
      ready_err = err
    end)
    check_true(ready_err ~= nil)
    check_eq(closed_count, 1)
  end)
  it('起動失敗を伝える', function()
    reset_fake()
    fake_responses.start_error = 'dsh-nvim: bridge を起動できませんでした'
    local ready_err = nil
    bridge.open({ node_cmd = 'node', bridge_entry = 'e', token_url = 'u' }, function(err)
      ready_err = err
    end)
    check_true(ready_err ~= nil)
  end)
  it('nodeが無ければ設定名を含めて伝える', function()
    reset_fake()
    local saved_exepath = vim.fn.exepath
    vim.fn.exepath = function()
      return ''
    end
    local ready_err = nil
    local ok = pcall(function()
      bridge.open({ bridge_entry = 'e', token_url = 'u' }, function(err)
        ready_err = err
      end)
    end)
    vim.fn.exepath = saved_exepath
    check_true(ok)
    check_true(ready_err ~= nil and ready_err:find('node_cmd', 1, true) ~= nil)
    check_true(ready_err:find('DSH_NVIM_NODE', 1, true) ~= nil)
  end)
end)
