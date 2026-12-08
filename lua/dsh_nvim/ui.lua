local ui = {}

ui.tool_text_lines = 30

local function split_text(text)
  local lines = {}
  for line in (text .. '\n'):gmatch('([^\n]*)\n') do
    lines[#lines + 1] = line
  end
  return lines
end

local function push_user(lines, item)
  local body = split_text(item.text)
  if #body == 0 then
    lines[#lines + 1] = '>'
    return
  end
  for _, line in ipairs(body) do
    lines[#lines + 1] = '> ' .. line
  end
end

local function push_assistant(lines, item)
  local body = split_text(item.text)
  if #body == 0 then
    body = { '' }
  end
  if item.streaming then
    body[#body] = body[#body] .. ' …'
  end
  for _, line in ipairs(body) do
    lines[#lines + 1] = line
  end
end

local function push_tool(lines, item)
  lines[#lines + 1] = '- [tool ' .. item.name .. ' (' .. item.status .. ')]'
  local body = split_text(item.text)
  local shown = body
  if #body > ui.tool_text_lines then
    shown = {}
    for index = 1, ui.tool_text_lines do
      shown[index] = body[index]
    end
    shown[#shown + 1] = '… (+' .. (#body - ui.tool_text_lines) .. ' lines)'
  end
  for _, line in ipairs(shown) do
    lines[#lines + 1] = '  ' .. line
  end
end

local function push_notice(lines, item)
  for _, line in ipairs(split_text(item.text)) do
    lines[#lines + 1] = '! [' .. item.level .. '] ' .. line
  end
end

local pushers = {
  user = push_user,
  assistant = push_assistant,
  tool = push_tool,
  notice = push_notice,
}

function ui.render(bufnr, items)
  local lines = {}
  local idmap = {}
  for _, item in ipairs(items) do
    local push = pushers[item.kind]
    if push ~= nil then
      idmap[item.id] = #lines + 1
      push(lines, item)
    end
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  return idmap
end

function ui.ensure_buffer(buffers, session_id)
  local bufnr = buffers[session_id]
  if bufnr ~= nil and vim.api.nvim_buf_is_valid(bufnr) then
    return bufnr
  end
  bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('swapfile', false, { buf = bufnr })
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = bufnr })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = bufnr })
  vim.api.nvim_set_option_value('filetype', 'markdown', { buf = bufnr })
  buffers[session_id] = bufnr
  return bufnr
end

function ui.forget_buffer(buffers, session_id)
  buffers[session_id] = nil
end

function ui.session_label(session, show_cwd)
  local id = session.id or session.sessionId or '?'
  local title = session.title or session.snippet or id
  local status = session.status or '?'
  local label = title .. ' [' .. status .. '] (' .. id:sub(1, 8) .. ')'
  if show_cwd ~= false and type(session.cwd) == 'string' and session.cwd ~= '' then
    return label .. ' ' .. session.cwd
  end
  return label
end

function ui.show_sessions(sessions, callback)
  if #sessions == 0 then
    callback(nil)
    return
  end
  vim.ui.select(sessions, {
    prompt = 'dsh session:',
    format_item = ui.session_label,
  }, function(choice)
    callback(choice)
  end)
end

function ui.prompt_input(callback)
  vim.ui.input({ prompt = 'dsh> ' }, function(text)
    callback(text)
  end)
end

function ui.search_input(callback)
  vim.ui.input({ prompt = 'dsh search> ' }, function(text)
    callback(text)
  end)
end

function ui.title_input(callback)
  vim.ui.input({ prompt = 'dsh title> ' }, function(text)
    callback(text)
  end)
end

function ui.status_string(connected, open_state, pending_count)
  if not connected then
    return 'dsh:--'
  end
  local status = 'dsh:'
  if open_state ~= nil then
    status = status .. open_state.status
  else
    status = status .. 'idle'
  end
  if pending_count > 0 then
    status = status .. ' +' .. pending_count
  end
  return status
end

function ui.show_error(text)
  vim.notify('dsh-nvim: ' .. text, vim.log.levels.ERROR)
end

function ui.show_info(text)
  vim.notify('dsh-nvim: ' .. text, vim.log.levels.INFO)
end

return ui
