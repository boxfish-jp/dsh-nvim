local activity = require('dsh_nvim.activity')

local real_chat = require('dsh_nvim.chat')

local focus_calls = 0
local history_win = nil
local input_win = nil
local chat_tab = nil
local fake_chat = {
  is_open = function()
    return history_win ~= nil and vim.api.nvim_win_is_valid(history_win)
  end,
  is_current_tab = function()
    return chat_tab ~= nil and vim.api.nvim_get_current_tabpage() == chat_tab
  end,
  history_window = function()
    return history_win
  end,
  focus_input = function()
    focus_calls = focus_calls + 1
  end,
  open = function()
    if chat_tab ~= nil and vim.api.nvim_tabpage_is_valid(chat_tab) then
      vim.api.nvim_set_current_tabpage(chat_tab)
    end
  end,
}

local function row(id, state, elapsed, title)
  return { id = id, kind = 'subagent', state = state, title = title or id, elapsedMs = elapsed or 0 }
end

local function run(fn)
  package.loaded['dsh_nvim.chat'] = fake_chat
  history_win = vim.api.nvim_get_current_win()
  vim.cmd('belowright split')
  input_win = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(history_win)
  chat_tab = vim.api.nvim_get_current_tabpage()
  local ok, err = pcall(fn)
  activity.clear()
  if chat_tab ~= nil and vim.api.nvim_tabpage_is_valid(chat_tab) then
    vim.api.nvim_set_current_tabpage(chat_tab)
  end
  vim.cmd('tabonly')
  for _, win in ipairs({ input_win, history_win }) do
    if win ~= nil and vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  history_win = nil
  input_win = nil
  chat_tab = nil
  focus_calls = 0
  package.loaded['dsh_nvim.chat'] = real_chat
  if not ok then
    error(err, 0)
  end
end

local function with_open_session(id, fn)
  local saved = package.loaded['dsh_nvim']
  package.loaded['dsh_nvim'] = {
    open_session_id = function()
      return id
    end,
  }
  local ok, err = pcall(fn)
  package.loaded['dsh_nvim'] = saved
  if not ok then
    error(err, 2)
  end
end

