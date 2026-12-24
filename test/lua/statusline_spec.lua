local ui = require('dsh_nvim.ui')
local statusline = require('dsh_nvim.statusline')
local support = require('support')
local status_line = support.status_line

describe('statusline.segments', function()
  it('未接続なら--のターンセグメントを返す', function()
    check_eq(statusline.segments(nil, 0), {
      { text = '--', group = 'DshNvimStatusUnknown', kind = 'turn' },
    })
  end)

  it('状態とkindとハイライトグループを返す', function()
    check_eq(statusline.segments({ status = 'idle' }, 0), {
      { text = '待機中', group = 'DshNvimStatusIdle', kind = 'turn' },
      { text = 'ctx --', group = 'DshNvimStatusContext', kind = 'context' },
      { text = '-- tok/s', group = 'DshNvimStatusSpeed', kind = 'speed' },
    })
    check_eq(statusline.segments({ status = 'error' }, 0)[1].group, 'DshNvimStatusError')
    check_eq(statusline.segments({ status = 'unknown' }, 0)[1].group, 'DshNvimStatusUnknown')
  end)

  it('編集中のセグメントを先頭に付ける', function()
    check_eq(statusline.segments({ status = 'idle' }, 0, '編集中 #1（:w 保存 / Esc 中止）'), {
      { text = '編集中 #1（:w 保存 / Esc 中止）', group = 'DshNvimStatusBusy', kind = 'edit' },
      { text = '待機中', group = 'DshNvimStatusIdle', kind = 'turn' },
      { text = 'ctx --', group = 'DshNvimStatusContext', kind = 'context' },
      { text = '-- tok/s', group = 'DshNvimStatusSpeed', kind = 'speed' },
    })
  end)
end)

describe('statusline.text', function()
  it('経過時間を分と秒で表す', function()
    check_eq(statusline.text({ status = 'busy', turn_started_at = 1000 }, 42000), '実行中 41秒  ctx --  -- tok/s')
    check_eq(statusline.text({ status = 'busy', turn_started_at = 1000 }, 181000), '実行中 3分  ctx --  -- tok/s')
    check_eq(statusline.text({ status = 'busy' }, 0), '実行中  ctx --  -- tok/s')
    check_eq(statusline.text({ status = 'busy', turn_started_at = 5000 }, 1000), '実行中 0秒  ctx --  -- tok/s')
  end)

  it('コンテキスト占有率と生成速度を表す', function()
    local state = {
      status = 'idle',
      metrics = { prompt_tokens = 12345, context_window = 128000, tokens_per_second = 12.34 },
    }
    check_eq(statusline.text(state, 0), '待機中  ctx 10% 12.3k/128k  12.3 tok/s')
    check_eq(
      statusline.text({ status = 'idle', metrics = { prompt_tokens = 1500000, context_window = 2000000 } }, 0),
      '待機中  ctx 75% 1.5M/2M  -- tok/s'
    )
    check_eq(
      statusline.text({ status = 'idle', metrics = { prompt_tokens = 999949, context_window = 1000000 } }, 0),
      '待機中  ctx 100% 999.9k/1M  -- tok/s'
    )
    check_eq(
      statusline.text({ status = 'idle', metrics = { prompt_tokens = 999950, context_window = 1000000 } }, 0),
      '待機中  ctx 100% 1M/1M  -- tok/s'
    )
  end)

  it('片方の値と不正なmetricsを扱う', function()
    check_eq(statusline.text({ status = 'idle', metrics = { prompt_tokens = 999 } }, 0), '待機中  ctx 999  -- tok/s')
    check_eq(
      statusline.text({ status = 'idle', metrics = { context_window = 64000 } }, 0),
      '待機中  ctx --/64k  -- tok/s'
    )
    check_eq(statusline.text({ status = 'idle', metrics = { tokens_per_second = 0 } }, 0), '待機中  ctx --  0 tok/s')
    check_eq(
      statusline.text(
        { status = 'idle', metrics = { prompt_tokens = -1, context_window = 0, tokens_per_second = 0 / 0 } },
        0
      ),
      '待機中  ctx --  -- tok/s'
    )
  end)

  it('編集セグメントを先頭に付ける', function()
    check_eq(
      statusline.text({ status = 'idle' }, 0, '編集中 #2（:w 保存 / Esc 中止）'),
      '編集中 #2（:w 保存 / Esc 中止）  待機中  ctx --  -- tok/s'
    )
  end)
end)

