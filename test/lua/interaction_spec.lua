local interaction = require('dsh_nvim.interaction')

describe('interaction 組み立て', function()
  it('承認の許可でallowed-onceを組み立てる', function()
    check_eq(interaction.approval_params({ id = 'a1' }, true), {
      id = 'a1',
      outcome = 'allowed-once',
    })
  end)

  it('承認の拒否でrejectedを組み立てる', function()
    check_eq(interaction.approval_params({ id = 'a1' }, false), {
      id = 'a1',
      outcome = 'rejected',
    })
  end)

  it('質問の回答一式でansweredを組み立てる', function()
    local request = {
      kind = 'question',
      id = 'q1',
      sessionId = 's',
      questions = {
        { id = 'qq', question = 'どれ?', options = { { label = 'A' }, { label = 'B' } } },
      },
    }
    check_eq(interaction.answer_params(request, { { questionId = 'qq', selected = { 'A' } } }), {
      id = 'q1',
      outcome = 'answered',
      answers = { { questionId = 'qq', selected = { 'A' } } },
    })
  end)

  it('不正な承認要求を見抜く', function()
    check_eq(interaction.is_approval({ kind = 'approval', id = 'a1', sessionId = 's' }), false)
    check_eq(interaction.is_approval({ kind = 'approval', id = 'a1', sessionId = 's', toolName = 'bash' }), true)
  end)

  it('不正な質問要求を見抜く', function()
    check_eq(interaction.is_question({ kind = 'question', id = 'q1', sessionId = 's' }), false)
    check_eq(interaction.is_question({ kind = 'question', id = 'q1', sessionId = 's', questions = {} }), false)
    check_eq(
      interaction.is_question({
        kind = 'question',
        id = 'q1',
        sessionId = 's',
        questions = { { id = 'qq', question = '?' } },
      }),
      false
    )
    check_eq(
      interaction.is_question({
        kind = 'question',
        id = 'q1',
        sessionId = 's',
        questions = { { id = 'qq', question = '?', options = { { label = 'A' } } } },
      }),
      true
    )
  end)
end)
