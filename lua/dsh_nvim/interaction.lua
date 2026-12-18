local interaction = {}

function interaction.is_approval(request)
  return type(request) == 'table'
    and request.kind == 'approval'
    and type(request.id) == 'string'
    and type(request.sessionId) == 'string'
    and type(request.toolName) == 'string'
end

function interaction.is_question(request)
  if
    type(request) ~= 'table'
    or request.kind ~= 'question'
    or type(request.id) ~= 'string'
    or type(request.sessionId) ~= 'string'
    or type(request.questions) ~= 'table'
    or #request.questions == 0
  then
    return false
  end
  for _, question in ipairs(request.questions) do
    if
      type(question) ~= 'table'
      or type(question.id) ~= 'string'
      or type(question.question) ~= 'string'
      or type(question.options) ~= 'table'
      or #question.options == 0
    then
      return false
    end
    for _, option in ipairs(question.options) do
      if type(option) ~= 'table' or type(option.label) ~= 'string' then
        return false
      end
    end
  end
  return true
end

function interaction.is_valid(request)
  return interaction.is_approval(request) or interaction.is_question(request)
end

function interaction.approval_params(request, allowed)
  return {
    id = request.id,
    outcome = allowed and 'allowed-once' or 'rejected',
  }
end

function interaction.answer_params(request, answers)
  return {
    id = request.id,
    outcome = 'answered',
    answers = answers,
  }
end

return interaction
