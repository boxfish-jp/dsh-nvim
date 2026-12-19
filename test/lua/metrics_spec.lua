local metrics = require('dsh_nvim.metrics')

describe('metrics.number', function()
  it('有限の非負数だけ通す', function()
    check_eq(metrics.number(0), 0)
    check_eq(metrics.number(12.5), 12.5)
    check_eq(metrics.number(-1), nil)
    check_eq(metrics.number(math.huge), nil)
    check_eq(metrics.number(0 / 0), nil)
    check_eq(metrics.number('1'), nil)
  end)
end)

describe('metrics.from_wire', function()
  it('camelCaseをsnake_caseへ写す', function()
    check_eq(
      metrics.from_wire({ promptTokens = 1, contextWindow = 2, tokensPerSecond = 3 }),
      { prompt_tokens = 1, context_window = 2, tokens_per_second = 3 }
    )
  end)

  it('不正な値は落とす', function()
    check_eq(metrics.from_wire({ promptTokens = -1, contextWindow = math.huge }), nil)
  end)

  it('table以外はnil', function()
    check_eq(metrics.from_wire(nil), nil)
    check_eq(metrics.from_wire('x'), nil)
  end)
end)

describe('metrics.field', function()
  it('有限の非負数だけ返す', function()
    check_eq(metrics.field({ prompt_tokens = 5 }, 'prompt_tokens'), 5)
    check_eq(metrics.field({ prompt_tokens = math.huge }, 'prompt_tokens'), nil)
    check_eq(metrics.field({ prompt_tokens = 0 / 0 }, 'prompt_tokens'), nil)
    check_eq(metrics.field(nil, 'prompt_tokens'), nil)
  end)
end)
