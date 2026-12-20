local highlights = require('dsh_nvim.highlights')

local icons = {}

local NERD_GLYPHS = {
  session_pending = 0xf12a,
  session_question = 0xf128,
  session_busy = 0xf111,
  session_idle = 0xf10c,
  approval = 0xf132,
  question = 0xf128,
}

local PLAIN_GLYPHS = {
  session_pending = '!',
  session_question = '?',
  session_busy = '●',
  session_idle = '○',
  approval = '',
  question = '',
}

function icons.enabled()
  return vim.g.have_nerd_font == true
end

function icons.get(name)
  if icons.enabled() then
    local codepoint = NERD_GLYPHS[name]
    if codepoint ~= nil then
      return vim.fn.nr2char(codepoint)
    end
  end
  return PLAIN_GLYPHS[name] or ''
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
  return { text = icons.get('session_idle'), highlight = highlights.groups.session_idle }
end

return icons
