local icons = require('dsh_nvim.icons')

describe('icons', function()
  local function with_nerd_font(value, fn)
    local saved = vim.g.have_nerd_font
    vim.g.have_nerd_font = value
    local ok, err = pcall(fn)
    vim.g.have_nerd_font = saved
    if not ok then
      error(err, 2)
    end
  end

  it('have_nerd_fontがtrueのときだけ有効にする', function()
    with_nerd_font(true, function()
      check_eq(icons.enabled(), true)
    end)
    with_nerd_font(false, function()
      check_eq(icons.enabled(), false)
    end)
    with_nerd_font(nil, function()
      check_eq(icons.enabled(), false)
    end)
  end)

  it('無効時は現行の文字を返す', function()
    with_nerd_font(nil, function()
      check_eq(icons.get('session_pending'), '!')
      check_eq(icons.get('session_question'), '?')
      check_eq(icons.get('session_busy'), '⠋')
      check_eq(icons.get('session_unread'), '●')
      check_eq(icons.get('session_idle'), '○')
      check_eq(icons.get('approval'), '')
    end)
  end)

  it('有効時はNerd Fontのグリフを返す', function()
    with_nerd_font(true, function()
      check_eq(icons.get('session_pending'), vim.fn.nr2char(0xf12a))
      check_eq(icons.get('session_busy'), vim.fn.nr2char(0xf110))
      check_eq(icons.get('session_unread'), vim.fn.nr2char(0xf111))
      check_eq(icons.get('session_idle'), vim.fn.nr2char(0xf10c))
      check_true(icons.get('approval') ~= '')
    end)
  end)

  it('知らない名前は空文字にする', function()
    with_nerd_font(true, function()
      check_eq(icons.get('unknown'), '')
    end)
  end)

  it('セッション状態のアイコンとハイライトを返す', function()
    with_nerd_font(nil, function()
      check_eq(icons.session_status({ pending_icon = '!' }), {
        text = '!',
        highlight = 'DshNvimSessionPending',
      })
      check_eq(icons.session_status({ pending_icon = '?' }), {
        text = '?',
        highlight = 'DshNvimSessionPending',
      })
      check_eq(icons.session_status({ status = 'busy' }), {
        text = '⠋',
        highlight = 'DshNvimSessionBusy',
      })
      check_eq(icons.session_status({ status = 'idle', unread = true }), {
        text = '●',
        highlight = 'DshNvimSessionUnread',
      })
      check_eq(icons.session_status({ status = 'idle' }), {
        text = '○',
        highlight = 'DshNvimSessionIdle',
      })
    end)
    with_nerd_font(true, function()
      check_eq(icons.session_status({ status = 'busy' }), {
        text = vim.fn.nr2char(0xf110),
        highlight = 'DshNvimSessionBusy',
      })
    end)
  end)
  it('印の優先順位を承認・質問・実行中・未読・待機の順にする', function()
    with_nerd_font(nil, function()
      check_eq(icons.session_status({ pending_icon = '!', status = 'busy', unread = true }).text, '!')
      check_eq(icons.session_status({ pending_icon = '?', status = 'busy', unread = true }).text, '?')
      check_eq(icons.session_status({ status = 'busy', unread = true }).text, '⠋')
      check_eq(icons.session_status({ status = 'idle', unread = true }).text, '●')
      check_eq(icons.session_status({ status = 'idle' }).text, '○')
    end)
  end)
end)
