local ui = require('dsh_nvim.ui')

local function with_vim_ui(run)
  ui.reset()
  local saved_select = vim.ui.select
  local saved_input = vim.ui.input
  local saved_notify = vim.notify
  local seen = {}
  vim.ui.select = function(items, opts, on_choice)
    seen[#seen + 1] = { kind = 'select', items = items, opts = opts, on_choice = on_choice }
  end
  vim.ui.input = function(opts, on_confirm)
    seen[#seen + 1] = { kind = 'input', opts = opts, on_confirm = on_confirm }
  end
  vim.notify = function(message, level, opts)
    seen[#seen + 1] = { kind = 'notify', message = message, level = level, opts = opts }
  end
  local ok, err = pcall(run, seen)
  vim.ui.select = saved_select
  vim.ui.input = saved_input
  vim.notify = saved_notify
  ui.reset()
  if not ok then
    error(err, 2)
  end
end

describe('ui.configure', function()
  it('既定ではvim.uiとvim.notifyへ委譲する', function()
    with_vim_ui(function(seen)
      local on_choice = function() end
      local on_confirm = function() end
      ui.select({ 'a' }, { prompt = 'p' }, on_choice)
      ui.input({ prompt = 'i' }, on_confirm)
      ui.notify('hello', vim.log.levels.INFO)
      check_eq(seen[1].kind, 'select')
      check_eq(seen[1].items, { 'a' })
      check_eq(seen[1].opts, { prompt = 'p' })
      check_true(seen[1].on_choice == on_choice)
      check_eq(seen[2].kind, 'input')
      check_eq(seen[2].opts, { prompt = 'i' })
      check_true(seen[2].on_confirm == on_confirm)
      check_eq(seen[3].kind, 'notify')
      check_eq(seen[3].message, 'hello')
      check_eq(seen[3].level, vim.log.levels.INFO)
    end)
  end)

  it('configureした関数を優先する', function()
    with_vim_ui(function(seen)
      local calls = {}
      ui.configure({
        select = function(items, opts, on_choice)
          calls[#calls + 1] = { kind = 'select', items = items, opts = opts }
          on_choice(items[1])
        end,
        input = function(opts, on_confirm)
          calls[#calls + 1] = { kind = 'input', opts = opts }
          on_confirm('typed')
        end,
        notify = function(message, level)
          calls[#calls + 1] = { kind = 'notify', message = message, level = level }
        end,
      })
      local chosen = nil
      ui.select({ 'x' }, { prompt = 'p' }, function(choice)
        chosen = choice
      end)
      local typed = nil
      ui.input({ prompt = 'i' }, function(text)
        typed = text
      end)
      ui.notify('msg', vim.log.levels.WARN)
      check_eq(chosen, 'x')
      check_eq(typed, 'typed')
      check_eq(calls[1].kind, 'select')
      check_eq(calls[1].items, { 'x' })
      check_eq(calls[2].kind, 'input')
      check_eq(calls[2].opts, { prompt = 'i' })
      check_eq(calls[3].kind, 'notify')
      check_eq(calls[3].message, 'msg')
      check_eq(calls[3].level, vim.log.levels.WARN)
      check_eq(#seen, 0)
    end)
  end)

  it('renderersでkindごとの描画を差し替える', function()
    ui.reset()
    ui.configure({
      renderers = {
        assistant = function(lines, kinds, _marks, item)
          lines[#lines + 1] = 'custom:' .. item.text
          kinds[#kinds + 1] = 'other'
        end,
      },
    })
    local bufnr = vim.api.nvim_create_buf(false, true)
    local ok, err = pcall(ui.render, bufnr, {
      { kind = 'assistant', id = 'a1', seq = 1, text = 'hi', streaming = false },
      { kind = 'notice', id = 'n1', seq = 2, level = 'info', text = 'note' },
    })
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    ui.reset()
    vim.api.nvim_buf_delete(bufnr, { force = true })
    if not ok then
      error(err, 2)
    end
    check_eq(lines[1], ' custom:hi')
    check_true(lines[2]:find('! [info] note', 1, true) ~= nil)
  end)

  it('show_keysフックを優先する', function()
    ui.reset()
    local seen = nil
    ui.configure({
      show_keys = function(filter)
        seen = filter
        return 'custom-buf'
      end,
    })
    check_eq(ui.show_keys('word'), 'custom-buf')
    check_eq(seen, 'word')
    ui.reset()
  end)

  it('resetで既定に戻る', function()
    ui.configure({ select = function() end })
    check_true(ui.hook('select') ~= nil)
    ui.reset()
    check_eq(ui.hook('select'), nil)
  end)

  it('不明なキーを拒否する', function()
    local ok, err = pcall(ui.configure, { unknown = function() end })
    check_eq(ok, false)
    check_true(tostring(err):find('unknown', 1, true) ~= nil)
  end)

  it('関数以外を拒否する', function()
    local select_ok = pcall(ui.configure, { select = 'not a function' })
    local table_ok = pcall(ui.configure, { renderers = 'not a table' })
    local renderer_ok = pcall(ui.configure, { renderers = { assistant = 'not a function' } })
    check_eq(select_ok, false)
    check_eq(table_ok, false)
    check_eq(renderer_ok, false)
    check_eq(ui.hook('select'), nil)
    ui.reset()
  end)

  it('setupのuiをconfigureへ渡す', function()
    local custom = function() end
    local ok, err = pcall(function()
      require('dsh_nvim').setup({ ui = { select = custom } })
      check_true(ui.hook('select') == custom)
    end)
    ui.reset()
    if not ok then
      error(err, 2)
    end
  end)
end)
