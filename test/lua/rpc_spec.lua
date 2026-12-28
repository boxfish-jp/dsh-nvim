local codec = require('dsh_nvim.codec')
local rpc = require('dsh_nvim.rpc')

local function fake_factory()
  local captured = { cmd = nil, callbacks = nil, sent = {}, stopped = false, send_ok = true }
  local function spawn(cmd, callbacks)
    captured.cmd = cmd
    captured.callbacks = callbacks
    return {
      send = function(line)
        captured.sent[#captured.sent + 1] = line
        return captured.send_ok
      end,
      stop = function()
        captured.stopped = true
      end,
    }
  end
  return spawn, captured
end

local function start_fake(extra)
  local spawn, captured = fake_factory()
  local notifications = {}
  local logs = {}
  local exits = {}
  local options = {
    node_cmd = 'node',
    bridge_entry = 'entry',
    token_url = 'url',
    spawn = spawn,
    on_notification = function(method, params)
      notifications[#notifications + 1] = { method = method, params = params }
    end,
    on_log = function(chunk)
      logs[#logs + 1] = chunk
    end,
    on_exit = function(code)
      exits[#exits + 1] = code
    end,
  }
  for key, value in pairs(extra or {}) do
    options[key] = value
  end
  local handle, err = rpc.start(options)
  return handle, err, captured, notifications, logs, exits
end

describe('rpc roundtrip', function()
  it('resultで解決する', function()
    local handle, _, captured = start_fake()
    local got_err, got_result = 'pending', nil
    handle.request('sessions.list', nil, function(call_err, result)
      got_err, got_result = call_err, result
    end)
    check_eq(#captured.sent, 1)
    captured.callbacks.on_data('{"kind":"response","id":1,"result":{"sessions":[]}}\n')
    check_eq(got_err, nil)
    check_eq(got_result, { sessions = {} })
  end)
  it('errorで解決する', function()
    local handle, _, captured = start_fake()
    local got_err = nil
    handle.request('sessions.list', nil, function(call_err)
      got_err = call_err
    end)
    captured.callbacks.on_data('{"kind":"response","id":1,"error":{"code":-32601,"message":"nope"}}\n')
    check_eq(got_err, { code = -32601, message = 'nope' })
  end)
  it('未知idの応答を無視する', function()
    local handle, _, captured = start_fake()
    local called = false
    handle.request('sessions.list', nil, function()
      called = true
    end)
    captured.callbacks.on_data('{"kind":"response","id":9,"result":{}}\n')
    check_eq(called, false)
  end)
  it('同一idの応答を繰り返してもcallbackを1回しか呼ばない', function()
    local handle, _, captured = start_fake()
    local calls = 0
    local got_err = 'pending'
    local got_result = nil
    handle.request('sessions.list', nil, function(call_err, result)
      calls = calls + 1
      got_err, got_result = call_err, result
    end)
    captured.callbacks.on_data('{"kind":"response","id":1,"result":{"sessions":[]}}\n')
    captured.callbacks.on_data('{"kind":"response","id":1,"error":{"code":-32601,"message":"late"}}\n')
    check_eq(calls, 1)
    check_eq(got_err, nil)
    check_eq(got_result, { sessions = {} })
  end)
  it('壊れた行を捨てて続ける', function()
    local _, _, captured, notifications = start_fake()
    captured.callbacks.on_data('oops\n{"kind":"notification","method":"log","params":{}}\n')
    check_eq(#notifications, 1)
    check_eq(notifications[1].method, 'log')
  end)
  it('分割受信を結合する', function()
    local handle, _, captured = start_fake()
    local got_result = nil
    handle.request('hello', { client = 'c', version = 2 }, function(_, result)
      got_result = result
    end)
    captured.callbacks.on_data('{"kind":"response","id":1,"res')
    check_eq(got_result, nil)
    captured.callbacks.on_data('ult":{"version":2}}\n')
    check_eq(got_result, { version = 2 })
  end)
  it('大きな1行の分割受信でも解決する', function()
    local handle, _, captured = start_fake()
    local got_result = nil
    handle.request('hello', nil, function(_, result)
      got_result = result
    end)
    local payload = string.rep('x', 2 * 1024 * 1024)
    local line = codec.encode_line({ kind = 'response', id = 1, result = { text = payload } })
    local chunk_size = 64 * 1024
    for start = 1, #line, chunk_size do
      captured.callbacks.on_data(line:sub(start, math.min(start + chunk_size - 1, #line)))
    end
    check_true(got_result ~= nil)
    check_eq(#got_result.text, #payload)
    check_eq(got_result.text, payload)
  end)
  it('通知を配送する', function()
    local _, _, captured, notifications = start_fake()
    captured.callbacks.on_data('{"kind":"notification","method":"session.state","params":{"status":"busy"}}\n')
    check_eq(notifications, { { method = 'session.state', params = { status = 'busy' } } })
  end)
  it('送信失敗で待機を落とす', function()
    local spawn, captured = fake_factory()
    captured.send_ok = false
    local options = { node_cmd = 'node', bridge_entry = 'e', token_url = 'u', spawn = spawn }
    local handle = rpc.start(options)
    local got_err = nil
    handle.request('sessions.list', nil, function(call_err)
      got_err = call_err
    end)
    check_eq(got_err.code, -32603)
  end)
end)

describe('rpc close', function()
  it('待機を落として止める', function()
    local handle, _, captured = start_fake()
    local got_err = nil
    handle.request('sessions.list', nil, function(call_err)
      got_err = call_err
    end)
    handle.close()
    check_eq(got_err.code, -32603)
    check_eq(captured.stopped, true)
  end)
  it('終了で待機を落とす', function()
    local got_exits = {}
    local handle, _, captured = start_fake({
      on_exit = function(code)
        got_exits[#got_exits + 1] = code
      end,
    })
    local got_err = nil
    handle.request('sessions.list', nil, function(call_err)
      got_err = call_err
    end)
    captured.callbacks.on_exit(1)
    check_eq(got_err.code, -32603)
    check_eq(got_exits, { 1 })
  end)
  it('node無しを分かりやすく落とす', function()
    local saved = vim.fn.exepath
    vim.fn.exepath = function()
      return ''
    end
    local handle, err = rpc.start({ bridge_entry = 'e', token_url = 'u' })
    vim.fn.exepath = saved
    check_eq(handle, nil)
    check_true(err:find('node') ~= nil)
  end)
  it('閉じた後の要求を失敗で返す', function()
    local handle = start_fake()
    handle.close()
    local got_err = nil
    handle.request('sessions.list', nil, function(call_err)
      got_err = call_err
    end)
    check_eq(got_err.code, -32603)
  end)
  it('閉じた後の要求はcallbackなしでも落ちない', function()
    local handle = start_fake()
    handle.close()
    handle.request('sessions.list', nil, nil)
  end)
end)
