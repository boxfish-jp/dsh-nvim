local codec = {}

codec.null = vim.NIL

function codec.encode_line(value)
  return vim.json.encode(value) .. '\n'
end

function codec.decode_line(line)
  local body = line
  if body:sub(-1) == '\r' then
    body = body:sub(1, -2)
  end
  if body:match('^%s*$') then
    return { kind = 'empty' }
  end
  local ok, value = pcall(vim.json.decode, body)
  if not ok then
    return { kind = 'invalid', raw = line }
  end
  return { kind = 'value', value = value }
end

function codec.split_buffer(buffered, chunk)
  local parts = {}
  for index = 1, #buffered do
    parts[index] = buffered[index]
  end
  local lines = {}
  local start = 1
  while true do
    local stop = chunk:find('\n', start, true)
    if stop == nil then
      break
    end
    parts[#parts + 1] = chunk:sub(start, stop - 1)
    lines[#lines + 1] = table.concat(parts)
    parts = {}
    start = stop + 1
  end
  if start <= #chunk then
    parts[#parts + 1] = chunk:sub(start)
  end
  return lines, parts
end

local function is_id(value)
  return type(value) == 'string' or type(value) == 'number'
end

local function is_non_empty_string(value)
  return type(value) == 'string' and value ~= ''
end

local function is_wire_error(value)
  return type(value) == 'table' and type(value.code) == 'number' and type(value.message) == 'string'
end

function codec.parse_line(line)
  local decoded = codec.decode_line(line)
  if decoded.kind ~= 'value' then
    return decoded
  end
  local value = decoded.value
  if type(value) ~= 'table' then
    return { kind = 'invalid', code = -32600, raw = line }
  end
  if value.kind == 'response' then
    if not is_id(value.id) then
      return { kind = 'invalid', code = -32600, raw = line }
    end
    local has_result = value.result ~= nil
    local has_error = value.error ~= nil
    if has_result == has_error then
      return { kind = 'invalid', code = -32600, raw = line }
    end
    if has_error then
      if not is_wire_error(value.error) then
        return { kind = 'invalid', code = -32600, raw = line }
      end
      return { kind = 'response', id = value.id, error = value.error }
    end
    return { kind = 'response', id = value.id, result = value.result }
  end
  if value.kind == 'notification' then
    if not is_non_empty_string(value.method) then
      return { kind = 'invalid', code = -32600, raw = line }
    end
    if value.id ~= nil then
      return { kind = 'invalid', code = -32600, raw = line }
    end
    if value.params == nil then
      return { kind = 'notification', method = value.method }
    end
    return { kind = 'notification', method = value.method, params = value.params }
  end
  return { kind = 'invalid', code = -32600, raw = line }
end

function codec.make_request(id, method, params)
  if not is_id(id) then
    error('request id must be a string or number')
  end
  if not is_non_empty_string(method) then
    error('method must be a non-empty string')
  end
  if params == nil then
    return codec.encode_line({ jsonrpc = '2.0', id = id, method = method })
  end
  return codec.encode_line({ jsonrpc = '2.0', id = id, method = method, params = params })
end

function codec.make_notification(method, params)
  if not is_non_empty_string(method) then
    error('method must be a non-empty string')
  end
  if params == nil then
    return codec.encode_line({ jsonrpc = '2.0', method = method })
  end
  return codec.encode_line({ jsonrpc = '2.0', method = method, params = params })
end

return codec
