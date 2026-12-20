require('dsh_nvim.highlights')

local function restore_hl(name, saved)
  saved.default = nil
  vim.api.nvim_set_hl(0, name, saved)
end

describe('highlights', function()
  it('DshNvimのグループを定義する', function()
    for _, group in ipairs({
      'DshNvimFloatNormal',
      'DshNvimFloatBorder',
      'DshNvimFloatTitle',
      'DshNvimFloatFooter',
      'DshNvimPickerTitle',
      'DshNvimPickerIcon',
      'DshNvimPickerDetail',
      'DshNvimInputTitle',
      'DshNvimWinbarTitle',
      'DshNvimWinbarModel',
      'DshNvimWinbarPermission',
      'DshNvimStatusBusy',
      'DshNvimStatusIdle',
      'DshNvimStatusError',
      'DshNvimStatusContext',
      'DshNvimStatusSpeed',
      'DshNvimToolHeader',
      'DshNvimToolRunning',
      'DshNvimToolDone',
      'DshNvimToolError',
      'DshNvimNoticeInfo',
      'DshNvimNoticeWarn',
      'DshNvimNoticeError',
      'DshNvimPanelTitle',
      'DshNvimPanelQuestion',
      'DshNvimPanelDetail',
      'DshNvimPanelError',
      'DshNvimThinking',
      'DshNvimStreaming',
    }) do
      check_eq(vim.fn.hlexists(group), 1)
    end
  end)

  it('標準グループへlinkする', function()
    local function resolved(name)
      return vim.fn.synIDtrans(vim.fn.hlID(name))
    end
    check_eq(resolved('DshNvimFloatNormal'), resolved('NormalFloat'))
    check_eq(resolved('DshNvimFloatBorder'), resolved('FloatBorder'))
    check_eq(resolved('DshNvimStatusBusy'), resolved('DiagnosticWarn'))
    check_eq(resolved('DshNvimStatusIdle'), resolved('DiagnosticOk'))
    check_eq(resolved('DshNvimStatusError'), resolved('DiagnosticError'))
    check_eq(resolved('DshNvimPickerSelected'), resolved('PmenuSel'))
  end)

  it('既にあるユーザー定義をdefaultで上書きしない', function()
    local marker = 0x123456
    local saved_text_hl = vim.api.nvim_get_hl(0, { name = 'DshNvimUserText' })
    local saved_module = package.loaded['dsh_nvim.highlights']
    vim.api.nvim_set_hl(0, 'DshNvimUserText', { fg = marker })
    package.loaded['dsh_nvim.highlights'] = nil
    require('dsh_nvim.highlights')
    package.loaded['dsh_nvim.highlights'] = saved_module
    check_eq(vim.api.nvim_get_hl(0, { name = 'DshNvimUserText' }).fg, marker)
    restore_hl('DshNvimUserText', saved_text_hl)
  end)

  it('ColorSchemeでサインと文字の色を揃え直す', function()
    local saved_info = vim.api.nvim_get_hl(0, { name = 'DiagnosticInfo' })
    vim.api.nvim_set_hl(0, 'DiagnosticInfo', { fg = 0x123456 })
    vim.cmd('doautocmd ColorScheme')
    check_eq(vim.api.nvim_get_hl(0, { name = 'DshNvimUserText' }).fg, 0x123456)
    check_eq(vim.api.nvim_get_hl(0, { name = 'DshNvimUserSign', link = false }).fg, 0x123456)
    restore_hl('DiagnosticInfo', saved_info)
    vim.cmd('doautocmd ColorScheme')
    check_eq(
      vim.api.nvim_get_hl(0, { name = 'DshNvimUserText' }).fg,
      vim.api.nvim_get_hl(0, { name = 'DshNvimUserSign', link = false }).fg
    )
  end)

  it('色の無い候補をアクセントに選ばない', function()
    local saved_info = vim.api.nvim_get_hl(0, { name = 'DiagnosticInfo' })
    vim.api.nvim_set_hl(0, 'DiagnosticInfo', {})
    vim.cmd('doautocmd ColorScheme')
    local sign_fg = vim.api.nvim_get_hl(0, { name = 'DshNvimUserSign', link = false }).fg
    local warn_fg = vim.api.nvim_get_hl(0, { name = 'DiagnosticWarn', link = false }).fg
    restore_hl('DiagnosticInfo', saved_info)
    vim.cmd('doautocmd ColorScheme')
    vim.api.nvim_del_augroup_by_name('dsh_nvim_user_highlights')
    check_true(sign_fg ~= nil)
    check_eq(sign_fg, warn_fg)
  end)
end)