describe('statusline.highlighted', function()
  it('グループごとに色を付け%をエスケープする', function()
    local state = {
      status = 'busy',
      turn_started_at = 1000,
      metrics = { prompt_tokens = 12345, context_window = 128000, tokens_per_second = 12.5 },
    }
    check_eq(
      statusline.highlighted(state, 181000, '編集中 #1（:w 保存 / Esc 中止）'),
      status_line({
        { 'DshNvimStatusBusy', '編集中 #1（:w 保存 / Esc 中止）' },
        { 'DshNvimStatusBusy', '実行中 3分' },
        { 'DshNvimStatusContext', 'ctx 10%% 12.3k/128k' },
        { 'DshNvimStatusSpeed', '12.5 tok/s' },
      })
    )
  end)
end)

describe('dsh_nvim statusline API', function()
  local saved_dsh = package.loaded['dsh_nvim']
  local saved_init = package.loaded['dsh_nvim.init']
  local saved_chat = package.loaded['dsh_nvim.chat']
  package.loaded['dsh_nvim'] = nil
  package.loaded['dsh_nvim.init'] = nil
  local dsh = require('dsh_nvim.init')

  local function with_state(session_state, edit_text, fn)
    local original_state = dsh.open_session_state
    dsh.open_session_state = function()
      return session_state
    end
    package.loaded['dsh_nvim.chat'] = {
      queue_edit_segment = function()
        return edit_text
      end,
    }
    local ok, err = pcall(fn)
    dsh.open_session_state = original_state
    package.loaded['dsh_nvim.chat'] = saved_chat
    ui.reset()
    if not ok then
      error(err, 2)
    end
  end

  it('statusline_segmentsで現在のセグメントを返す', function()
    with_state({ status = 'idle', metrics = { prompt_tokens = 12345, context_window = 128000 } }, nil, function()
      check_eq(dsh.statusline_segments(0), {
        { text = '待機中', group = 'DshNvimStatusIdle', kind = 'turn' },
        { text = 'ctx 10% 12.3k/128k', group = 'DshNvimStatusContext', kind = 'context' },
        { text = '-- tok/s', group = 'DshNvimStatusSpeed', kind = 'speed' },
      })
    end)
  end)

  it('statusline_textでプレーンテキストを返す', function()
    with_state({ status = 'busy', turn_started_at = 1000 }, '編集中 #1（:w 保存 / Esc 中止）', function()
      check_eq(dsh.statusline_text(61000), '編集中 #1（:w 保存 / Esc 中止）  実行中 1分  ctx --  -- tok/s')
    end)
  end)

  it('statusline_highlightedで色付き文字列を返す', function()
    with_state({ status = 'idle', metrics = { prompt_tokens = 1000, context_window = 10000 } }, nil, function()
      check_eq(
        dsh.statusline_highlighted(0),
        status_line({
          { 'DshNvimStatusIdle', '待機中' },
          { 'DshNvimStatusContext', 'ctx 10%% 1k/10k' },
          { 'DshNvimStatusSpeed', '-- tok/s' },
        })
      )
    end)
  end)

  it('編集セグメントの%をエスケープする', function()
    with_state({ status = 'idle' }, '編集中 #1 100%（:w 保存 / Esc 中止）', function()
      check_eq(
        dsh.statusline_highlighted(0),
        status_line({
          { 'DshNvimStatusBusy', '編集中 #1 100%%（:w 保存 / Esc 中止）' },
          { 'DshNvimStatusIdle', '待機中' },
          { 'DshNvimStatusContext', 'ctx --' },
          { 'DshNvimStatusSpeed', '-- tok/s' },
        })
      )
    end)
  end)

  it('ui.statuslineフックの返り値をそのまま使う', function()
    with_state({ status = 'idle' }, nil, function()
      ui.configure({
        statusline = function()
          return '%#MyHook#custom 100%%'
        end,
      })
      check_eq(dsh.statusline_highlighted(0), '%#MyHook#custom 100%%')
      ui.configure({
        statusline = function()
          return nil
        end,
      })
      check_eq(
        dsh.statusline_highlighted(0),
        status_line({
          { 'DshNvimStatusIdle', '待機中' },
          { 'DshNvimStatusContext', 'ctx --' },
          { 'DshNvimStatusSpeed', '-- tok/s' },
        })
      )
      ui.configure({
        statusline = function()
          return '%#MyHook#again'
        end,
      })
      ui.reset()
      check_eq(
        dsh.statusline_highlighted(0),
        status_line({
          { 'DshNvimStatusIdle', '待機中' },
          { 'DshNvimStatusContext', 'ctx --' },
          { 'DshNvimStatusSpeed', '-- tok/s' },
        })
      )
    end)
  end)

  it('未接続なら--を返す', function()
    with_state(nil, nil, function()
      check_eq(dsh.statusline_segments(0), { { text = '--', group = 'DshNvimStatusUnknown', kind = 'turn' } })
      check_eq(dsh.statusline_text(0), '--')
      check_eq(dsh.statusline_highlighted(0), status_line({ { 'DshNvimStatusUnknown', '--' } }))
    end)
  end)

  package.loaded['dsh_nvim'] = saved_dsh
  package.loaded['dsh_nvim.init'] = saved_init
  package.loaded['dsh_nvim.chat'] = saved_chat
end)

