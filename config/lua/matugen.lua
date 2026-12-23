local M = {}

local COLORS = {
  base00 = '#131318',
  base01 = '#1f1f24',
  base02 = '#2a292f',
  base03 = '#908f9c',
  base04 = '#c7c5d2',
  base05 = '#e4e1e8',
  base06 = '#e4e1e8',
  base07 = '#e4e1e8',
  base08 = '#ffb4ab',
  base09 = '#ffbcef',
  base0A = '#c2c4e7',
  base0B = '#cacdff',
  base0C = '#fcadeb',
  base0D = '#bdc2ff',
  base0E = '#c2c4e7',
  base0F = '#e0e0ff',
}

function M.setup()
  require('base16-colorscheme').setup(COLORS)
  vim.api.nvim_set_hl(0, 'DiagnosticOk', { fg = COLORS.base0B })
  vim.g.transparent_enabled = true
  local transparent = require('transparent')
  transparent.clear()
end

if _G.__matugen_signal then
  _G.__matugen_signal:stop()
  _G.__matugen_signal:close()
end

local signal = vim.uv.new_signal()
_G.__matugen_signal = signal
signal:start(
  'sigusr1',
  vim.schedule_wrap(function()
    package.loaded['matugen'] = nil
    require('matugen').setup()
  end)
)

M.setup()

return M
