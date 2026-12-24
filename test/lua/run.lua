package.path = './lua/?.lua;./lua/?/init.lua;./test/lua/?.lua;' .. package.path

local failures = 0
local count = 0

function describe(name, fn)
  print('## ' .. name)
  fn()
end

function it(name, fn)
  count = count + 1
  local ok, err = pcall(fn)
  if ok then
    print('  ok ' .. name)
  else
    failures = failures + 1
    print('  NG ' .. name .. ': ' .. tostring(err))
  end
end

local function deep_equal(left, right, seen)
  if left == right then
    return true
  end
  if type(left) ~= 'table' or type(right) ~= 'table' then
    return false
  end
  seen = seen or {}
  if seen[left] then
    return true
  end
  seen[left] = true
  for key, value in pairs(left) do
    if not deep_equal(value, right[key], seen) then
      return false
    end
  end
  for key in pairs(right) do
    if left[key] == nil then
      return false
    end
  end
  return true
end

local function show(value)
  if type(value) == 'table' then
    local parts = {}
    for key, member in pairs(value) do
      parts[#parts + 1] = tostring(key) .. '=' .. show(member)
    end
    return '{' .. table.concat(parts, ',') .. '}'
  end
  return tostring(value)
end

function check_eq(actual, expected)
  if not deep_equal(actual, expected) then
    error('expected ' .. show(expected) .. ' but got ' .. show(actual), 2)
  end
end

function check_true(value)
  if not value then
    error('expected truthy but got ' .. show(value), 2)
  end
end

require('health_spec')
require('metrics_spec')
require('codec_spec')
require('state_spec')
require('rpc_spec')
require('interaction_spec')
require('bridge_spec')
require('float_spec')
require('init_spec')
require('chat_spec')
require('statusline_spec')
require('commands_spec')
require('menu_spec')
require('activity_view_spec')
require('activity_output_spec')
require('activity_spec')
require('neotree_spec')
require('ui_config_spec')
require('clock_spec')
require('ui_spec')
require('icons_spec')
require('highlights_spec')

print('specs: ' .. count .. ' failures: ' .. failures)
if failures > 0 then
  os.exit(1)
end