describe('グローバル statusline', function()
  local saved_dsh = package.loaded['dsh_nvim']
  local saved_init = package.loaded['dsh_nvim.init']
  local saved_chat = package.loaded['dsh_nvim.chat']
  local saved_laststatus = vim.o.laststatus
  local chat
  local content_height = 5
  local local_statusline_height = 1
  local local_height = content_height + local_statusline_height
  local input_height = 3

  local function input_row(zone_height)
    return math.floor((zone_height - input_height) / 2)
  end

  local function chat_wins()
    local wins = vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())
    local h, i, z
    for _, winid in ipairs(wins) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
      if name:sub(-#'dsh-nvim-input') == 'dsh-nvim-input' then
        i = winid
      elseif name:sub(-#'dsh-nvim-input-zone') == 'dsh-nvim-input-zone' then
        z = winid
      else
        h = winid
      end
    end
    return h, i, z
  end

  local function open_global_chat()
    support.close_extra_tabs()
    package.loaded['dsh_nvim.chat'] = nil
    local fake = {
      open_session_id = function()
        return 's1'
      end,
      open_session_state = function()
        return { status = 'busy', turn_started_at = os.time() * 1000 }
      end,
      open_session_queue = function()
        return {}
      end,
    }
    package.loaded['dsh_nvim'] = fake
    package.loaded['dsh_nvim.init'] = fake
    chat = require('dsh_nvim.chat')
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '> hi' })
    chat.open(buf)
    return chat_wins()
  end

  local function with_chat(fn)
    local ok, err = pcall(fn)
    chat._stop_status_timer()
    pcall(vim.cmd, 'tabclose')
    vim.o.laststatus = saved_laststatus
    if not ok then
      error(err, 2)
    end
  end

  it(
    'グローバル時にローカルstatuslineとStatusLineハイライトを外しタイマーを止め入力ゾーンを5行・入力フロートrow1にする',
    function()
      with_chat(function()
        vim.o.laststatus = 3
        local hist, input, zone = open_global_chat()
        chat.update_statusline()
        check_eq(vim.api.nvim_get_option_value('statusline', { win = zone, scope = 'local' }), '')
        check_eq(vim.api.nvim_get_option_value('statusline', { win = hist, scope = 'local' }), '')
        check_eq(vim.api.nvim_get_option_value('statusline', { win = input, scope = 'local' }), '')
        check_eq(vim.api.nvim_win_get_height(zone), content_height)
        check_eq(vim.api.nvim_win_get_config(input).row, input_row(content_height))
        check_true(not chat._status_timer_active())
        for _, win in ipairs({ zone, hist }) do
          local hl = vim.api.nvim_get_option_value('winhighlight', { win = win })
          check_true(hl:find('StatusLine:', 1, true) == nil)
          check_true(hl:find('StatusLineNC:', 1, true) == nil)
        end
        local hist_hl = vim.api.nvim_get_option_value('winhighlight', { win = hist })
        check_true(hist_hl:find('WinBar:', 1, true) ~= nil)
        check_true(hist_hl:find('Cursor:', 1, true) ~= nil)
        check_true(hist_hl:find('CursorLineSign:', 1, true) ~= nil)
      end)
    end
  )

  it(
    'laststatusを2から3へ切り替えるとローカル表示を外し入力ゾーンを6行から5行へ入力フロートをrow1へ保つ',
    function()
      with_chat(function()
        vim.o.laststatus = 2
        local hist, input, zone = open_global_chat()
        check_eq(vim.api.nvim_win_get_height(zone), local_height)
        check_eq(vim.api.nvim_win_get_config(input).row, input_row(local_height))
        check_true(chat._status_timer_active())
        check_true(vim.api.nvim_get_option_value('statusline', { win = zone }):find('実行中', 1, true) ~= nil)
        check_true(vim.api.nvim_get_option_value('winhighlight', { win = zone }):find('StatusLine:', 1, true) ~= nil)
        vim.o.laststatus = 3
        vim.wait(50)
        check_eq(vim.api.nvim_win_get_height(zone), content_height)
        check_eq(vim.api.nvim_win_get_config(input).row, input_row(content_height))
        check_eq(vim.api.nvim_get_option_value('statusline', { win = zone, scope = 'local' }), '')
        check_eq(vim.api.nvim_get_option_value('statusline', { win = hist, scope = 'local' }), '')
        check_true(vim.api.nvim_get_option_value('winhighlight', { win = zone }):find('StatusLine:', 1, true) == nil)
        check_true(vim.api.nvim_get_option_value('winhighlight', { win = hist }):find('StatusLine:', 1, true) == nil)
        check_true(not chat._status_timer_active())
      end)
    end
  )

  it(
    'laststatusを3から2へ切り替えるとローカル表示を戻し入力ゾーンを5行から6行へ入力フロートをrow1へ保つ',
    function()
      with_chat(function()
        vim.o.laststatus = 3
        local hist, input, zone = open_global_chat()
        check_eq(vim.api.nvim_win_get_height(zone), content_height)
        check_eq(vim.api.nvim_win_get_config(input).row, input_row(content_height))
        check_true(not chat._status_timer_active())
        vim.o.laststatus = 2
        vim.wait(50)
        check_eq(vim.api.nvim_win_get_height(zone), local_height)
        check_eq(vim.api.nvim_win_get_config(input).row, input_row(local_height))
        check_true(vim.api.nvim_get_option_value('statusline', { win = zone }):find('実行中', 1, true) ~= nil)
        check_eq(vim.api.nvim_get_option_value('statusline', { win = hist, scope = 'local' }), ' ')
        check_true(vim.api.nvim_get_option_value('winhighlight', { win = zone }):find('StatusLine:', 1, true) ~= nil)
        check_true(vim.api.nvim_get_option_value('winhighlight', { win = hist }):find('StatusLine:', 1, true) ~= nil)
        check_true(vim.api.nvim_get_option_value('winhighlight', { win = hist }):find('WinBar:', 1, true) ~= nil)
        check_true(chat._status_timer_active())
      end)
    end
  )

  vim.o.laststatus = saved_laststatus
  package.loaded['dsh_nvim'] = saved_dsh
  package.loaded['dsh_nvim.init'] = saved_init
  package.loaded['dsh_nvim.chat'] = saved_chat
end)
