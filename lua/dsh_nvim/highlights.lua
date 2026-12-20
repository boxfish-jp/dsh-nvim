local highlights = {}

local SPECS = {
  float_normal = { name = 'DshNvimFloatNormal', link = 'NormalFloat' },
  float_border = { name = 'DshNvimFloatBorder', link = 'FloatBorder' },
  float_title = { name = 'DshNvimFloatTitle', link = 'Title' },
  float_footer = { name = 'DshNvimFloatFooter', link = 'Comment' },
  picker_normal = { name = 'DshNvimPickerNormal', link = 'NormalFloat' },
  picker_border = { name = 'DshNvimPickerBorder', link = 'FloatBorder' },
  picker_title = { name = 'DshNvimPickerTitle', link = 'Title' },
  picker_footer = { name = 'DshNvimPickerFooter', link = 'Comment' },
  picker_icon = { name = 'DshNvimPickerIcon', link = 'Special' },
  picker_detail = { name = 'DshNvimPickerDetail', link = 'Comment' },
  picker_empty = { name = 'DshNvimPickerEmpty', link = 'Comment' },
  picker_selected = { name = 'DshNvimPickerSelected', link = 'PmenuSel' },
  input_normal = { name = 'DshNvimInputNormal', link = 'NormalFloat' },
  input_border = { name = 'DshNvimInputBorder', link = 'FloatBorder' },
  input_title = { name = 'DshNvimInputTitle', link = 'Title' },
  winbar_normal = { name = 'DshNvimWinbarNormal', link = 'WinBar' },
  winbar_brand = { name = 'DshNvimWinbarBrand', link = 'Comment' },
  winbar_title = { name = 'DshNvimWinbarTitle', link = 'Title' },
  history_cursor = { name = 'DshNvimHistoryCursor', link = 'Normal' },
  history_statusline = { name = 'DshNvimHistoryStatusLine', link = 'Normal' },
  status_normal = { name = 'DshNvimStatusNormal', link = 'StatusLine' },
  status_busy = { name = 'DshNvimStatusBusy', link = 'DiagnosticWarn' },
  status_idle = { name = 'DshNvimStatusIdle', link = 'DiagnosticOk' },
  status_error = { name = 'DshNvimStatusError', link = 'DiagnosticError' },
  status_unknown = { name = 'DshNvimStatusUnknown', link = 'Comment' },
  status_context = { name = 'DshNvimStatusContext', link = 'Comment' },
  status_speed = { name = 'DshNvimStatusSpeed', link = 'Comment' },
  session_pending = { name = 'DshNvimSessionPending', link = 'DiagnosticWarn' },
  session_busy = { name = 'DshNvimSessionBusy', link = 'DiagnosticOk' },
  session_idle = { name = 'DshNvimSessionIdle', link = 'Comment' },
  tool_header = { name = 'DshNvimToolHeader', link = 'Title' },
  tool_running = { name = 'DshNvimToolRunning', link = 'DiagnosticWarn' },
  tool_done = { name = 'DshNvimToolDone', link = 'DiagnosticOk' },
  tool_error = { name = 'DshNvimToolError', link = 'DiagnosticError' },
  notice_info = { name = 'DshNvimNoticeInfo', link = 'DiagnosticInfo' },
  notice_warn = { name = 'DshNvimNoticeWarn', link = 'DiagnosticWarn' },
  notice_error = { name = 'DshNvimNoticeError', link = 'DiagnosticError' },
  panel_title = { name = 'DshNvimPanelTitle', link = 'Title' },
  panel_question = { name = 'DshNvimPanelQuestion', link = 'Title' },
  panel_option = { name = 'DshNvimPanelOption', link = 'Identifier' },
  panel_selected = { name = 'DshNvimPanelSelected', link = 'PmenuSel' },
  panel_detail = { name = 'DshNvimPanelDetail', link = 'Comment' },
  panel_error = { name = 'DshNvimPanelError', link = 'DiagnosticError' },
  panel_footer = { name = 'DshNvimPanelFooter', link = 'Comment' },
  thinking = { name = 'DshNvimThinking', link = 'Comment', opts = { italic = true } },
  streaming = { name = 'DshNvimStreaming', link = 'Comment', opts = { italic = true } },
}

