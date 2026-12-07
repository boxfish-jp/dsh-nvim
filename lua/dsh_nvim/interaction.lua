local interaction = {}

function interaction.is_approval(request)
  return type(request) == 'table'
    and request.kind == 'approval'
    and type(request.id) == 'string'
    and type(request.sessionId) == 'string'
    and type(request.toolName) == 'string'
end

function interaction.is_question(request)
  return type(request) == 'table'
    and request.kind == 'question'
    and type(request.id) == 'string'
    and type(request.sessionId) == 'string'
    and type(request.questions) == 'table'
end

local function submit(rpc_request, request_id, outcome, answers)
  local params = { id = request_id, outcome = outcome }
  if answers ~= nil then
    params.answers = answers
  end
  rpc_request('interaction.respond', params, function() end)
end

local allow_label = '許可する'
local deny_label = '拒否する'

function interaction.ask_approval(request, rpc_request)
  if not interaction.is_approval(request) then
    return
  end
  vim.ui.select({ allow_label, deny_label }, { prompt = 'dsh 承認 [' .. request.toolName .. ']:' }, function(choice)
    if choice == allow_label then
      submit(rpc_request, request.id, 'allowed-once')
    elseif choice == deny_label then
      submit(rpc_request, request.id, 'rejected')
    else
      submit(rpc_request, request.id, 'cancelled')
    end
  end)
end

local custom_label = '自由入力…'
local done_label = '完了'

local function pick_option(question, picked, respond, finish)
  local entries = {}
  for _, option in ipairs(question.options or {}) do
    entries[#entries + 1] = option.label
  end
  entries[#entries + 1] = custom_label
  if question.multiSelect then
    entries[#entries + 1] = done_label
  end
  vim.ui.select(entries, { prompt = 'dsh 質問: ' .. question.question }, function(choice)
    if choice == nil then
      respond('cancelled')
      return
    end
    if choice == done_label then
      finish(picked)
      return
    end
    if choice == custom_label then
      vim.ui.input({ prompt = 'dsh 回答: ' }, function(text)
        if text == nil then
          respond('cancelled')
          return
        end
        finish({ custom = text })
      end)
      return
    end
    if question.multiSelect then
      picked[#picked + 1] = choice
      pick_option(question, picked, respond, finish)
      return
    end
    finish({ choice })
  end)
end

local function answer_of(question, picked)
  if type(picked) == 'table' and picked.custom ~= nil then
    return { questionId = question.id, selected = {}, custom = picked.custom }
  end
  return { questionId = question.id, selected = picked }
end

function interaction.ask_question(request, rpc_request)
  if not interaction.is_question(request) then
    return
  end
  local answers = {}
  local function next(index)
    if index > #request.questions then
      submit(rpc_request, request.id, 'answered', answers)
      return
    end
    local question = request.questions[index]
    if type(question.options) == 'table' and #question.options > 0 then
      pick_option(question, {}, function(outcome)
        submit(rpc_request, request.id, outcome)
      end, function(picked)
        answers[#answers + 1] = answer_of(question, picked)
        next(index + 1)
      end)
      return
    end
    vim.ui.input({ prompt = 'dsh 質問 [' .. question.question .. ']: ' }, function(text)
      if text == nil then
        submit(rpc_request, request.id, 'cancelled')
        return
      end
      answers[#answers + 1] = { questionId = question.id, selected = {}, custom = text }
      next(index + 1)
    end)
  end
  next(1)
end

function interaction.ask(request, rpc_request)
  if interaction.is_approval(request) then
    interaction.ask_approval(request, rpc_request)
  elseif interaction.is_question(request) then
    interaction.ask_question(request, rpc_request)
  end
end

return interaction
