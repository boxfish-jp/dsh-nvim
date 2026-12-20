local ui = require('dsh_nvim.ui')

local menu = {}

local COMMAND_PREFIX = 'Dsh'
local SELF = 'DshMenu'

function menu.entries()
  local entries = {}
  for name, command in pairs(vim.api.nvim_get_commands({})) do
    if name:sub(1, #COMMAND_PREFIX) == COMMAND_PREFIX and name ~= SELF then
      entries[#entries + 1] = {
        name = name,
        desc = type(command.definition) == 'string' and command.definition or '',
        nargs = tostring(command.nargs or '0'),
      }
    end
  end
  table.sort(entries, function(left, right)
    return left.name < right.name
  end)
  return entries
end

function menu.execute(line)
  vim.cmd(line)
end

local function run(entry, args)
  local line = ':' .. entry.name
  if args ~= nil and args ~= '' then
    line = line .. ' ' .. args
  end
  menu.execute(line)
end

function menu.open()
  local entries = menu.entries()
  if #entries == 0 then
    ui.show_warn('DSH コマンドがありません')
    return
  end
  ui.select(entries, {
    prompt = 'dsh command:',
    format_item = function(entry)
      return ':' .. entry.name
    end,
    render_item = function(entry)
      return { text = entry.name, detail = entry.desc }
    end,
  }, function(entry)
    if entry == nil then
      return
    end
    if entry.nargs == '0' then
      run(entry)
      return
    end
    ui.input({ prompt = ':' .. entry.name .. ' ' }, function(text)
      if text == nil then
        return
      end
      run(entry, text)
    end)
  end)
end

return menu
