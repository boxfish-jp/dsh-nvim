local highlights = {}

local GROUP_NAMES = {
  float_normal = 'DshNvimFloatNormal',
  float_border = 'DshNvimFloatBorder',
  float_title = 'DshNvimFloatTitle',
  float_footer = 'DshNvimFloatFooter',
  picker_normal = 'DshNvimPickerNormal',
  picker_border = 'DshNvimPickerBorder',
  picker_title = 'DshNvimPickerTitle',
  picker_footer = 'DshNvimPickerFooter',
  picker_icon = 'DshNvimPickerIcon',
  picker_detail = 'DshNvimPickerDetail',
  picker_empty = 'DshNvimPickerEmpty',
  picker_selected = 'DshNvimPickerSelected',
  input_normal = 'DshNvimInputNormal',
  input_border = 'DshNvimInputBorder',
  input_title = 'DshNvimInputTitle',
  winbar_normal = 'DshNvimWinbarNormal',
  winbar_brand = 'DshNvimWinbarBrand',
  winbar_title = 'DshNvimWinbarTitle',
  history_cursor = 'DshNvimHistoryCursor',
  history_statusline = 'DshNvimHistoryStatusLine',
  status_normal = 'DshNvimStatusNormal',
  status_busy = 'DshNvimStatusBusy',
  status_idle = 'DshNvimStatusIdle',
  status_error = 'DshNvimStatusError',
  status_unknown = 'DshNvimStatusUnknown',
  status_context = 'DshNvimStatusContext',
  status_speed = 'DshNvimStatusSpeed',
  session_pending = 'DshNvimSessionPending',
  session_busy = 'DshNvimSessionBusy',
  session_idle = 'DshNvimSessionIdle',
  tool_header = 'DshNvimToolHeader',
  tool_running = 'DshNvimToolRunning',
  tool_done = 'DshNvimToolDone',
  tool_error = 'DshNvimToolError',
  notice_info = 'DshNvimNoticeInfo',
  notice_warn = 'DshNvimNoticeWarn',
  notice_error = 'DshNvimNoticeError',
  panel_title = 'DshNvimPanelTitle',
  panel_question = 'DshNvimPanelQuestion',
  panel_option = 'DshNvimPanelOption',
  panel_selected = 'DshNvimPanelSelected',
  panel_detail = 'DshNvimPanelDetail',
  panel_error = 'DshNvimPanelError',
  panel_footer = 'DshNvimPanelFooter',
  thinking = 'DshNvimThinking',
  streaming = 'DshNvimStreaming',
}

local LINKS = {
  float_normal = 'NormalFloat',
  float_border = 'FloatBorder',
  float_title = 'Title',
  float_footer = 'Comment',
  picker_normal = 'NormalFloat',
  picker_border = 'FloatBorder',
  picker_title = 'Title',
  picker_footer = 'Comment',
  picker_icon = 'Special',
  picker_detail = 'Comment',
  picker_empty = 'Comment',
  picker_selected = 'PmenuSel',
  input_normal = 'NormalFloat',
  input_border = 'FloatBorder',
  input_title = 'Title',
  winbar_normal = 'WinBar',
  winbar_brand = 'Comment',
  winbar_title = 'Title',
  history_cursor = 'Normal',
  history_statusline = 'Normal',
  status_normal = 'StatusLine',
  status_busy = 'DiagnosticWarn',
  status_idle = 'DiagnosticOk',
  status_error = 'DiagnosticError',
  status_unknown = 'Comment',
  status_context = 'Comment',
  status_speed = 'Comment',
  session_pending = 'DiagnosticWarn',
  session_busy = 'DiagnosticOk',
  session_idle = 'Comment',
  tool_header = 'Title',
  tool_running = 'DiagnosticWarn',
  tool_done = 'DiagnosticOk',
  tool_error = 'DiagnosticError',
  notice_info = 'DiagnosticInfo',
  notice_warn = 'DiagnosticWarn',
  notice_error = 'DiagnosticError',
  panel_title = 'Title',
  panel_question = 'Title',
  panel_option = 'Identifier',
  panel_selected = 'PmenuSel',
  panel_detail = 'Comment',
  panel_error = 'DiagnosticError',
  panel_footer = 'Comment',
  thinking = { link = 'Comment', italic = true },
  streaming = { link = 'Comment', italic = true },
}

highlights.groups = GROUP_NAMES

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

local function options_for(source)
  if type(source) ~= 'table' then
    return { link = source }
  end
  local options = {}
  for key, value in pairs(source) do
    if key ~= 'link' then
      options[key] = value
    end
  end
  if source.link ~= nil then
    local linked = vim.api.nvim_get_hl(0, { name = source.link, link = false })
    options.fg = options.fg or linked.fg
    options.ctermfg = options.ctermfg or linked.ctermfg
    options.bg = options.bg or linked.bg
    options.ctermbg = options.ctermbg or linked.ctermbg
  end
  return options
end

local applied = {}

local function apply_ui_highlights(force)
  for key, name in pairs(GROUP_NAMES) do
    local source = LINKS[key]
    local options = options_for(source)
    local applied_now = false
    if not force then
      options.default = true
      applied_now = vim.fn.hlexists(name) == 0
    elseif type(source) ~= 'table' then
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
