local codec = require('dsh_nvim.codec')

local rpc = {}

local function default_spawn(cmd, callbacks)
  local job = vim.fn.jobstart(cmd, {
    on_stdout = function(_, data)
      callbacks.on_data(table.concat(data, '\n'))
    end,
    on_stderr = function(_, data)
      callbacks.on_log(table.concat(data, '\n'))
    end,
    on_exit = function(_, code)
      callbacks.on_exit(code)
    end,
  })
  return {
    send = function(line)
      return vim.fn.chansend(job, line) > 0
    end,
    stop = function()
      vim.fn.jobstop(job)
    end,
  }
end

local function fail_pending(handle, message)
  for id, callback in pairs(handle.pending) do
    handle.pending[id] = nil
    callback({ code = -32603, message = message })
  end
end

function rpc.start(options)
  local node_cmd = options.node_cmd
  if node_cmd == nil or node_cmd == '' then
    node_cmd = vim.fn.exepath('node')
  end
  if node_cmd == nil or node_cmd == '' then
    return nil, 'dsh-nvim: node が見つかりません。setup({ node_cmd = "..." }) で指定してください'
  end
  local spawn = options.spawn or default_spawn
  local handle = {
    pending = {},
    next_id = 1,
    sender = nil,
    buffer = '',
    on_notification = options.on_notification,
    on_log = options.on_log,
    on_exit = options.on_exit,
  }
  local function receive(lines)
    for _, line in ipairs(lines) do
      local message = codec.parse_line(line)
      if message.kind == 'response' then
        local callback = handle.pending[message.id]
        if callback ~= nil then
          handle.pending[message.id] = nil
          if message.error ~= nil then
            callback(message.error, nil)
          else
            callback(nil, message.result)
          end
        end
      elseif message.kind == 'notification' then
        if handle.on_notification ~= nil then
          handle.on_notification(message.method, message.params)
        end
      end
    end
  end
  handle.sender = spawn(options.cmd, {
    on_data = function(chunk)
      local lines
      lines, handle.buffer = codec.split_buffer(handle.buffer, chunk)
      receive(lines)
    end,
    on_log = function(chunk)
      if handle.on_log ~= nil then
        handle.on_log(chunk)
      end
    end,
    on_exit = function(code)
      fail_pending(handle, 'channel closed')
      if handle.on_exit ~= nil then
        handle.on_exit(code)
      end
    end,
  })
  if handle.sender == nil then
    return nil, 'dsh-nvim: bridge を起動できませんでした'
  end

  function handle.request(method, params, callback)
    if handle.sender == nil then
      if callback ~= nil then
        callback({ code = -32603, message = 'channel closed' }, nil)
      end
      return
    end
    local id = handle.next_id
    handle.next_id = id + 1
    local ok, line = pcall(codec.make_request, id, method, params)
    if not ok then
      if callback ~= nil then
        callback({ code = -32602, message = 'invalid params' }, nil)
      end
      return
    end
    if callback ~= nil then
      handle.pending[id] = callback
    end
    if not handle.sender.send(line) then
      handle.pending[id] = nil
      if callback ~= nil then
        callback({ code = -32603, message = 'channel closed' }, nil)
      end
    end
  end

  function handle.close()
    fail_pending(handle, 'channel closed')
    if handle.sender ~= nil then
      handle.sender.stop()
      handle.sender = nil
    end
  end

  return handle
end

return rpc
