local highlights = require('dsh_nvim.highlights')

local icons = {}

local GLYPHS = {
  session_pending = { nerd = 0xf12a, plain = '!' },
  session_question = { nerd = 0xf128, plain = '?' },
  session_busy = { nerd = 0xf110, plain = '⠋' },
  session_unread = { nerd = 0xf111, plain = '●' },
  session_idle = { nerd = 0xf10c, plain = '○' },
  approval = { nerd = 0xf132, plain = '' },
  question = { nerd = 0xf128, plain = '' },
}

function icons.enabled()
  return vim.g.have_nerd_font == true
end

function icons.get(name)
  local glyph = GLYPHS[name]
  if glyph == nil then
    return ''
  end
  if icons.enabled() and glyph.nerd ~= nil then
    return vim.fn.nr2char(glyph.nerd)
  end
  return glyph.plain or ''
end

function icons.session_status(session)
  if type(session) ~= 'table' then
    return { text = icons.get('session_idle'), highlight = highlights.groups.session_idle }
  end
  if session.pending_icon == '!' then
    return { text = icons.get('session_pending'), highlight = highlights.groups.session_pending }
  end
  if session.pending_icon == '?' then
    return { text = icons.get('session_question'), highlight = highlights.groups.session_pending }
  end
  if session.status == 'busy' then
    return { text = icons.get('session_busy'), highlight = highlights.groups.session_busy }
  end
  if session.unread == true then
    return { text = icons.get('session_unread'), highlight = highlights.groups.session_unread }
  end
  return { text = icons.get('session_idle'), highlight = highlights.groups.session_idle }
end

return icons