highlights.groups = {}
for key, spec in pairs(SPECS) do
  highlights.groups[key] = spec.name
end

local USER_SIGN_GROUP = 'DshNvimUserSign'
local USER_TEXT_GROUP = 'DshNvimUserText'
local USER_LINE_GROUP = 'DshNvimUserLine'
local USER_ACCENT_CANDIDATES = { 'DiagnosticInfo', 'DiagnosticWarn', 'DiagnosticError' }

highlights.user_sign_group = USER_SIGN_GROUP
highlights.user_text_group = USER_TEXT_GROUP

local function resolved_hl(name)
  if vim.fn.hlexists(name) == 0 then
    return {}
  end
  return vim.api.nvim_get_hl(0, { name = name, link = false })
end

local function resolved_fg(name)
  local hl = resolved_hl(name)
  return hl.fg or hl.ctermfg
end

local function choose_user_accent()
  local inline_code_fg = resolved_fg('@markup.raw')
  local first_with_color = nil
  for _, candidate in ipairs(USER_ACCENT_CANDIDATES) do
    local candidate_fg = resolved_fg(candidate)
    if candidate_fg ~= nil then
      first_with_color = first_with_color or candidate
      if candidate_fg ~= inline_code_fg then
        return candidate
      end
    end
  end
  return first_with_color or USER_ACCENT_CANDIDATES[1]
end

local function apply_user_highlights(default)
  vim.api.nvim_set_hl(0, USER_LINE_GROUP, { link = 'CursorLine', default = true })
  local accent = choose_user_accent()
  local accent_hl = resolved_hl(accent)
  local line_hl = resolved_hl(USER_LINE_GROUP)
  local sign_options = { link = accent, default = default }
  local text_options = {
    fg = accent_hl.fg,
    ctermfg = accent_hl.ctermfg,
    bg = line_hl.bg or 'NONE',
    ctermbg = line_hl.ctermbg,
    nocombine = true,
    default = default,
  }
  vim.api.nvim_set_hl(0, USER_SIGN_GROUP, sign_options)
  vim.api.nvim_set_hl(0, USER_TEXT_GROUP, text_options)
end

local function options_for(spec)
  if spec.opts == nil then
    return { link = spec.link }
  end
  local options = vim.deepcopy(spec.opts)
  if spec.link ~= nil then
    local linked = vim.api.nvim_get_hl(0, { name = spec.link, link = false })
    options.fg = options.fg or linked.fg
    options.ctermfg = options.ctermfg or linked.ctermfg
    options.bg = options.bg or linked.bg
    options.ctermbg = options.ctermbg or linked.ctermbg
  end
  return options
end

local applied = {}

local function apply_ui_highlights(force)
  for key, spec in pairs(SPECS) do
    local name = spec.name
    local options = options_for(spec)
    local applied_now = false
    if not force then
      options.default = true
      applied_now = vim.fn.hlexists(name) == 0
    elseif spec.opts == nil then
      options.default = true
    else
      local previous = applied[key]
      local current = vim.api.nvim_get_hl(0, { name = name, link = false })
      if previous ~= nil and current.fg == previous.fg and (current.italic or false) == (previous.italic or false) then
        options.default = false
        applied_now = true
      else
        options.default = true
        applied_now = vim.fn.hlexists(name) == 0
      end
    end
    vim.api.nvim_set_hl(0, name, options)
    if applied_now then
      applied[key] = { fg = options.fg, italic = options.italic }
    end
  end
end

function highlights.apply()
  apply_ui_highlights(true)
  apply_user_highlights(false)
end

apply_ui_highlights(false)
apply_user_highlights(true)

vim.api.nvim_create_autocmd('ColorScheme', {
  group = vim.api.nvim_create_augroup('dsh_nvim_user_highlights', { clear = true }),
  callback = function()
    highlights.apply()
  end,
})

return highlights
