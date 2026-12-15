local rpc = require('dsh_nvim.rpc')

local bridge = {}

function bridge.resolve_node(node_cmd)
  if node_cmd ~= nil and node_cmd ~= '' then
    return node_cmd
  end
  local found = vim.fn.exepath('node')
  if found == nil or found == '' then
    return nil
  end
  return found
end

function bridge.build_command(node_cmd, bridge_entry, token_url)
  return { node_cmd, bridge_entry, token_url }
end

function bridge.open(options, on_ready)
  local node_cmd = bridge.resolve_node(options.node_cmd)
  if node_cmd == nil then
    on_ready('dsh-nvim: node が見つかりません。setup({ node_cmd = "..." }) か環境変数 DSH_NVIM_NODE を設定してください')
    return
  end
  local cmd = bridge.build_command(node_cmd, options.bridge_entry, options.token_url)
  local handle, start_error = rpc.start({
    cmd = cmd,
    on_notification = options.on_notification,
    on_log = options.on_log,
    on_exit = options.on_exit,
    spawn = options.spawn,
  })
  if handle == nil then
    on_ready(start_error or 'dsh-nvim: bridge を起動できませんでした')
    return
  end
  handle.request('hello', { client = 'dsh-nvim', version = 1 }, function(err, result)
    if err ~= nil then
      handle.close()
      on_ready('dsh-nvim: hello に失敗しました: ' .. err.message)
      return
    end
    if type(result) ~= 'table' or result.version ~= 1 then
      handle.close()
      on_ready('dsh-nvim: wire version が合いません')
      return
    end
    on_ready(nil, handle)
  end)
end

return bridge
