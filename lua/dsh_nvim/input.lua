local float = require('dsh_nvim.float')
local highlights = require('dsh_nvim.highlights')
local snacks = require('dsh_nvim.snacks')

local input = {}

local PROMPT_NAME = 'dsh-nvim-prompt'

function input.open(opts, on_confirm)
  opts = opts or {}
  local snacks_input = snacks.input()
  if snacks_input ~= nil then
    snacks_input(opts, on_confirm)
    return
  end
  local default = type(opts.default) == 'string' and opts.default or ''
  local prompt = type(opts.prompt) == 'string' and opts.prompt or 'input:'
  local width = math.min(math.max(40, vim.fn.strdisplaywidth(default) + 10), vim.o.columns - 4)
  local finished = false
  local handle
  local function current_text()
    return table.concat(vim.api.nvim_buf_get_lines(handle.buf, 0, -1, false), '\n')
  end
  local function finish(text)
    if finished then
      return
    end
    finished = true
    pcall(vim.cmd, 'stopinsert')
    handle.close()
    on_confirm(text)
  end
  handle = float.open({
    lines = { default },
    title = ' ' .. prompt .. ' ',
    footer = ' <CR> 確定  <Esc> キャンセル ',
    name = PROMPT_NAME,
    width = width,
    height = 1,
    close_keys = {},
    win_options = { wrap = false },
    on_close = function()
      finish(nil)
    end,
    highlights = {
      Normal = highlights.groups.input_normal,
      FloatBorder = highlights.groups.input_border,
      FloatTitle = highlights.groups.input_title,
    },
    keys = {
      {
        mode = { 'n', 'i' },
        lhs = '<CR>',
        callback = function()
          finish(current_text())
        end,
      },
      {
        mode = { 'n', 'i' },
        lhs = '<Esc>',
        callback = function()
          finish(nil)
        end,
      },
      {
        mode = { 'n', 'i' },
        lhs = '<C-c>',
        callback = function()
          finish(nil)
        end,
      },
    },
  })
  vim.api.nvim_set_option_value('modifiable', true, { buf = handle.buf })
  vim.api.nvim_win_set_cursor(handle.win, { 1, #default })
  vim.cmd('startinsert!')
end

return input
