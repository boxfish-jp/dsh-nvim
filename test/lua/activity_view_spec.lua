local activity_view = require('dsh_nvim.activity_view')

local function snapshot(rows, parent)
  return { rows = rows, parent = parent }
end

local function row(id, state, elapsed, title)
  return { id = id, kind = 'subagent', state = state, title = title or id, elapsedMs = elapsed or 0 }
end

describe('format_elapsed', function()
  it('1分未満は秒で表す', function()
    check_eq(activity_view.format_elapsed(0), '0秒')
    check_eq(activity_view.format_elapsed(1500), '1秒')
    check_eq(activity_view.format_elapsed(59999), '59秒')
  end)

  it('1時間未満は分と秒で表す', function()
    check_eq(activity_view.format_elapsed(60000), '1分')
    check_eq(activity_view.format_elapsed(61000), '1分1秒')
    check_eq(activity_view.format_elapsed(3599000), '59分59秒')
  end)

  it('1時間以上は時間と分で表す', function()
    check_eq(activity_view.format_elapsed(3600000), '1時間')
    check_eq(activity_view.format_elapsed(3660000), '1時間1分')
  end)

  it('負の値は0秒にする', function()
    check_eq(activity_view.format_elapsed(-5), '0秒')
  end)
end)

describe('view', function()
  it('稼働中は受け取ってからの経過を足す', function()
    local view = activity_view.view(snapshot({ row('a', 'running', 1000, 'agent') }), 100, 1100, 40)
    check_eq(view.entries[1].time, '2秒')
    check_eq(view.entries[1].mark, '●')
    check_true(view.entries[1].line:find('agent', 1, true) ~= nil)
  end)

  it('終了した行は経過時間を固定する', function()
    local view = activity_view.view(snapshot({ row('a', 'completed', 5000, 'agent') }), 100, 99999, 40)
    check_eq(view.entries[1].time, '5秒')
    check_eq(view.entries[1].mark, '✓')
  end)

  it('エラーと不明の印を分ける', function()
    local view = activity_view.view(snapshot({ row('a', 'failed', 0), row('b', 'unknown', 0) }), 0, 0, 40)
    check_eq(view.entries[1].mark, '✗')
    check_eq(view.entries[2].mark, '○')
  end)

  it('親行を先頭に置く', function()
    local view = activity_view.view(snapshot({ row('a', 'running', 0) }, 'p'), 0, 0, 40)
    check_eq(view.entries[1].line, '← 親に戻る')
    check_eq(view.entries[1].id, 'p')
    check_eq(view.entries[2].id, 'a')
  end)

  it('行が無ければ案内を出す', function()
    local view = activity_view.view(snapshot({}), 0, 0, 40)
    check_eq(#view.entries, 1)
    check_eq(view.entries[1].line, '実行中の処理はありません')
    check_eq(view.entries[1].id, nil)
  end)

  it('長いタイトルは幅に収まるよう切り詰める', function()
    local view = activity_view.view(snapshot({ row('a', 'running', 0, string.rep('長', 100)) }), 0, 0, 30)
    check_eq(view.width, 30)
    check_eq(vim.fn.strdisplaywidth(view.entries[1].line), 30)
  end)

  it('幅は下限と上限で丸める', function()
    local narrow = activity_view.view(snapshot({ row('a', 'running', 0, 'x') }), 0, 0, 10)
    check_eq(narrow.width, 10)
    local wide = activity_view.view(snapshot({ row('a', 'running', 0, string.rep('x', 200)) }), 0, 0, 200)
    check_eq(wide.width, 60)
  end)

  it('狭い窓では時間を落としても幅に収める', function()
    local view = activity_view.view(snapshot({ row('a', 'running', 61000, string.rep('x', 40)) }), 0, 0, 8)
    check_eq(view.width, 8)
    for _, entry in ipairs(view.entries) do
      check_true(vim.fn.strdisplaywidth(entry.line) <= 8)
    end
  end)

  it('job行は種類を含むキーになり、停止は■で表す', function()
    local view = activity_view.view(
      snapshot({
        { id = 'a', kind = 'job', state = 'stopped', title = 'bash: x', elapsedMs = 0 },
        { id = 'a', kind = 'subagent', state = 'running', title = 'agent', elapsedMs = 0 },
      }),
      0,
      0,
      60
    )
    check_eq(view.entries[1].mark, '■')
    check_eq(view.entries[1].key, 'job:a')
    check_eq(view.entries[2].key, 'subagent:a')
  end)
end)

describe('selectable_index', function()
  local entries =
    activity_view.view(snapshot({ row('a', 'running', 0), row('b', 'completed', 0) }, 'p'), 0, 0, 40).entries

  it('選択できる行まで移動する', function()
    check_eq(activity_view.selectable_index(entries, 1, 1), 2)
    check_eq(activity_view.selectable_index(entries, 2, 1), 3)
  end)

  it('上方向にも移動する', function()
    check_eq(activity_view.selectable_index(entries, 3, -1), 2)
    check_eq(activity_view.selectable_index(entries, 2, -1), 1)
  end)

  it('端を越えたらnilを返す', function()
    check_eq(activity_view.selectable_index(entries, 3, 1), nil)
    check_eq(activity_view.selectable_index(entries, 1, -1), nil)
  end)

  it('deltaが0なら現在行が選択可能なときだけ返す', function()
    check_eq(activity_view.selectable_index(entries, 2, 0), 2)
    local empty = activity_view.view(snapshot({}), 0, 0, 40).entries
    check_eq(activity_view.selectable_index(empty, 1, 0), nil)
  end)
end)

describe('edge_index', function()
  it('先頭と末尾の選択可能行を返す', function()
    local entries =
      activity_view.view(snapshot({ row('a', 'running', 0), row('b', 'completed', 0) }, 'p'), 0, 0, 40).entries
    check_eq(activity_view.edge_index(entries, 'first'), 1)
    check_eq(activity_view.edge_index(entries, 'last'), 3)
  end)

  it('選択可能行が無ければnilを返す', function()
    local entries = activity_view.view(snapshot({}), 0, 0, 40).entries
    check_eq(activity_view.edge_index(entries, 'first'), nil)
    check_eq(activity_view.edge_index(entries, 'last'), nil)
  end)
end)

describe('truncate', function()
  local function reference(text, budget)
    if budget <= 0 then
      return ''
    end
    if vim.fn.strdisplaywidth(text) <= budget then
      return text
    end
    local ellipsis = '…'
    local target = budget - vim.fn.strdisplaywidth(ellipsis)
    if target <= 0 then
      return ellipsis
    end
    local kept = vim.fn.strchars(text)
    while kept > 0 and vim.fn.strdisplaywidth(vim.fn.strcharpart(text, 0, kept)) > target do
      kept = kept - 1
    end
    return vim.fn.strcharpart(text, 0, kept) .. ellipsis
  end

  it('従来の線形探索と同じ結果になる', function()
    local samples = {
      string.rep('a', 50),
      string.rep('長', 30),
      'aあ漢b😀c' .. string.rep('é', 10),
      'abc',
    }
    for _, text in ipairs(samples) do
      for budget = 1, 40 do
        check_eq(activity_view._test.truncate(text, budget), reference(text, budget))
      end
    end
  end)

  it('数万字でも幅に収まる', function()
    local result = activity_view._test.truncate(string.rep('あ', 30000), 60)
    check_true(vim.fn.strdisplaywidth(result) <= 60)
  end)
end)
