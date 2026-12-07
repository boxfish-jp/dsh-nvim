local interaction = require('dsh_nvim.interaction')

local saved_select
local saved_input
local select_script
local input_script

local function stub_ui()
  saved_select = vim.ui.select
  saved_input = vim.ui.input
  vim.ui.select = function(items, options, callback)
    local scripted = table.remove(select_script, 1)
    if scripted == nil then
      callback(nil)
      return
    end
    callback(items[scripted])
  end
  vim.ui.input = function(options, callback)
    local scripted = table.remove(input_script, 1)
    callback(scripted)
  end
end

local function unstub_ui()
  vim.ui.select = saved_select
  vim.ui.input = saved_input
end

local function with_ui(select_answers, input_answers, fn)
  select_script = select_answers
  input_script = input_answers
  stub_ui()
  local ok, err = pcall(fn)
  unstub_ui()
  if not ok then
    error(err, 2)
  end
end

local function capture_respond()
  local sent = {}
  local function rpc_request(method, params, callback)
    sent[#sent + 1] = { method = method, params = params }
    if callback ~= nil then
      callback(nil, {})
    end
  end
  return rpc_request, sent
end

describe('ask_approval', function()
  it('許可でallowed-onceを送る', function()
    with_ui({ 1 }, {}, function()
      local rpc_request, sent = capture_respond()
      interaction.ask({ kind = 'approval', id = 'a1', sessionId = 's', toolName = 'bash' }, rpc_request)
      check_eq(sent, { { method = 'interaction.respond', params = { id = 'a1', outcome = 'allowed-once' } } })
    end)
  end)
  it('拒否でrejectedを送る', function()
    with_ui({ 2 }, {}, function()
      local rpc_request, sent = capture_respond()
      interaction.ask({ kind = 'approval', id = 'a1', sessionId = 's', toolName = 'bash' }, rpc_request)
      check_eq(sent[1].params.outcome, 'rejected')
    end)
  end)
  it('閉じたらcancelledを送る', function()
    with_ui({}, {}, function()
      local rpc_request, sent = capture_respond()
      interaction.ask({ kind = 'approval', id = 'a1', sessionId = 's', toolName = 'bash' }, rpc_request)
      check_eq(sent[1].params.outcome, 'cancelled')
    end)
  end)
  it('不正な要求を無視する', function()
    with_ui({ 1 }, {}, function()
      local rpc_request, sent = capture_respond()
      interaction.ask({ kind = 'approval', id = 'a1', sessionId = 's' }, rpc_request)
      check_eq(sent, {})
    end)
  end)
end)

describe('ask_question', function()
  it('選択肢を選んでansweredを送る', function()
    with_ui({ 1 }, {}, function()
      local rpc_request, sent = capture_respond()
      interaction.ask({
        kind = 'question',
        id = 'q1',
        sessionId = 's',
        questions = { { id = 'qq', question = 'どれ?', options = { { label = 'A' }, { label = 'B' } } } },
      }, rpc_request)
      check_eq(sent[1].params.outcome, 'answered')
      check_eq(sent[1].params.answers, { { questionId = 'qq', selected = { 'A' } } })
    end)
  end)
  it('自由入力でcustomを送る', function()
    with_ui({ 2 }, { 'ほか' }, function()
      local rpc_request, sent = capture_respond()
      interaction.ask({
        kind = 'question',
        id = 'q1',
        sessionId = 's',
        questions = { { id = 'qq', question = 'どれ?', options = { { label = 'A' } } } },
      }, rpc_request)
      check_eq(sent[1].params.answers, { { questionId = 'qq', selected = {}, custom = 'ほか' } })
    end)
  end)
  it('複数選択をためて送る', function()
    with_ui({ 1, 2, 4 }, {}, function()
      local rpc_request, sent = capture_respond()
      interaction.ask({
        kind = 'question',
        id = 'q1',
        sessionId = 's',
        questions = { { id = 'qq', question = 'どれ?', multiSelect = true, options = { { label = 'A' }, { label = 'B' } } } },
      }, rpc_request)
      check_eq(sent[1].params.answers, { { questionId = 'qq', selected = { 'A', 'B' } } })
    end)
  end)
  it('選択肢で閉じたらcancelledを送る', function()
    with_ui({}, {}, function()
      local rpc_request, sent = capture_respond()
      interaction.ask({
        kind = 'question',
        id = 'q1',
        sessionId = 's',
        questions = { { id = 'qq', question = 'どれ?', options = { { label = 'A' } } } },
      }, rpc_request)
      check_eq(sent[1].params.outcome, 'cancelled')
      check_eq(sent[1].params.answers, nil)
    end)
  end)
  it('選択肢なしは入力でcustomを送る', function()
    with_ui({}, { '直接' }, function()
      local rpc_request, sent = capture_respond()
      interaction.ask({
        kind = 'question',
        id = 'q1',
        sessionId = 's',
        questions = { { id = 'qq', question = '何?' } },
      }, rpc_request)
      check_eq(sent[1].params.answers, { { questionId = 'qq', selected = {}, custom = '直接' } })
    end)
  end)
  it('途中で閉じたらcancelledを送る', function()
    with_ui({}, {}, function()
      local rpc_request, sent = capture_respond()
      interaction.ask({
        kind = 'question',
        id = 'q1',
        sessionId = 's',
        questions = { { id = 'qq', question = '何?' } },
      }, rpc_request)
      check_eq(sent[1].params.outcome, 'cancelled')
      check_eq(sent[1].params.answers, nil)
    end)
  end)
end)