describe('activity window', function()
  it('右に非フロートの全高な分割で開き、フォーカスを奪わない', function()
    run(function()
      local history_height = vim.api.nvim_win_get_height(history_win)
      local input_height = vim.api.nvim_win_get_height(input_win)
      local current = vim.api.nvim_get_current_win()
      activity.apply({ rows = { row('a', 'running') } })
      local win = activity._test.window()
      check_true(win ~= nil and vim.api.nvim_win_is_valid(win))
      check_eq(vim.api.nvim_win_get_config(win).relative, '')
      check_true(vim.api.nvim_win_get_position(win)[2] > vim.api.nvim_win_get_position(history_win)[2])
      check_true(vim.api.nvim_win_get_height(win) >= history_height + input_height)
      check_true(vim.api.nvim_get_option_value('winfixwidth', { win = win }))
      check_eq(vim.api.nvim_get_current_win(), current)
    end)
  end)

  it('閉じると履歴の幅が戻る', function()
    run(function()
      local history_width = vim.api.nvim_win_get_width(history_win)
      activity.apply({ rows = { row('a', 'running') } })
      check_true(activity._test.window() ~= nil)
      activity.clear()
      check_eq(vim.api.nvim_win_get_width(history_win), history_width)
    end)
  end)

  it('幅の規則は履歴を半分以上残す', function()
    check_eq(activity._test.width_for(100), 32)
    check_eq(activity._test.width_for(20), 10)
    check_eq(activity._test.width_for(3), 1)
  end)

  it('リサイズすると幅をクランプする', function()
    run(function()
      activity.apply({ rows = { row('a', 'running') } })
      local win = activity._test.window()
      vim.api.nvim_win_set_width(win, 60)
      vim.cmd('doautocmd <nomodeline> WinResized')
      vim.wait(500, function()
        return vim.api.nvim_win_get_width(win) <= 32
      end)
      check_true(vim.api.nvim_win_get_width(win) <= 32)
    end)
  end)

  it('実行中の行があると自動で表示する', function()
    run(function()
      activity.apply({ rows = { row('a', 'running') } })
      local win = activity._test.window()
      check_true(win ~= nil and vim.api.nvim_win_is_valid(win))
      check_eq(activity._test.mode(), 'auto')
      check_eq(vim.api.nvim_win_get_config(win).relative, '')
      check_eq(vim.api.nvim_win_get_width(win), 32)
      check_true(vim.api.nvim_win_get_position(win)[2] > vim.api.nvim_win_get_position(history_win)[2])
    end)
  end)

  it('実行中の行が無くなると自動で閉じる', function()
    run(function()
      activity.apply({ rows = { row('a', 'running') } })
      activity.apply({ rows = { row('a', 'completed') } })
      check_eq(activity._test.window(), nil)
    end)
  end)

  it('親を持つセッションを開いている間は実行中0件でも表示する', function()
    run(function()
      with_open_session('child', function()
        activity.apply({ sessionId = 'child', parent = 'root', rows = {} })
        local win = activity._test.window()
        check_true(win ~= nil and vim.api.nvim_win_is_valid(win))
        check_eq(activity._test.mode(), 'auto')
      end)
    end)
  end)

  it('親の無いセッションでは実行中0件なら表示しない', function()
    run(function()
      activity.apply({ sessionId = 'root', rows = {} })
      check_eq(activity._test.window(), nil)
    end)
  end)

  it('suppressedのまま同じセッションへ再適用しても閉じたままにする', function()
    run(function()
      with_open_session('child', function()
        activity.apply({ sessionId = 'child', parent = 'root', rows = {} })
      end)
      activity.close()
      check_eq(activity._test.window(), nil)
      with_open_session('child', function()
        activity.apply({ sessionId = 'child', parent = 'root', rows = {} })
        check_eq(activity._test.window(), nil)
        check_eq(activity._test.mode(), 'suppressed')
      end)
    end)
  end)

  it('suppressedのまま別の子セッションへ移ると再表示する', function()
    run(function()
      with_open_session('child1', function()
        activity.apply({ sessionId = 'child1', parent = 'root', rows = {} })
      end)
      activity.close()
      check_eq(activity._test.window(), nil)
      with_open_session('child2', function()
        activity.apply({ sessionId = 'child2', parent = 'root', rows = {} })
        check_true(activity._test.window() ~= nil)
        check_eq(activity._test.mode(), 'auto')
      end)
    end)
  end)

  it('開いているセッションと一致しないsnapshotではparentを根拠に表示しない', function()
    run(function()
      with_open_session('other', function()
        activity.apply({ sessionId = 'child', parent = 'root', rows = {} })
        check_eq(activity._test.window(), nil)
      end)
      with_open_session('child', function()
        activity.apply({ sessionId = 'child', parent = 'root', rows = {} })
        check_true(activity._test.window() ~= nil)
      end)
    end)
  end)

  it('裏タブでの更新からチャットタブへ戻ると一覧を出す', function()
    run(function()
      local chat_tab_page = vim.api.nvim_get_current_tabpage()
      vim.cmd('tabnew')
      with_open_session('child', function()
        activity.apply({ sessionId = 'child', parent = 'root', rows = {} })
        check_eq(activity._test.window(), nil)
      end)
      vim.api.nvim_set_current_tabpage(chat_tab_page)
      vim.api.nvim_exec_autocmds('WinEnter', {})
      with_open_session('child', function()
        check_true(vim.wait(500, function()
          return activity._test.window() ~= nil
        end))
      end)
    end)
  end)

  it('manualで開いた一覧はセッションが変わっても閉じない', function()
    run(function()
      activity.apply({ sessionId = 'root', rows = {} })
      activity.toggle()
      check_eq(activity._test.mode(), 'manual')
      activity.apply({ sessionId = 'child', parent = 'root', rows = {} })
      check_eq(activity._test.mode(), 'manual')
      check_true(activity._test.window() ~= nil)
    end)
  end)

  it('閉じたあとは同じセッションでは新しい行が来ても自動で出さない', function()
    run(function()
      activity.apply({ sessionId = 's1', rows = { row('a', 'running') } })
      activity.close()
      activity.apply({ sessionId = 's1', rows = { row('a', 'completed') } })
      check_eq(activity._test.window(), nil)
      activity.apply({ sessionId = 's1', rows = { row('a', 'completed'), row('b', 'running') } })
      check_eq(activity._test.window(), nil)
      activity.apply({ sessionId = 's2', rows = { row('b', 'running') } })
      check_true(activity._test.window() ~= nil and vim.api.nvim_win_is_valid(activity._test.window()))
    end)
  end)

  it('bufferが消えても表示し直せる', function()
    run(function()
      activity.apply({ rows = { row('a', 'running') } })
      local buf = activity._test.buffer()
      check_true(buf ~= nil)
      pcall(vim.cmd, 'bwipeout! ' .. buf)
      activity.apply({ rows = { row('a', 'running'), row('b', 'running') } })
      check_true(activity._test.buffer() ~= nil and vim.api.nvim_buf_is_valid(activity._test.buffer()))
      check_true(activity._test.window() ~= nil and vim.api.nvim_win_is_valid(activity._test.window()))
    end)
  end)

  it('狭い履歴窓でも履歴を潰さない', function()
    run(function()
      vim.cmd('vsplit')
      local other = vim.api.nvim_get_current_win()
      vim.api.nvim_win_set_width(history_win, 20)
      local ok, err = pcall(function()
        activity.apply({ rows = { row('a', 'running', 0, string.rep('長', 100)) } })
        local win = activity._test.window()
        check_true(win ~= nil)
        check_true(vim.api.nvim_win_get_width(history_win) > 1)
        check_true(vim.api.nvim_win_get_width(win) <= 10)
      end)
      pcall(vim.api.nvim_win_close, other, true)
      if not ok then
        error(err, 0)
      end
    end)
  end)

  it('tickではカーソルを動かさない', function()
    run(function()
      activity.apply({ rows = { row('a', 'running'), row('b', 'running') } })
      local win = activity._test.window()
      vim.api.nvim_win_set_cursor(win, { 2, 0 })
      activity.render()
      check_eq(vim.api.nvim_win_get_cursor(win)[1], 2)
    end)
  end)

  it('clearで閉じて状態を戻す', function()
    run(function()
      activity.apply({ rows = { row('a', 'running') } })
      activity.clear()
      check_eq(activity._test.window(), nil)
      check_eq(activity._test.mode(), 'auto')
    end)
  end)

  it('キーを割り当てる', function()
    run(function()
      activity.apply({ rows = { row('a', 'running') } })
      local mapped = {}
      for _, map in ipairs(vim.api.nvim_buf_get_keymap(activity._test.buffer(), 'n')) do
        mapped[map.lhs] = true
      end
      check_true(mapped['j'])
      check_true(mapped['k'])
      check_true(mapped['<CR>'])
      check_true(mapped['q'])
      check_true(mapped['u'])
    end)
  end)

  it('稼働中だけタイマーを動かす', function()
    run(function()
      activity.apply({ rows = { row('a', 'running') } })
      check_true(activity._test.timer_active())
      activity.apply({ rows = { row('a', 'completed') } })
      check_eq(activity._test.timer_active(), false)
    end)
  end)

  it('toggleは空でも開き、閉じると入力欄へ戻す', function()
    run(function()
      activity.apply({ rows = {} })
      activity.toggle()
      check_true(activity._test.window() ~= nil)
      check_eq(vim.api.nvim_get_current_win(), activity._test.window())
      check_eq(activity._test.mode(), 'manual')
      activity.close()
      check_eq(activity._test.window(), nil)
      check_eq(focus_calls, 1)
    end)
  end)

  it('並び替わっても選択中の行を指し続ける', function()
    run(function()
      activity.apply({ rows = { row('a', 'running', 0, 'aaa'), row('b', 'running', 0, 'bbb') } })
      activity.move(1)
      activity.apply({ rows = { row('b', 'running', 0, 'bbb'), row('a', 'running', 0, 'aaa') } })
      local line = vim.api.nvim_win_get_cursor(activity._test.window())[1]
      local text = vim.api.nvim_buf_get_lines(activity._test.buffer(), line - 1, line, false)[1]
      check_true(text:find('bbb', 1, true) ~= nil)
      local saved = package.loaded['dsh_nvim']
      local opened = nil
      package.loaded['dsh_nvim'] = {
        open = function(id)
          opened = id
        end,
      }
      local ok, err = pcall(activity.activate_selected)
      package.loaded['dsh_nvim'] = saved
      if not ok then
        error(err, 0)
      end
      check_eq(opened, 'b')
    end)
  end)

  it('別タブからtoggleするとチャットのタブへ移って開く', function()
    run(function()
      activity.apply({ rows = {} })
      vim.cmd('tabnew')
      activity.toggle()
      check_eq(vim.api.nvim_get_current_tabpage(), chat_tab)
      check_true(activity._test.window() ~= nil)
    end)
  end)

  it('チャットのタブを離れるとタイマーを止める', function()
    run(function()
      activity.apply({ rows = { row('a', 'running') } })
      check_true(activity._test.timer_active())
      vim.cmd('tabnew')
      check_eq(activity._test.timer_active(), false)
    end)
  end)

  it('親行を選ぶと親セッションを開く', function()
    run(function()
      activity.apply({ rows = { row('a', 'running') }, parent = 'root' })
      local saved = package.loaded['dsh_nvim']
      local opened = nil
      package.loaded['dsh_nvim'] = {
        open = function(id)
          opened = id
        end,
        go_parent = function()
          opened = 'root'
        end,
      }
      local ok, err = pcall(activity.activate_selected)
      package.loaded['dsh_nvim'] = saved
      if not ok then
        error(err, 0)
      end
      check_eq(opened, 'root')
    end)
  end)

  it('extmarkはマルチバイトでもバイト位置で置く', function()
    run(function()
      activity.apply({ rows = { row('a', 'running', 61000, 'あいう') } })
      local buf = activity._test.buffer()
      local line = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
      local mark_col, mark_end, time_col, time_end
      for _, found in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
        local hl = found[4].hl_group
        if hl == 'DshActivityRunning' then
          mark_col, mark_end = found[3], found[4].end_col
        elseif hl == 'DshActivityTime' then
          time_col, time_end = found[3], found[4].end_col
        end
      end
      check_eq(mark_col, 0)
      check_eq(mark_end, #'●')
      check_true(time_col ~= nil)
      check_eq(line:sub(time_col + 1, time_end), '1分1秒')
    end)
  end)

  it('toggleは履歴窓の右に通常の分割で開く', function()
    run(function()
      activity.apply({ rows = { row('a', 'running') } })
      vim.cmd('split')
      local other = vim.api.nvim_get_current_win()
      activity.toggle()
      local win = activity._test.window()
      check_true(win ~= nil)
      check_eq(vim.api.nvim_win_get_config(win).relative, '')
      check_true(vim.api.nvim_win_get_position(win)[2] > vim.api.nvim_win_get_position(history_win)[2])
      check_eq(vim.api.nvim_get_current_win(), win)
      pcall(vim.api.nvim_win_close, other, true)
    end)
  end)

  it('履歴窓を閉じると一覧も閉じる', function()
    run(function()
      activity.apply({ rows = { row('a', 'running') } })
      check_true(activity._test.window() ~= nil)
      local history = history_win
      history_win = nil
      vim.api.nvim_win_close(history, true)
      check_eq(activity._test.window(), nil)
    end)
  end)
end)

describe('activity jobs', function()
  local function job_row(id, state)
    return { id = id, kind = 'job', state = state, title = 'bash: ' .. id, elapsedMs = 0 }
  end

  it('xは2回目で停止する', function()
    run(function()
      activity.apply({ rows = { job_row('j1', 'running') } })
      local killed = nil
      local saved = package.loaded['dsh_nvim']
      package.loaded['dsh_nvim'] = {
        kill_job = function(id)
          killed = id
        end,
      }
      activity.stop_selected()
      check_eq(killed, nil)
      check_eq(activity._test.armed_key(), 'job:j1')
      activity.stop_selected()
      check_eq(killed, 'j1')
      check_eq(activity._test.armed_key(), nil)
      package.loaded['dsh_nvim'] = saved
    end)
  end)

  it('移動すると停止のarmを解除する', function()
    run(function()
      activity.apply({ rows = { job_row('j1', 'running'), job_row('j2', 'running') } })
      local saved = package.loaded['dsh_nvim']
      package.loaded['dsh_nvim'] = { kill_job = function() end }
      activity.stop_selected()
      check_eq(activity._test.armed_key(), 'job:j1')
      activity.move(1)
      check_eq(activity._test.armed_key(), nil)
      package.loaded['dsh_nvim'] = saved
    end)
  end)

  it('閉じると停止のarmを解除する', function()
    run(function()
      activity.apply({ rows = { job_row('j1', 'running') } })
      local saved = package.loaded['dsh_nvim']
      package.loaded['dsh_nvim'] = { kill_job = function() end }
      activity.stop_selected()
      check_eq(activity._test.armed_key(), 'job:j1')
      activity.close()
      check_eq(activity._test.armed_key(), nil)
      package.loaded['dsh_nvim'] = saved
    end)
  end)

  it('行が実行中でなくなると停止のarmを解除する', function()
    run(function()
      activity.apply({ rows = { job_row('j1', 'running') } })
      local saved = package.loaded['dsh_nvim']
      package.loaded['dsh_nvim'] = { kill_job = function() end }
      activity.stop_selected()
      check_eq(activity._test.armed_key(), 'job:j1')
      activity.apply({ rows = { job_row('j1', 'completed') } })
      check_eq(activity._test.armed_key(), nil)
      package.loaded['dsh_nvim'] = saved
    end)
  end)

  it('q以外で出力窓を閉じてもunfollowする', function()
    run(function()
      activity.apply({ sessionId = 's1', rows = { job_row('j1', 'running') } })
      local unfollowed = nil
      local saved = package.loaded['dsh_nvim']
      package.loaded['dsh_nvim'] = {
        follow_job = function() end,
        unfollow_job = function(id)
          unfollowed = id
        end,
      }
      activity.activate_selected()
      local win = activity._test.output_window()
      check_true(win ~= nil)
      vim.api.nvim_win_close(win, true)
      check_eq(unfollowed, 'j1')
      check_eq(activity._test.output_window(), nil)
      package.loaded['dsh_nvim'] = saved
    end)
  end)

  it('セッションを切り替えると出力窓を閉じる', function()
    run(function()
      activity.apply({ sessionId = 's1', rows = { job_row('j1', 'running') } })
      local unfollowed = nil
      local saved = package.loaded['dsh_nvim']
      package.loaded['dsh_nvim'] = {
        follow_job = function() end,
        unfollow_job = function(id)
          unfollowed = id
        end,
      }
      activity.activate_selected()
      check_true(activity._test.output_window() ~= nil)
      activity.apply({ sessionId = 's2', rows = { job_row('j1', 'running') } })
      check_eq(activity._test.output_window(), nil)
      check_eq(unfollowed, 'j1')
      package.loaded['dsh_nvim'] = saved
    end)
  end)

  it('遅れて届いたfollowエラーは別のjobの窓を閉じない', function()
    run(function()
      activity.apply({ sessionId = 's1', rows = { job_row('j1', 'running'), job_row('j2', 'running') } })
      local callbacks = {}
      local saved = package.loaded['dsh_nvim']
      package.loaded['dsh_nvim'] = {
        follow_job = function(id, callback)
          callbacks[id] = callback
        end,
        unfollow_job = function() end,
      }
      activity.activate_selected()
      check_eq(activity._test.output_job(), 'j1')
      activity.move(1)
      activity.activate_selected()
      check_eq(activity._test.output_job(), 'j2')
      callbacks['j1']({ message = 'boom' })
      check_eq(activity._test.output_job(), 'j2')
      check_true(activity._test.output_window() ~= nil)
      package.loaded['dsh_nvim'] = saved
    end)
  end)

  it('job行を選ぶと出力を開き、閉じるとunfollowする', function()
    run(function()
      activity.apply({ rows = { job_row('j1', 'running') } })
      local followed, unfollowed = nil, nil
      local saved = package.loaded['dsh_nvim']
      package.loaded['dsh_nvim'] = {
        follow_job = function(id, callback)
          followed = id
          if callback ~= nil then
            callback(nil, { started = true })
          end
        end,
        unfollow_job = function(id)
          unfollowed = id
        end,
      }
      activity.activate_selected()
      check_eq(followed, 'j1')
      check_true(activity._test.output_window() ~= nil)
      activity.apply_output({
        jobId = 'j1',
        frame = { type = 'output', chunks = { { text = 'hello\nwor' } }, next = 9 },
      })
      local buf = activity._test.output_buffer()
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      check_eq(lines[1], 'hello')
      activity.apply_output({
        jobId = 'j1',
        frame = { type = 'output', chunks = { { text = 'ld\n' } }, next = 12 },
      })
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      check_eq(lines[1], 'hello')
      check_eq(lines[2], 'world')
      activity.apply_output({ jobId = 'j1', frame = { type = 'status', status = 'completed' } })
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      check_eq(lines[3], '[completed]')
      activity.close_output()
      check_eq(unfollowed, 'j1')
      check_eq(activity._test.output_window(), nil)
      package.loaded['dsh_nvim'] = saved
    end)
  end)
end)
