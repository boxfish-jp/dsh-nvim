local support = require('support')
local close_extra_tabs = support.close_extra_tabs
local status_line = support.status_line

package.loaded['dsh_nvim.bridge'] = nil
package.loaded['dsh_nvim'] = nil
package.loaded['dsh_nvim.init'] = nil

local function check_padded_line(bufnr, lnum, text, right_aligned)
  local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1]
  local padding, rest = line:match('^( *)(.*)$')
  local body = rest:gsub(' +$', '')
  check_eq(body, text)
  check_true(#padding >= 1)
  if not right_aligned then
    check_eq(#padding, 1)
    return
  end
  local winid = vim.fn.win_findbuf(bufnr)[1]
  check_true(winid ~= nil)
  local available = vim.api.nvim_win_get_width(winid) - vim.fn.getwininfo(winid)[1].textoff
  check_true(vim.fn.strdisplaywidth(padding .. body) <= available - 1)
end

local function reset_init()
  package.loaded['dsh_nvim'] = nil
  package.loaded['dsh_nvim.init'] = nil
  package.loaded['dsh_nvim.chat'] = nil
  close_extra_tabs()
end

local saved_select
local saved_input
local saved_notify
local select_script
local input_text
local notified
local notified_levels

local bridge_options = nil
local bridge_responses = {}
local open_count = 0
local pending_ready = {}

package.loaded['dsh_nvim.bridge'] = {
  open = function(options, on_ready)
    bridge_options = options
    open_count = open_count + 1
    local scripted = table.remove(bridge_responses, 1)
    if scripted ~= nil and scripted.defer then
      pending_ready[#pending_ready + 1] = on_ready
      return
    end
    if scripted == nil then
      on_ready(nil, {
        request = function() end,
        close = function() end,
      })
      return
    end
    on_ready(scripted.err, scripted.handle)
  end,
}

local function stub_ui(select_answers, text)
  saved_select = vim.ui.select
  saved_input = vim.ui.input
  saved_notify = vim.notify
  select_script = select_answers
  input_text = text
  notified = {}
  notified_levels = {}
  vim.ui.select = function(items, options, callback)
    local scripted = table.remove(select_script, 1)
    if scripted == nil then
      callback(nil)
      return
    end
    callback(items[scripted])
  end
  vim.ui.input = function(options, callback)
    callback(input_text)
  end
  vim.notify = function(message, level)
    notified[#notified + 1] = message
    notified_levels[#notified_levels + 1] = level
  end
end

local function unstub_ui()
  vim.ui.select = saved_select
  vim.ui.input = saved_input
  vim.notify = saved_notify
end

local function fresh_init(config)
  reset_init()
  local fresh = require('dsh_nvim')
  bridge_options = nil
  bridge_responses = {}
  open_count = 0
  fresh.setup(config or { bridge_entry = 'test/lua/run.lua' })
  pending_ready = {}
  return fresh
end

local function with_env(values, fn)
  local saved = {}
  for name in pairs(values) do
    saved[name] = vim.env[name]
    vim.env[name] = values[name]
  end
  local ok, err = pcall(fn)
  for name in pairs(values) do
    vim.env[name] = saved[name]
  end
  if not ok then
    error(err, 2)
  end
end

local function without_env(names, fn)
  local saved = {}
  for _, name in ipairs(names) do
    saved[name] = vim.env[name]
    vim.env[name] = nil
  end
  local ok, err = pcall(fn)
  for _, name in ipairs(names) do
    vim.env[name] = saved[name]
  end
  if not ok then
    error(err, 2)
  end
end

local env_names = { 'DSH_NVIM_NODE', 'DSH_NVIM_BRIDGE' }

local function bare_init()
  reset_init()
  bridge_options = nil
  bridge_responses = {}
  open_count = 0
  pending_ready = {}
  return require('dsh_nvim')
end

local function with_stubs(select_answers, text, fn)
  stub_ui(select_answers, text)
  local ok, err = pcall(fn)
  unstub_ui()
  if not ok then
    error(err, 2)
  end
end

local function title_bar(text)
  return '%#DshNvimWinbarBrand#dsh%* %#DshNvimWinbarTitle#' .. text .. '%*'
end

local function meta_bar(route, permission)
  return ' ' .. route .. ' · ' .. permission .. ' '
end

local function input_winbar(winid)
  return vim.api.nvim_get_option_value('winbar', { win = winid })
end

describe('init connect', function()
  it('接続先なしを落とす', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      fresh.connect('')
      check_eq(#notified, 1)
      check_eq(bridge_options, nil)
    end)
  end)
  it('setupなしのconnectを穏当に落とす', function()
    with_stubs({}, nil, function()
      without_env(env_names, function()
        reset_init()
        bridge_options = nil
        bridge_responses = {}
        open_count = 0
        pending_ready = {}
        local fresh = require('dsh_nvim')
        fresh.connect('http://x/?token=t')
        check_eq(open_count, 0)
        check_eq(bridge_options, nil)
        check_eq(#notified, 1)
        check_true(notified[1]:find('setup') ~= nil)
      end)
    end)
  end)
  it('読めないentryを落とす', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init({ bridge_entry = 'no/such/file.ts' })
      fresh.connect('http://x/?token=t')
      check_eq(#notified, 1)
      check_eq(bridge_options, nil)
    end)
  end)
  it('未接続のコマンドを落とす', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      fresh.list()
      fresh.prompt()
      fresh.shutdown()
      check_eq(#notified, 3)
    end)
  end)
  it('接続中の再connectを断る', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      check_eq(open_count, 1)
      fresh.connect('http://y/?token=t')
      check_eq(open_count, 1)
      check_eq(#notified, 2)
      check_true(notified[2]:find('DshShutdown') ~= nil)
    end)
  end)
  it('hello待ちの二連打で二重起動しない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { defer = true } }
      fresh.connect('http://x/?token=t')
      check_eq(open_count, 1)
      check_eq(#notified, 0)
      fresh.connect('http://y/?token=t')
      check_eq(open_count, 1)
      check_eq(#notified, 1)
      check_true(notified[1]:find('DshShutdown') ~= nil)
    end)
  end)
  it('接続失敗のスタックトレースを理由1行に要約する', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { defer = true } }
      fresh.connect('http://127.0.0.1:9/?token=t')
      bridge_options.on_log(
        'node:internal/modules/run_main:107\n    triggerUncaughtException(\n    ^\nbridge startup failed: Error\nconnect to http://127.0.0.1:9/connect failed\nError: connect to http://127.0.0.1:9/connect failed\n    at fetch (node:internal/deps/undici:1:1)\nTypeError\nfetch failed\nTypeError: fetch failed\nError: connect ECONNREFUSED 127.0.0.1:9'
      )
      check_eq(#notified, 0)
      pending_ready[1]('hello に失敗しました: channel closed')
      check_eq(notified, {
        'dsh-nvim: 接続できませんでした: connect ECONNREFUSED 127.0.0.1:9（URL・サーバ・tokenを確認してください）',
      })
    end)
  end)
  it('警告行を理由に選ばない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { defer = true } }
      fresh.connect('http://127.0.0.1:9/?token=t')
      bridge_options.on_log(
        'Error:\nTypeError:\n(node:1234) ExperimentalWarning: something is experimental\n(Use `node --trace-warnings ...` to show where the warning was created)\n^^^\nconnect to http://127.0.0.1:9/connect failed\nfetch failed\nError: connect ECONNREFUSED 127.0.0.1:9'
      )
      pending_ready[1]('hello に失敗しました: channel closed')
      check_eq(notified, {
        'dsh-nvim: 接続できませんでした: connect ECONNREFUSED 127.0.0.1:9（URL・サーバ・tokenを確認してください）',
      })
    end)
  end)
  it('通知にtokenを含めない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { defer = true } }
      fresh.connect('http://x/?token=t')
      bridge_options.on_log('bridge startup failed: Error\nfailed at http://127.0.0.1:9/?token=leaked-secret')
      pending_ready[1]('hello に失敗しました: channel closed')
      check_eq(#notified, 1)
      check_true(notified[1]:find('leaked-secret', 1, true) == nil)
      check_true(notified[1]:find('token=[redacted]', 1, true) ~= nil)
    end)
  end)
  it('cookieの無い接続失敗も潰さない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { defer = true } }
      fresh.connect('http://x/?token=t')
      bridge_options.on_log('bridge startup failed: Error\nconnect response carried no cookie')
      pending_ready[1]('hello に失敗しました: channel closed')
      check_eq(notified, {
        'dsh-nvim: 接続できませんでした: connect response carried no cookie（URL・サーバ・tokenを確認してください）',
      })
    end)
  end)
  it('hello失敗の具体的な理由は起動ログで上書きしない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { defer = true } }
      fresh.connect('http://x/?token=t')
      bridge_options.on_log('some startup log reason')
      pending_ready[1]('hello に失敗しました: down')
      check_eq(
        notified,
        { 'dsh-nvim: 接続できませんでした: down（URL・サーバ・tokenを確認してください）' }
      )
    end)
  end)
  it('ログ無しの沈黙死は理由無しで知らせる', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { defer = true } }
      fresh.connect('http://x/?token=t')
      pending_ready[1]('hello に失敗しました: channel closed')
      check_eq(
        notified,
        { 'dsh-nvim: 接続できませんでした（URL・サーバ・tokenを確認してください）' }
      )
    end)
  end)
  it('接続URLの形式違いを要約する', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { defer = true } }
      fresh.connect('http://x/')
      bridge_options.on_log('usage: dsh-nvim <token-url>')
      pending_ready[1]('hello に失敗しました: channel closed')
      check_eq(notified, {
        'dsh-nvim: 接続できませんでした: 接続URLの形式が違います（token付きのURLを確認してください）',
      })
    end)
  end)
  it('node不足の理由はそのまま伝える', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        { err = 'dsh-nvim: node が見つかりません。setup({ node_cmd = "..." }) で指定してください' },
      }
      fresh.connect('http://x/?token=t')
      check_eq(
        notified,
        { 'dsh-nvim: node が見つかりません。setup({ node_cmd = "..." }) で指定してください' }
      )
    end)
  end)
  it('接続後のログも意味のある1行だけ出す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      bridge_options.on_log('Error\nruntime exploded\n    at somewhere (file:1:1)')
      bridge_options.on_log('   ')
      check_eq(notified, { 'dsh-nvim: 接続しました', 'dsh-nvim: runtime exploded' })
    end)
  end)
end)

describe('init on_connected', function()
  it('接続で購読者に知らせる', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local calls = 0
      fresh.on_connected(function()
        calls = calls + 1
      end)
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      check_eq(calls, 1)
    end)
  end)
  it('失敗では知らせない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local calls = 0
      fresh.on_connected(function()
        calls = calls + 1
      end)
      bridge_responses = { { err = 'no cookie' } }
      fresh.connect('http://x/?token=t')
      check_eq(calls, 0)
    end)
  end)
  it('解除で止まり二重解除も安全', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local calls = 0
      local unwatch = fresh.on_connected(function()
        calls = calls + 1
      end)
      unwatch()
      unwatch()
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      check_eq(calls, 0)
    end)
  end)
  it('購読者の失敗は隔てる', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local calls = 0
      fresh.on_connected(function()
        error('boom')
      end)
      fresh.on_connected(function()
        calls = calls + 1
      end)
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      check_eq(calls, 1)
      check_true(notified[#notified]:find('boom') ~= nil)
    end)
  end)
  it('関数以外の購読を拒む', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local accepted = pcall(fresh.on_connected, 'listener')
      check_eq(accepted, false)
    end)
  end)
  it('一覧の取り直しでは知らせない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local calls = 0
      fresh.on_connected(function()
        calls = calls + 1
      end)
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if callback ~= nil then
                callback(nil, { sessions = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      check_eq(calls, 1)
      fresh.sessions(function() end)
      check_eq(calls, 1)
    end)
  end)
end)

describe('init env fallback', function()
  it('setupなしでもenvがあれば繋ぐ', function()
    with_stubs({}, nil, function()
      with_env({ DSH_NVIM_NODE = 'env-node', DSH_NVIM_BRIDGE = 'test/lua/run.lua' }, function()
        local fresh = bare_init()
        bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
        fresh.connect('http://x/?token=t')
        check_eq(open_count, 1)
        check_eq(bridge_options.node_cmd, 'env-node')
        check_eq(bridge_options.bridge_entry, 'test/lua/run.lua')
      end)
    end)
  end)
  it('setup省略時はenvで補う', function()
    with_stubs({}, nil, function()
      with_env({ DSH_NVIM_NODE = 'env-node', DSH_NVIM_BRIDGE = 'test/lua/run.lua' }, function()
        local fresh = bare_init()
        fresh.setup()
        bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
        fresh.connect('http://x/?token=t')
        check_eq(open_count, 1)
        check_eq(bridge_options.node_cmd, 'env-node')
        check_eq(bridge_options.bridge_entry, 'test/lua/run.lua')
      end)
    end)
  end)
  it('field省略時はenvで補う', function()
    with_stubs({}, nil, function()
      with_env({ DSH_NVIM_NODE = 'env-node' }, function()
        local fresh = bare_init()
        fresh.setup({ bridge_entry = 'test/lua/run.lua' })
        bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
        fresh.connect('http://x/?token=t')
        check_eq(open_count, 1)
        check_eq(bridge_options.node_cmd, 'env-node')
        check_eq(bridge_options.bridge_entry, 'test/lua/run.lua')
      end)
    end)
  end)
  it('明示引数がenvに勝つ', function()
    with_stubs({}, nil, function()
      with_env({ DSH_NVIM_NODE = 'env-node', DSH_NVIM_BRIDGE = 'env-bridge' }, function()
        local fresh = bare_init()
        fresh.setup({ node_cmd = 'given-node', bridge_entry = 'test/lua/run.lua' })
        bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
        fresh.connect('http://x/?token=t')
        check_eq(open_count, 1)
        check_eq(bridge_options.node_cmd, 'given-node')
        check_eq(bridge_options.bridge_entry, 'test/lua/run.lua')
      end)
    end)
  end)
  it('envもなければ親切に断る', function()
    with_stubs({}, nil, function()
      without_env(env_names, function()
        local fresh = bare_init()
        fresh.connect('http://x/?token=t')
        check_eq(open_count, 0)
        check_eq(bridge_options, nil)
        check_eq(#notified, 1)
        check_true(notified[1]:find('setup') ~= nil)
      end)
    end)
  end)
end)

describe('init flow', function()
  it('一覧から開いて描く', function()
    with_stubs({ 1 }, nil, function()
      local fresh = fresh_init()
      local requests = {}
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              requests[#requests + 1] = { method = method, params = params }
              if method == 'sessions.list' then
                callback(nil, { sessions = { { id = 's1', title = 'T', status = 'idle' } } })
              elseif method == 'session.open' then
                callback(nil, {
                  sessionId = 's1',
                  state = { status = 'idle', hasMore = false },
                  items = { { kind = 'user', id = 'e1', seq = 1, text = 'hello' } },
                  revision = 1,
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      check_true(bridge_options ~= nil)
      fresh.list()
      local transcript = fresh.current_transcript_buffer()
      check_eq(#vim.api.nvim_buf_get_lines(transcript, 0, -1, false), 1)
      check_padded_line(transcript, 1, '> hello', true)
      check_eq(requests[1].method, 'sessions.list')
      check_eq(requests[2].method, 'session.open')
      check_eq(requests[2].params, { sessionId = 's1' })
    end)
  end)
  it('一覧に作業場所を添える', function()
    with_stubs({ 1 }, nil, function()
      local fresh = fresh_init()
      local labels = {}
      local raw_select = vim.ui.select
      vim.ui.select = function(items, options, callback)
        for _, item in ipairs(items) do
          labels[#labels + 1] = options.format_item(item)
        end
        raw_select(items, options, callback)
      end
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 's1', title = 'T', status = 'idle', cwd = '/home/u/proj' },
                    { id = 's2', title = 'U', status = 'idle' },
                    { id = 's3', title = 'V', status = 'idle', cwd = '' },
                    { id = 's4', title = 'W', status = 'idle', cwd = 123 },
                  },
                })
              elseif method == 'session.open' then
                callback(nil, {
                  sessionId = 's1',
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 0,
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.list()
      check_eq(labels, { '○ T /home/u/proj', '○ U', '○ V', '○ W' })
    end)
  end)
  it('他sessionの通知を無視する', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      bridge_options.on_notification(
        'session.items',
        { sessionId = 's9', revision = 2, change = { kind = 'append', items = {} } }
      )
      check_eq(fresh.status(), 'dsh:idle')
    end)
  end)

  it('activity通知をactivityへ渡す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      local applied = {}
      local saved = package.loaded['dsh_nvim.activity']
      package.loaded['dsh_nvim.activity'] = {
        apply = function(params)
          applied[#applied + 1] = params
        end,
        clear = function() end,
      }
      bridge_options.on_notification('activity', { rows = { { id = 'a' } }, parent = 'p' })
      package.loaded['dsh_nvim.activity'] = saved
      check_eq(#applied, 1)
      check_eq(applied[1].parent, 'p')
    end)
  end)

  it('go_parentはmirrorの親セッションを開く', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local opened = {}
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 'child', title = 'C', status = 'idle', parentId = 'root' },
                    { id = 'root', title = 'R', status = 'idle' },
                  },
                })
              elseif method == 'session.open' then
                opened[#opened + 1] = params.sessionId
                callback(nil, {
                  sessionId = params.sessionId,
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 0,
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.sessions(function() end)
      fresh.open('child')
      fresh.go_parent()
      check_eq(opened[#opened], 'root')
    end)
  end)

  it('親が無ければgo_parentはエラーにする', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local opened = {}
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, { sessions = { { id = 'solo', title = 'S', status = 'idle' } } })
              elseif method == 'session.open' then
                opened[#opened + 1] = params.sessionId
                callback(nil, {
                  sessionId = params.sessionId,
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 0,
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.sessions(function() end)
      fresh.open('solo')
      local before = #opened
      fresh.go_parent()
      check_eq(#opened, before)
      check_true(notified[#notified]:find('親セッションがありません', 1, true) ~= nil)
    end)
  end)

  it('一覧が無くてもactivityの親に戻る', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local opened = {}
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'session.open' then
                opened[#opened + 1] = params.sessionId
                callback(nil, {
                  sessionId = params.sessionId,
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 0,
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('child')
      local saved = package.loaded['dsh_nvim.activity']
      package.loaded['dsh_nvim.activity'] = {
        parent = function()
          return 'child', 'root'
        end,
      }
      local ok, err = pcall(fresh.go_parent)
      package.loaded['dsh_nvim.activity'] = saved
      if not ok then
        error(err, 0)
      end
      check_eq(opened[#opened], 'root')
    end)
  end)

  it('activityの親をmirrorの親より優先する', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local opened = {}
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 'child', title = 'C', status = 'idle', parentId = 'mirror-root' },
                    { id = 'mirror-root', title = 'M', status = 'idle' },
                    { id = 'activity-root', title = 'A', status = 'idle' },
                  },
                })
              elseif method == 'session.open' then
                opened[#opened + 1] = params.sessionId
                callback(nil, {
                  sessionId = params.sessionId,
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 0,
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.sessions(function() end)
      fresh.open('child')
      local saved = package.loaded['dsh_nvim.activity']
      package.loaded['dsh_nvim.activity'] = {
        parent = function()
          return 'child', 'activity-root'
        end,
      }
      local ok, err = pcall(fresh.go_parent)
      package.loaded['dsh_nvim.activity'] = saved
      if not ok then
        error(err, 0)
      end
      check_eq(opened[#opened], 'activity-root')
    end)
  end)

  it('activityのsnapshotが別セッションならmirrorの親を使う', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local opened = {}
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 'child', title = 'C', status = 'idle', parentId = 'mirror-root' },
                    { id = 'mirror-root', title = 'M', status = 'idle' },
                  },
                })
              elseif method == 'session.open' then
                opened[#opened + 1] = params.sessionId
                callback(nil, {
                  sessionId = params.sessionId,
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 0,
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.sessions(function() end)
      fresh.open('child')
      local saved = package.loaded['dsh_nvim.activity']
      package.loaded['dsh_nvim.activity'] = {
        parent = function()
          return 'other-session', 'activity-root'
        end,
      }
      local ok, err = pcall(fresh.go_parent)
      package.loaded['dsh_nvim.activity'] = saved
      if not ok then
        error(err, 0)
      end
      check_eq(opened[#opened], 'mirror-root')
    end)
  end)

  local function connect_and_open_s1()
    local fresh = fresh_init()
    bridge_responses = {
      {
        err = nil,
        handle = {
          request = function(method, params, callback)
            if method == 'session.open' then
              callback(nil, {
                sessionId = 's1',
                state = { status = 'idle', hasMore = false },
                items = { { kind = 'user', id = 'e2', seq = 2, text = 'hello' } },
                revision = 1,
              })
            end
          end,
          close = function() end,
        },
      },
    }
    fresh.connect('http://x/?token=t')
    fresh.open('s1')
    return fresh
  end

  it('通知で表示中の窓へ折りたたみ設定を当てる', function()
    with_stubs({}, nil, function()
      local fresh = connect_and_open_s1()
      local bufnr = fresh.current_transcript_buffer()
      local winid = vim.fn.win_findbuf(bufnr)[1]
      check_true(winid ~= nil)
      vim.api.nvim_set_option_value('foldmethod', 'manual', { win = winid })
      vim.api.nvim_set_option_value('foldexpr', '', { win = winid })
      bridge_options.on_notification('session.items', {
        sessionId = 's1',
        revision = 2,
        change = {
          kind = 'append',
          items = { { kind = 'assistant', id = 'e3', seq = 3, text = 'world', streaming = false } },
        },
      })
      check_eq(vim.api.nvim_get_option_value('foldmethod', { win = winid }), 'expr')
      check_true(vim.api.nvim_get_option_value('foldexpr', { win = winid }):find('dsh_nvim_fold_expr', 1, true) ~= nil)
      check_eq(vim.api.nvim_get_option_value('foldlevel', { win = winid }), 0)
      check_padded_line(bufnr, 1, '> hello', true)
      check_padded_line(bufnr, 2, 'world', false)
    end)
  end)

  it('表示されていないセッションへの通知でも例外を出さない', function()
    with_stubs({}, nil, function()
      local fresh = connect_and_open_s1()
      local bufnr = fresh.current_transcript_buffer()
      local tabs = vim.api.nvim_list_tabpages()
      vim.api.nvim_set_current_tabpage(tabs[1])
      local scratch = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_set_current_buf(scratch)
      local ok = pcall(bridge_options.on_notification, 'session.items', {
        sessionId = 's1',
        revision = 2,
        change = {
          kind = 'append',
          items = { { kind = 'assistant', id = 'e3', seq = 3, text = 'world', streaming = false } },
        },
      })
      check_true(ok)
      check_padded_line(bufnr, 1, '> hello', true)
      check_padded_line(bufnr, 2, 'world', false)
      check_eq(fresh.status(), 'dsh:idle')
    end)
  end)

  it('通知でダイアログを出さず保留にする', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fake_handle = {
        request = function(method, params, callback)
          sent[#sent + 1] = { method = method, params = params }
          if method == 'sessions.list' then
            callback(nil, {
              sessions = {
                { id = 's1', title = '親', status = 'idle' },
                { id = 's2', title = '子', status = 'idle' },
              },
            })
          elseif callback ~= nil then
            callback(nil, {})
          end
        end,
        close = function() end,
      }
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = fake_handle } }
      fresh.connect('http://x/?token=t')
      bridge_options.on_notification('interaction', {
        request = { kind = 'approval', id = 'a1', sessionId = 's1', toolName = 'bash' },
      })
      check_eq(sent, {})
      check_eq(fresh.pending_icon('s1'), '!')
      check_eq(fresh.pending_icon('s2'), nil)
      local got = nil
      fresh.sessions(function(entries)
        got = entries
      end)
      check_eq(got[1].pending_icon, '!')
      check_eq(got[2].pending_icon, nil)
      local done = nil
      check_eq(
        fresh.respond_interaction({ id = 'a1', outcome = 'allowed-once' }, function(ok)
          done = ok
        end),
        true
      )
      check_eq(done, true)
      check_eq(sent[2], {
        method = 'interaction.respond',
        params = { id = 'a1', outcome = 'allowed-once' },
      })
      bridge_options.on_notification('interaction.closed', { id = 'a1', outcome = 'allowed-once' })
      check_eq(fresh.pending_icon('s1'), nil)
    end)
  end)
  it('質問の印は承認より弱くする', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      bridge_options.on_notification('interaction', {
        request = {
          kind = 'question',
          id = 'q1',
          sessionId = 's1',
          questions = { { id = 'qq', question = '?', options = { { label = 'A' } } } },
        },
      })
      check_eq(fresh.pending_icon('s1'), '?')
      bridge_options.on_notification('interaction', {
        request = { kind = 'approval', id = 'a1', sessionId = 's1', toolName = 'bash' },
      })
      check_eq(fresh.pending_icon('s1'), '!')
    end)
  end)
  it('不正な形のリクエストには印を出さない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      bridge_options.on_notification('interaction', {
        request = { kind = 'question', id = 'bad', sessionId = 's1', questions = {} },
      })
      check_eq(fresh.pending_icon('s1'), nil)
      bridge_options.on_notification('interaction', {
        request = { kind = 'approval', id = 'bad2', sessionId = 's1' },
      })
      check_eq(fresh.pending_icon('s1'), nil)
    end)
  end)
  it('不正な先頭の後にある有効な保留だけを選ぶ', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local sent = {}
      local fake_handle = {
        request = function(method, params, callback)
          sent[#sent + 1] = { method = method, params = params }
          if method == 'session.open' then
            callback(nil, {
              sessionId = 's1',
              state = { status = 'idle', hasMore = false },
              items = {},
              revision = 1,
            })
          elseif callback ~= nil then
            callback(nil, { accepted = true })
          end
        end,
        close = function() end,
      }
      bridge_responses = { { err = nil, handle = fake_handle } }
      fresh.connect('http://x/?token=t')
      bridge_options.on_notification('interaction', {
        request = { kind = 'question', id = 'bad', sessionId = 's1', questions = {} },
      })
      bridge_options.on_notification('interaction', {
        request = {
          kind = 'question',
          id = 'good',
          sessionId = 's1',
          questions = { { id = 'qq', question = '?', options = { { label = 'A' } } } },
        },
      })
      check_eq(fresh.pending_session(), nil)
      fresh.open('s1')
      check_eq(fresh.pending_session().id, 'good')
      check_eq(fresh.pending_icon('s1'), '?')
    end)
  end)
  it('応答失敗は1回だけ理由を伝える', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              callback({ code = -32002, message = 'boom' }, nil)
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      local results = {}
      check_eq(
        fresh.respond_interaction({ id = 'a1', outcome = 'rejected' }, function(ok)
          results[#results + 1] = ok
        end),
        true
      )
      check_eq(results, { false })
      check_eq(#notified, 2)
      check_eq(notified[2], 'dsh-nvim: boom')
    end)
  end)
  it('検索結果を選んで開く', function()
    with_stubs({ 1 }, nil, function()
      local raw_select = vim.ui.select
      vim.ui.select = function(items, options, callback)
        if options ~= nil and options.format_item ~= nil then
          for _, item in ipairs(items) do
            options.format_item(item)
          end
        end
        raw_select(items, options, callback)
      end
      local fresh = fresh_init()
      local requests = {}
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              requests[#requests + 1] = { method = method, params = params }
              if method == 'sessions.search' then
                callback(nil, { items = { { sessionId = 's9', snippet = '断片' } } })
              elseif method == 'session.open' then
                callback(nil, {
                  sessionId = 's9',
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 1,
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.search('断片')
      check_eq(requests[1].method, 'sessions.search')
      check_eq(requests[1].params, { query = '断片' })
      check_eq(requests[2].method, 'session.open')
      check_eq(requests[2].params, { sessionId = 's9' })
    end)
  end)
  it('壊れた通知を捨てる', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      bridge_options.on_notification('session.items', nil)
      bridge_options.on_notification('session.items', { sessionId = 's1' })
      bridge_options.on_notification('session.items', { sessionId = 's1', revision = 1 })
      bridge_options.on_notification('session.state', nil)
      bridge_options.on_notification('session.state', { sessionId = 's1' })
      bridge_options.on_notification('interaction', nil)
      bridge_options.on_notification('interaction.closed', nil)
      check_eq(fresh.status(), 'dsh:idle')
    end)
  end)
  it('重複通知で二重に応答要求を出さない', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fake_handle = {
        request = function(method, params, callback)
          sent[#sent + 1] = { method = method, params = params }
          if callback ~= nil then
            callback(nil, {})
          end
        end,
        close = function() end,
      }
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = fake_handle } }
      fresh.connect('http://x/?token=t')
      local note = { request = { kind = 'approval', id = 'a1', sessionId = 's1', toolName = 'bash' } }
      bridge_options.on_notification('interaction', note)
      bridge_options.on_notification('interaction', note)
      check_eq(sent, {})
      check_eq(fresh.pending_icon('s1'), '!')
    end)
  end)
  it('入力して送る', function()
    with_stubs({}, 'やれ', function()
      local sent = {}
      local fake_handle = {
        request = function(method, params, callback)
          sent[#sent + 1] = { method = method, params = params }
          if method == 'session.open' then
            callback(nil, {
              sessionId = 's1',
              state = { status = 'idle', hasMore = false },
              items = {},
              revision = 1,
            })
          elseif callback ~= nil then
            callback(nil, { accepted = true })
          end
        end,
        close = function() end,
      }
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = fake_handle } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      fresh.prompt()
      check_eq(sent[#sent].method, 'session.prompt')
      check_eq(sent[#sent].params, { sessionId = 's1', text = 'やれ' })
    end)
  end)
end)

describe('model and permission pickers', function()
  local catalog = {
    default = { provider = 'deepseek', model = 'chat' },
    groups = {
      {
        id = 'deepseek',
        name = 'DeepSeek',
        models = {
          {
            id = 'chat',
            name = 'Chat',
            efforts = { { id = 'low', name = 'Low' }, { id = 'high', name = 'High' } },
            defaultEffort = 'high',
          },
        },
      },
    },
    failures = {},
  }

  local function connected_with(responses, requests)
    local fresh = fresh_init()
    bridge_responses = {
      {
        err = nil,
        handle = {
          request = function(method, params, callback)
            if requests ~= nil then
              requests[#requests + 1] = { method = method, params = params }
            end
            local response = responses[method]
            if type(response) == 'function' then
              response = response(params)
            end
            if callback ~= nil then
              if type(response) == 'table' and response.__error ~= nil then
                callback({ message = response.__error })
              else
                callback(nil, response)
              end
            end
          end,
          close = function() end,
        },
      },
    }
    fresh.connect('http://x/?token=t')
    return fresh
  end

  local function connected_open(responses, requests)
    local fresh = connected_with(responses, requests)
    package.loaded['dsh_nvim.chat'] = {
      open = function() end,
      show_placeholder = function() end,
      update_winbar = function() end,
    }
    fresh.open('s1')
    return fresh
  end

  local open_response = {
    sessionId = 's1',
    state = { status = 'idle', hasMore = false },
    items = {},
    revision = 0,
  }

  it('モデルと既定エフォートを選んで送る', function()
    with_stubs({ 1, 1 }, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['models.list'] = catalog,
        ['session.selectModel'] = { selected = { provider = 'deepseek', model = 'chat', effort = 'high' } },
      }, requests)
      local prompts = {}
      local raw_select = vim.ui.select
      vim.ui.select = function(items, options, callback)
        prompts[#prompts + 1] = options.prompt
        raw_select(items, options, callback)
      end
      fresh.select_model()
      local select_request = nil
      for _, request in ipairs(requests) do
        if request.method == 'session.selectModel' then
          select_request = request
        end
      end
      check_eq(select_request.params, {
        sessionId = 's1',
        provider = 'deepseek',
        model = 'chat',
        effort = 'high',
      })
      check_eq(prompts, { 'model (default: deepseek/chat):', 'effort:' })
      check_true(notified[#notified]:find('model: deepseek/chat:high', 1, true) ~= nil)
    end)
  end)

  it('reasoningが無ければエフォートを省略する', function()
    with_stubs({ 1 }, nil, function()
      local plain = vim.deepcopy(catalog)
      plain.groups[1].models[1].efforts = {}
      plain.groups[1].models[1].defaultEffort = nil
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['models.list'] = plain,
        ['session.selectModel'] = { selected = { provider = 'deepseek', model = 'chat' } },
      }, requests)
      fresh.select_model()
      local select_request = nil
      for _, request in ipairs(requests) do
        if request.method == 'session.selectModel' then
          select_request = request
        end
      end
      check_eq(select_request.params, { sessionId = 's1', provider = 'deepseek', model = 'chat' })
    end)
  end)

  it('モデルとエフォートのformat_itemを組み立てる', function()
    with_stubs({ 1, 1 }, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['models.list'] = catalog,
        ['session.selectModel'] = { selected = { provider = 'deepseek', model = 'chat', effort = 'high' } },
      }, requests)
      local seen = {}
      local raw_select = vim.ui.select
      vim.ui.select = function(items, options, callback)
        seen[#seen + 1] = { items = items, options = options }
        raw_select(items, options, callback)
      end
      local ok, err = pcall(fresh.select_model)
      vim.ui.select = raw_select
      if not ok then
        error(err, 2)
      end
      check_eq(#seen, 2)
      check_eq(seen[1].options.format_item(seen[1].items[1]), 'Chat  DeepSeek (default)')
      check_eq(seen[2].options.format_item(seen[2].items[1]), 'High (default)')
      check_eq(seen[2].options.format_item(seen[2].items[2]), 'Low')
    end)
  end)

  it('権限のformat_itemを組み立てる', function()
    with_stubs({ 1 }, nil, function()
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['session.permission'] = {
          current = 'workspace-write',
          defaultPreset = 'workspace-write',
          options = {
            { value = 'read-only', name = 'read-only' },
            { value = 'workspace-write', name = 'workspace-write', description = '書ける' },
          },
        },
        ['session.command'] = { matched = true },
      })
      local seen = nil
      local raw_select = vim.ui.select
      vim.ui.select = function(items, options, callback)
        seen = { items = items, options = options }
        raw_select(items, options, callback)
      end
      local ok, err = pcall(fresh.select_permission)
      vim.ui.select = raw_select
      if not ok then
        error(err, 2)
      end
      check_eq(seen.options.format_item(seen.items[1]), 'read-only  read-only')
      check_eq(seen.options.format_item(seen.items[2]), 'workspace-write  default · workspace-write · 書ける')
      check_eq(seen.options.format_item(seen.items[3]), '+ 自由入力…')
    end)
  end)

  it('カタログ取得失敗を知らせる', function()
    with_stubs({}, nil, function()
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['models.list'] = { __error = 'catalog unavailable' },
      })
      fresh.select_model()
      check_true(notified[#notified]:find('catalog unavailable', 1, true) ~= nil)
    end)
  end)

  it('現在値と既定候補を重複なく並べる', function()
    with_stubs({ 1 }, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['session.permission'] = {
          current = 'workspace-write',
          defaultPreset = 'workspace-write',
          options = {
            { value = 'read-only', name = 'read-only' },
            { value = 'workspace-write', name = 'workspace-write' },
            { value = 'danger-full-access', name = 'danger-full-access' },
          },
        },
        ['session.command'] = { matched = true },
      }, requests)
      local labels = {}
      local prompts = {}
      local raw_select = vim.ui.select
      vim.ui.select = function(items, options, callback)
        prompts[#prompts + 1] = options.prompt
        for _, item in ipairs(items) do
          labels[#labels + 1] = options.format_item(item)
        end
        raw_select(items, options, callback)
      end
      local ok, err = pcall(fresh.select_permission)
      vim.ui.select = raw_select
      if not ok then
        error(err, 2)
      end
      check_eq(prompts, { 'permission (current: workspace-write):' })
      check_eq(labels, {
        'read-only  read-only',
        'workspace-write  default · workspace-write',
        'danger-full-access  danger-full-access',
        '+ 自由入力…',
      })
      local command_request = nil
      for _, request in ipairs(requests) do
        if request.method == 'session.command' then
          command_request = request
        end
      end
      check_eq(command_request.params, { sessionId = 's1', line = '/permission read-only' })
    end)
  end)

  it('自由入力をpermissionコマンドにする', function()
    with_stubs({ 1 }, 'my-mode', function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['session.permission'] = {},
        ['session.command'] = { matched = true },
      }, requests)
      fresh.select_permission()
      local command_request = nil
      for _, request in ipairs(requests) do
        if request.method == 'session.command' then
          command_request = request
        end
      end
      check_eq(command_request.params, { sessionId = 's1', line = '/permission my-mode' })
    end)
  end)

  it('run_commandをsession.commandに送る', function()
    with_stubs({}, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['session.command'] = { matched = true },
      }, requests)
      local done = nil
      fresh.run_command('/compact', function(ok)
        done = ok
      end)
      local command_request = nil
      for _, request in ipairs(requests) do
        if request.method == 'session.command' then
          command_request = request
        end
      end
      check_eq(command_request.params, { sessionId = 's1', line = '/compact' })
      check_eq(done, true)
    end)
  end)

  it('モデル選択をキャンセルできる', function()
    with_stubs({}, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['models.list'] = catalog,
      }, requests)
      fresh.select_model()
      for _, request in ipairs(requests) do
        check_true(request.method ~= 'session.selectModel')
      end
    end)
  end)

  it('エフォート選択をキャンセルできる', function()
    with_stubs({ 1 }, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['models.list'] = catalog,
      }, requests)
      fresh.select_model()
      for _, request in ipairs(requests) do
        check_true(request.method ~= 'session.selectModel')
      end
    end)
  end)

  it('カタログのfailuresを警告する', function()
    with_stubs({}, nil, function()
      local failing = vim.deepcopy(catalog)
      failing.failures = { { id = 'x', name = 'X', message = 'no key' } }
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['models.list'] = failing,
      })
      fresh.select_model()
      check_true(notified[#notified]:find('X: no key', 1, true) ~= nil)
    end)
  end)

  it('モデルを直接指定できる', function()
    with_stubs({}, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['session.selectModel'] = { selected = { provider = 'p', model = 'm', effort = 'high' } },
      }, requests)
      fresh.select_model('p/m:high')
      local select_request = nil
      for _, request in ipairs(requests) do
        if request.method == 'session.selectModel' then
          select_request = request
        end
      end
      check_eq(select_request.params, { sessionId = 's1', provider = 'p', model = 'm', effort = 'high' })
    end)
  end)

  it('コマンド一覧を使うセッションの寿命で捨てる', function()
    with_stubs({}, nil, function()
      local fresh = connected_open({
        ['session.open'] = function(params)
          return {
            sessionId = params.sessionId,
            state = { status = 'idle', hasMore = false },
            items = {},
            revision = 0,
          }
        end,
        ['commands.list'] = function(params)
          if params.sessionId == 's2' then
            return { commands = { { name = 'goal', description = 'Goal' } } }
          end
          return { commands = { { name = 'compact', description = 'Compact' } } }
        end,
      })
      local names = function()
        local out = {}
        for _, command in ipairs(fresh.command_list()) do
          out[#out + 1] = command.name
        end
        return out
      end
      check_eq(names(), { 'model', 'permission', 'compact' })
      fresh.open('s2')
      check_eq(names(), { 'model', 'permission', 'goal' })
      fresh.release()
      check_eq(names(), { 'model', 'permission' })
    end)
  end)

  it('切断でコマンド一覧を捨てる', function()
    with_stubs({}, nil, function()
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = { { name = 'compact', description = 'Compact' } } },
      })
      bridge_options.on_exit()
      local names = {}
      for _, command in ipairs(fresh.command_list()) do
        names[#names + 1] = command.name
      end
      check_eq(names, { 'model', 'permission' })
    end)
  end)

  it('shutdownでコマンド一覧を捨てる', function()
    with_stubs({}, nil, function()
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = { { name = 'compact', description = 'Compact' } } },
        ['shutdown'] = {},
      })
      fresh.shutdown()
      local names = {}
      for _, command in ipairs(fresh.command_list()) do
        names[#names + 1] = command.name
      end
      check_eq(names, { 'model', 'permission' })
    end)
  end)

  it(':DshCommandの二重実行を防ぐ', function()
    with_stubs({}, nil, function()
      local sent_lines = {}
      local pending = nil
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'session.open' then
                callback(nil, open_response)
              elseif method == 'commands.list' then
                callback(nil, { commands = {} })
              elseif method == 'session.command' then
                sent_lines[#sent_lines + 1] = params.line
                pending = callback
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      package.loaded['dsh_nvim.chat'] = {
        open = function() end,
        show_placeholder = function() end,
        update_winbar = function() end,
      }
      fresh.open('s1')
      fresh.run_command('Compact')
      fresh.run_command('compact')
      check_eq(sent_lines, { '/compact' })
      check_true(notified[#notified]:find('コマンド実行中', 1, true) ~= nil)
      pending(nil, { matched = true })
    end)
  end)

  it('ローカルコマンド名は大小文字を無視する', function()
    local fresh = fresh_init()
    check_true(fresh.local_command('Model') ~= nil)
    check_true(fresh.local_command('PERMISSION') ~= nil)
    check_eq(fresh.local_command('unknown'), nil)
  end)

  it('permissionの引数はホストへ送る', function()
    with_stubs({}, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['session.command'] = { matched = true },
      }, requests)
      fresh.local_command('permission')('workspace-write')
      local command_request = nil
      for _, request in ipairs(requests) do
        if request.method == 'session.command' then
          command_request = request
        end
      end
      check_eq(command_request.params, { sessionId = 's1', line = '/permission workspace-write' })
    end)
  end)

  it('modelの引数は直接指定する', function()
    with_stubs({}, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['session.selectModel'] = { selected = { provider = 'p', model = 'm', effort = 'high' } },
      }, requests)
      fresh.local_command('model')('p/m:high')
      local select_request = nil
      for _, request in ipairs(requests) do
        if request.method == 'session.selectModel' then
          select_request = request
        end
      end
      check_eq(select_request.params, { sessionId = 's1', provider = 'p', model = 'm', effort = 'high' })
    end)
  end)

  it('モデル適用時にセッションが切り替わっていたら送らない', function()
    with_stubs({ 1, 1 }, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = function(params)
          return {
            sessionId = params.sessionId,
            state = { status = 'idle', hasMore = false },
            items = {},
            revision = 0,
          }
        end,
        ['commands.list'] = { commands = {} },
        ['models.list'] = catalog,
        ['session.selectModel'] = { selected = { provider = 'deepseek', model = 'chat' } },
      }, requests)
      local raw_select = vim.ui.select
      vim.ui.select = function(items, options, callback)
        fresh.open('s2')
        raw_select(items, options, callback)
      end
      local ok, err = pcall(fresh.select_model)
      vim.ui.select = raw_select
      if not ok then
        error(err, 2)
      end
      for _, request in ipairs(requests) do
        check_true(request.method ~= 'session.selectModel')
      end
      check_true(notified[#notified]:find('セッションが切り替わった', 1, true) ~= nil)
    end)
  end)

  it('danger-full-accessは確認してから適用する', function()
    with_stubs({ 3, 2 }, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['session.permission'] = {
          options = {
            { value = 'read-only', name = 'read-only' },
            { value = 'workspace-write', name = 'workspace-write' },
            { value = 'danger-full-access', name = 'danger-full-access' },
          },
        },
        ['session.command'] = { matched = true },
      }, requests)
      fresh.select_permission()
      local command_request = nil
      for _, request in ipairs(requests) do
        if request.method == 'session.command' then
          command_request = request
        end
      end
      check_eq(command_request.params, { sessionId = 's1', line = '/permission danger-full-access' })
    end)
  end)

  it('確認を断ったら適用しない', function()
    with_stubs({ 3, 1 }, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = open_response,
        ['commands.list'] = { commands = {} },
        ['session.permission'] = {
          options = {
            { value = 'read-only', name = 'read-only' },
            { value = 'workspace-write', name = 'workspace-write' },
            { value = 'danger-full-access', name = 'danger-full-access' },
          },
        },
      }, requests)
      fresh.select_permission()
      for _, request in ipairs(requests) do
        check_true(request.method ~= 'session.command')
      end
    end)
  end)

  it('コマンド一覧の失敗は一度だけ知らせる', function()
    with_stubs({}, nil, function()
      local fresh = connected_open({
        ['session.open'] = function(params)
          return {
            sessionId = params.sessionId,
            state = { status = 'idle', hasMore = false },
            items = {},
            revision = 0,
          }
        end,
        ['commands.list'] = { __error = 'catalog unavailable' },
      })
      fresh.open('s2')
      local warnings = 0
      for _, message in ipairs(notified) do
        if message:find('コマンド一覧を取得できない', 1, true) ~= nil then
          warnings = warnings + 1
        end
      end
      check_eq(warnings, 1)
    end)
  end)

  it('解放前のコマンド応答が新しいpendingを消さない', function()
    with_stubs({}, nil, function()
      local pending = {}
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'session.open' then
                callback(nil, {
                  sessionId = params.sessionId,
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 0,
                })
              elseif method == 'commands.list' then
                callback(nil, { commands = {} })
              elseif method == 'session.command' then
                sent[#sent + 1] = params.line
                pending[#pending + 1] = callback
              elseif callback ~= nil then
                callback(nil, { done = true })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      package.loaded['dsh_nvim.chat'] = {
        open = function() end,
        show_placeholder = function() end,
        update_winbar = function() end,
      }
      fresh.open('s1')
      fresh.run_command('/compact')
      fresh.release()
      fresh.open('s1')
      fresh.run_command('/goal')
      pending[1](nil, { matched = true })
      fresh.run_command('/export')
      check_eq(sent, { '/compact', '/goal' })
      check_true(notified[#notified]:find('コマンド実行中', 1, true) ~= nil)
      pending[2](nil, { matched = true })
    end)
  end)

  it('権限適用時にセッションが切り替わっていたら送らない', function()
    with_stubs({ 1 }, nil, function()
      local requests = {}
      local fresh = connected_open({
        ['session.open'] = function(params)
          return {
            sessionId = params.sessionId,
            state = { status = 'idle', hasMore = false },
            items = {},
            revision = 0,
          }
        end,
        ['commands.list'] = { commands = {} },
        ['session.permission'] = {
          options = { { value = 'read-only', name = 'read-only' } },
        },
        ['session.command'] = { matched = true },
      }, requests)
      local raw_select = vim.ui.select
      vim.ui.select = function(items, options, callback)
        fresh.open('s2')
        raw_select(items, options, callback)
      end
      local ok, err = pcall(fresh.select_permission)
      vim.ui.select = raw_select
      if not ok then
        error(err, 2)
      end
      for _, request in ipairs(requests) do
        check_true(request.method ~= 'session.command')
      end
      check_true(notified[#notified]:find('セッションが切り替わった', 1, true) ~= nil)
    end)
  end)
end)

describe('init sessions', function()
  it('取得した列をそのまま渡す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = {}
      local selected = 0
      local raw_select = vim.ui.select
      vim.ui.select = function(items, options, callback)
        selected = selected + 1
        raw_select(items, options, callback)
      end
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              requests[#requests + 1] = { method = method, params = params }
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 's1', title = 'T', status = 'idle', cwd = '/home/u/proj' },
                    { id = 's2', title = 'U', status = 'busy' },
                  },
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      local got = nil
      fresh.sessions(function(entries)
        got = entries
      end)
      check_eq(requests, { { method = 'sessions.list', params = nil } })
      check_eq(got, {
        { id = 's1', title = 'T', status = 'idle', cwd = '/home/u/proj', unread = false },
        { id = 's2', title = 'U', status = 'busy', unread = false },
      })
      check_eq(selected, 0)
    end)
  end)
  it('unread通知をentriesのunreadに反映する', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 's1', title = 'T', status = 'idle' },
                    { id = 's2', title = 'U', status = 'idle' },
                  },
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      bridge_options.on_notification('session.unread', { type = 'baseline', unread = { 's1' } })
      local got = nil
      fresh.sessions(function(entries)
        got = entries
      end)
      check_eq(got[1].unread, true)
      check_eq(got[2].unread, false)
      bridge_options.on_notification('session.unread', { type = 'changed', sessionId = 's1', unread = false })
      fresh.sessions(function(entries)
        got = entries
      end)
      check_eq(got[1].unread, false)
    end)
  end)
  it('不正なunread通知はunreadに反映しない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, { sessions = { { id = 's1', title = 'T', status = 'idle' } } })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      bridge_options.on_notification('session.unread', { type = 'changed', sessionId = 's1', unread = 'yes' })
      local got = nil
      fresh.sessions(function(entries)
        got = entries
      end)
      check_eq(got[1].unread, false)
    end)
  end)
  it('hello前のunread baselineも保持する', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { defer = true } }
      fresh.connect('http://x/?token=t')
      bridge_options.on_notification('session.unread', { type = 'baseline', unread = { 's1' } })
      pending_ready[1](nil, {
        request = function(method, params, callback)
          if method == 'sessions.list' then
            callback(nil, { sessions = { { id = 's1', title = 'T', status = 'idle' } } })
          end
        end,
        close = function() end,
      })
      local got = nil
      fresh.sessions(function(entries)
        got = entries
      end)
      check_eq(got[1].unread, true)
    end)
  end)
  it('応答失敗では理由を渡す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              callback({ code = -32002, message = 'boom' }, nil)
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      local seen = nil
      fresh.sessions(function(entries, err)
        seen = { entries = entries, err = err }
      end)
      check_true(seen ~= nil)
      check_eq(seen.entries, nil)
      check_eq(seen.err.code, -32002)
      check_eq(#notified, 2)
      check_eq(notified[2], 'dsh-nvim: boom')
    end)
  end)
  it('未接続では呼ばない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local called = false
      fresh.sessions(function(entries)
        called = true
      end)
      check_eq(called, false)
      check_eq(#notified, 1)
    end)
  end)
  it('配送の有無を返す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      check_eq(fresh.sessions(function(entries) end), false)
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, { sessions = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      local got = nil
      check_eq(
        fresh.sessions(function(entries)
          got = entries
        end),
        true
      )
      check_eq(got, {})
    end)
  end)
  it('実行中のsubagentの祖先をbusyにする', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 's1', title = '親', status = 'idle' },
                    { id = 's2', title = '子', status = 'busy', origin = 'subagent', parentId = 's1' },
                  },
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      local got = nil
      fresh.sessions(function(entries)
        got = entries
      end)
      check_eq(#got, 2)
      check_eq(got[1].status, 'busy')
      check_eq(got[2].status, 'busy')
      check_eq(got[2].origin, 'subagent')
    end)
  end)
  it('多段の祖先もbusyにする', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 's1', title = '根', status = 'idle' },
                    { id = 's2', title = '中', status = 'idle', origin = 'subagent', parentId = 's1' },
                    { id = 's3', title = '葉', status = 'busy', origin = 'subagent', parentId = 's2' },
                  },
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      local got = nil
      fresh.sessions(function(entries)
        got = entries
      end)
      check_eq(#got, 3)
      check_eq(got[1].status, 'busy')
      check_eq(got[2].status, 'busy')
      check_eq(got[3].status, 'busy')
    end)
  end)
  it('busyでない子とsubagentでない子は親をbusyにしない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 's1', title = '親', status = 'idle' },
                    { id = 's2', title = '子', status = 'busy', parentId = 's1' },
                    { id = 's3', title = '孫', status = 'idle', origin = 'subagent', parentId = 's1' },
                  },
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      local got = nil
      fresh.sessions(function(entries)
        got = entries
      end)
      check_eq(#got, 3)
      check_eq(got[1].status, 'idle')
      check_eq(got[2].status, 'busy')
      check_eq(got[3].status, 'idle')
    end)
  end)
  it('親不在や循環でも落ちない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 's1', title = 'A', status = 'idle', parentId = 'missing' },
                    { id = 's2', title = 'B', status = 'busy', origin = 'subagent', parentId = 's3' },
                    { id = 's3', title = 'C', status = 'idle', origin = 'subagent', parentId = 's2' },
                    { id = 's4', title = 'D', status = 'busy', origin = 'subagent', parentId = 's4' },
                    { id = 's5', title = 'E', status = 'busy', origin = 'subagent', parentId = 'missing' },
                  },
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      local got = nil
      fresh.sessions(function(entries)
        got = entries
      end)
      check_eq(#got, 5)
      check_eq(got[1].status, 'idle')
      check_eq(got[3].status, 'busy')
      check_eq(got[4].status, 'busy')
      check_eq(got[5].status, 'busy')
    end)
  end)
  it('一覧ではsubagentを出さない', function()
    with_stubs({ 1 }, nil, function()
      local fresh = fresh_init()
      local shown = nil
      local raw_select = vim.ui.select
      vim.ui.select = function(items, options, callback)
        shown = items
        raw_select(items, options, callback)
      end
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 's1', title = '親', status = 'idle' },
                    { id = 's2', title = '子', status = 'busy', origin = 'subagent', parentId = 's1' },
                  },
                })
              elseif method == 'session.open' then
                callback(nil, {
                  sessionId = 's1',
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 0,
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.list()
      check_true(shown ~= nil)
      check_eq(#shown, 1)
      check_eq(shown[1].id, 's1')
    end)
  end)
end)

describe('init new_session', function()
  local function connect_creating(fresh, create_err)
    local requests = {}
    bridge_responses = {
      {
        err = nil,
        handle = {
          request = function(method, params, callback)
            requests[#requests + 1] = { method = method, params = params }
            if method == 'sessions.create' then
              if create_err ~= nil then
                callback(create_err, nil)
              else
                callback(nil, { sessionId = 's-new' })
              end
            elseif method == 'session.open' then
              callback(nil, {
                sessionId = params.sessionId,
                state = { status = 'idle', hasMore = false },
                items = {},
                revision = 0,
              })
            end
          end,
          close = function() end,
        },
      },
    }
    fresh.connect('http://x/?token=t')
    return requests
  end

  it('引数なしでは{}でsessions.createを呼ぶ', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = connect_creating(fresh)
      fresh.new_session()
      check_eq(requests[1], { method = 'sessions.create', params = {} })
      check_eq(requests[2], { method = 'session.open', params = { sessionId = 's-new' } })
    end)
  end)
  it('空文字列では{}でsessions.createを呼ぶ', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = connect_creating(fresh)
      fresh.new_session('')
      fresh.new_session('  ')
      local creates = {}
      for _, request in ipairs(requests) do
        if request.method == 'sessions.create' then
          creates[#creates + 1] = request
        end
      end
      check_eq(creates, {
        { method = 'sessions.create', params = {} },
        { method = 'sessions.create', params = {} },
      })
    end)
  end)
  it('相対パスでは絶対パスに直してcwd付きでsessions.createを呼ぶ', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = connect_creating(fresh)
      fresh.new_session('.')
      check_eq(requests[1], { method = 'sessions.create', params = { cwd = vim.fn.getcwd() } })
    end)
  end)
  it('末尾スラッシュは除いてcwd付きでsessions.createを呼ぶ', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = connect_creating(fresh)
      local dir = vim.fn.tempname()
      vim.fn.mkdir(dir, 'p')
      fresh.new_session(dir .. '/')
      check_eq(requests[1], { method = 'sessions.create', params = { cwd = dir } })
      vim.fn.delete(dir, 'd')
    end)
  end)
  it('存在しないディレクトリではリクエストせずにエラーを出す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = connect_creating(fresh)
      local missing = vim.fn.tempname() .. '-missing'
      local before = #notified
      fresh.new_session(missing)
      check_eq(requests, {})
      check_eq(#notified, before + 1)
      check_true(notified[#notified]:find('ディレクトリがありません: ' .. missing, 1, true) ~= nil)
    end)
  end)
  it('ファイルのパスではリクエストせずにディレクトリではありませんと出す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = connect_creating(fresh)
      local file = vim.fn.tempname() .. '-file'
      vim.fn.writefile({ 'x' }, file)
      local before = #notified
      fresh.new_session(file)
      check_eq(requests, {})
      check_eq(#notified, before + 1)
      check_true(notified[#notified]:find('ディレクトリではありません: ' .. file, 1, true) ~= nil)
      vim.fn.delete(file)
    end)
  end)
  it('ルートのパスではルートのままcwd付きでsessions.createを呼ぶ', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = connect_creating(fresh)
      fresh.new_session('/')
      check_eq(requests[1], { method = 'sessions.create', params = { cwd = '/' } })
    end)
  end)
  it('前後に空白のある実在パスではトリムしてcwd付きでsessions.createを呼ぶ', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = connect_creating(fresh)
      fresh.new_session('  ' .. vim.fn.getcwd() .. '  ')
      check_eq(requests[1], { method = 'sessions.create', params = { cwd = vim.fn.getcwd() } })
    end)
  end)
  it('末尾スラッシュが複数でも除いてcwd付きでsessions.createを呼ぶ', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = connect_creating(fresh)
      local dir = vim.fn.tempname()
      vim.fn.mkdir(dir, 'p')
      fresh.new_session(dir .. '//')
      check_eq(requests[1], { method = 'sessions.create', params = { cwd = dir } })
      vim.fn.delete(dir, 'd')
    end)
  end)
  it('文字列でない引数ではリクエストせずにエラーを出す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = connect_creating(fresh)
      local before = #notified
      fresh.new_session(123)
      check_eq(requests, {})
      check_eq(#notified, before + 1)
      check_true(notified[#notified]:find('文字列ではありません', 1, true) ~= nil)
    end)
  end)
  it('ホスト応答の失敗では理由を表示する', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local requests = connect_creating(fresh, { code = -32002, message = 'boom' })
      fresh.new_session(vim.fn.getcwd())
      check_eq(#requests, 1)
      check_eq(requests[1].method, 'sessions.create')
      check_eq(notified[#notified], 'dsh-nvim: boom')
    end)
  end)
  it('未接続ではリクエストせずにエラーを出す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      fresh.new_session(vim.fn.getcwd())
      check_eq(#notified, 1)
      check_true(notified[1]:find('未接続', 1, true) ~= nil)
    end)
  end)
end)

describe('init module identity', function()
  it('両名で同じ実体を返す', function()
    reset_init()
    local by_name = require('dsh_nvim')
    local by_path = require('dsh_nvim.init')
    check_true(by_name == by_path)
  end)
  it('逆順に読んでも同じ実体を返す', function()
    reset_init()
    local by_path = require('dsh_nvim.init')
    local by_name = require('dsh_nvim')
    check_true(by_path == by_name)
  end)
  it('片方で繋いだ状態をもう片方が見る', function()
    with_stubs({}, nil, function()
      reset_init()
      local connecting = require('dsh_nvim')
      local reading = require('dsh_nvim.init')
      connecting.setup({ bridge_entry = 'test/lua/run.lua' })
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function() end,
            close = function() end,
          },
        },
      }
      connecting.connect('http://x/?token=t')
      check_eq(reading.status(), 'dsh:idle')
    end)
  end)
end)

local function connected_open_handle(sent)
  return {
    request = function(method, params, callback)
      sent[#sent + 1] = { method = method, params = params }
      if method == 'session.open' then
        callback(nil, {
          sessionId = 's1',
          state = { status = 'idle', hasMore = false },
          items = { { kind = 'user', id = 'e1', seq = 1, text = 'hello' } },
          revision = 1,
        })
      elseif callback ~= nil then
        callback(nil, { accepted = true })
      end
    end,
    close = function() end,
  }
end

describe('init submit', function()
  it('未接続では送らずfalseを返す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      check_eq(fresh.submit('x'), false)
      check_true(#notified >= 1)
    end)
  end)

  it('開いていればpromptを送ってtrueを返す', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      check_eq(fresh.submit('やれ'), true)
      check_eq(sent[#sent].method, 'session.prompt')
      check_eq(sent[#sent].params, { sessionId = 's1', text = 'やれ' })
    end)
  end)

  it('開いていないセッションでは送らない', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      check_eq(fresh.current_transcript_buffer(), nil)
      check_eq(fresh.submit('x'), false)
    end)
  end)

  it('未接続ではコールバックにfalseを返す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local results = {}
      check_eq(
        fresh.submit('x', function(ok)
          results[#results + 1] = ok
        end),
        false
      )
      check_eq(results, { false })
    end)
  end)

  it('非同期の成否をコールバックで返す', function()
    with_stubs({}, nil, function()
      local prompt_cb = nil
      local handle = {
        request = function(method, params, callback)
          if method == 'session.open' then
            callback(nil, {
              sessionId = 's1',
              state = { status = 'idle', hasMore = false },
              items = { { kind = 'user', id = 'e1', seq = 1, text = 'hello' } },
              revision = 1,
            })
          elseif method == 'session.prompt' then
            prompt_cb = callback
          elseif callback ~= nil then
            callback(nil, { accepted = true })
          end
        end,
        close = function() end,
      }
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = handle } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local results = {}
      check_eq(
        fresh.submit('次', function(ok)
          results[#results + 1] = ok
        end),
        true
      )
      check_eq(results, {})
      prompt_cb(nil, { accepted = true })
      check_eq(results, { true })
      check_eq(
        fresh.submit('次2', function(ok)
          results[#results + 1] = ok
        end),
        true
      )
      prompt_cb({ message = 'boom' })
      check_eq(results, { true, false })
      check_true(notified[#notified]:find('boom', 1, true) ~= nil)
    end)
  end)
end)

describe('init chat open', function()
  it('開くとチャットタブが開いて入力にフォーカスする', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      local tabs_before = #vim.api.nvim_list_tabpages()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      check_eq(#vim.api.nvim_list_tabpages(), tabs_before + 1)
      check_true(vim.api.nvim_buf_get_name(vim.api.nvim_get_current_buf()):sub(-#'dsh-nvim-input') == 'dsh-nvim-input')
      local transcript = fresh.current_transcript_buffer()
      check_eq(#vim.api.nvim_buf_get_lines(transcript, 0, -1, false), 1)
      check_padded_line(transcript, 1, '> hello', true)
    end)
  end)

  it('背景通知ではタブもフォーカスも奪わない', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local tabs = vim.api.nvim_list_tabpages()
      local editor_tab = tabs[1]
      vim.api.nvim_set_current_tabpage(editor_tab)
      local editor_win = vim.api.nvim_tabpage_get_win(editor_tab)
      vim.api.nvim_set_current_win(editor_win)
      bridge_options.on_notification('session.items', {
        sessionId = 's1',
        revision = 2,
        change = { kind = 'append', items = { { kind = 'user', id = 'e2', seq = 2, text = 'next' } } },
      })
      check_eq(vim.api.nvim_get_current_tabpage(), editor_tab)
      check_eq(vim.api.nvim_get_current_win(), editor_win)
      local lines = vim.api.nvim_buf_get_lines(fresh.current_transcript_buffer(), 0, -1, false)
      check_padded_line(fresh.current_transcript_buffer(), #lines, '> next', true)
    end)
  end)

  it('解放すると履歴が案内に切り替わる', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      fresh.release()
      check_eq(fresh.current_transcript_buffer(), nil)
      local tabs = vim.api.nvim_list_tabpages()
      local chat_tab = tabs[#tabs]
      local hist_buf = nil
      for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(chat_tab)) do
        local buf = vim.api.nvim_win_get_buf(winid)
        local name = vim.api.nvim_buf_get_name(buf)
        if name:sub(-#'dsh-nvim-input') ~= 'dsh-nvim-input' then
          hist_buf = buf
        end
      end
      check_true(hist_buf ~= nil)
      local lines = vim.api.nvim_buf_get_lines(hist_buf, 0, -1, false)
      check_true(lines[1]:find('セッションがありません', 1, true) ~= nil)
    end)
  end)
end)

describe('init open_session_title', function()
  it('一覧で覚えた名前を返す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, { sessions = { { id = 's1', title = '仕事', status = 'idle' } } })
              elseif method == 'session.open' then
                callback(nil, {
                  sessionId = 's1',
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 1,
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.sessions(function() end)
      fresh.open('s1')
      check_eq(fresh.open_session_title(), '仕事')
    end)
  end)

  it('名前が無ければセッションidを返す', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      check_eq(fresh.open_session_title(), 's1')
    end)
  end)

  it('改名が成功すると名前を更新する', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, { sessions = { { id = 's1', title = '旧名前', status = 'idle' } } })
              elseif method == 'session.open' then
                callback(nil, {
                  sessionId = 's1',
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 1,
                })
              elseif method == 'session.rename' then
                callback(nil, { title = params.title })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.sessions(function() end)
      fresh.open('s1')
      fresh.rename('新名前')
      check_eq(fresh.open_session_title(), '新名前')
    end)
  end)
end)

describe('init open_session_meta', function()
  local function connect_open(meta)
    local fresh = fresh_init()
    bridge_responses = {
      {
        err = nil,
        handle = {
          request = function(method, params, callback)
            if method == 'session.open' then
              callback(nil, {
                sessionId = 's1',
                state = { status = 'idle', hasMore = false },
                items = {},
                revision = 1,
                meta = vim.tbl_extend('force', { sessionId = 's1' }, meta or {}),
              })
            end
          end,
          close = function() end,
        },
      },
    }
    fresh.connect('http://x/?token=t')
    fresh.open('s1')
    return fresh
  end

  local function winbars()
    local title = ''
    local meta = ''
    for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
      if name:sub(-#'dsh-nvim-input') == 'dsh-nvim-input' then
        meta = input_winbar(winid)
      elseif vim.api.nvim_win_get_config(winid).relative == '' then
        title = vim.api.nvim_get_option_value('winbar', { win = winid })
      end
    end
    return title, meta
  end

  it('通知でopen中のwinbarを更新する', function()
    with_stubs({}, nil, function()
      connect_open({ provider = 'deepseek', model = 'chat', effort = 'high', permission = 'workspace-write' })
      local title, meta = winbars()
      check_eq(title, title_bar('s1'))
      check_eq(meta, meta_bar('deepseek/chat:high', 'workspace-write'))
      bridge_options.on_notification('session.meta', {
        sessionId = 's1',
        provider = 'deepseek',
        model = 'chat',
        permission = 'danger-full-access',
      })
      title, meta = winbars()
      check_eq(title, title_bar('s1'))
      check_eq(meta, meta_bar('deepseek/chat', 'danger-full-access'))
    end)
  end)

  it('別セッションの通知ではwinbarを更新しない', function()
    with_stubs({}, nil, function()
      connect_open({ provider = 'deepseek', model = 'chat', permission = 'workspace-write' })
      bridge_options.on_notification('session.meta', {
        sessionId = 's9',
        provider = 'other',
        model = 'other',
        permission = 'read-only',
      })
      local title, meta = winbars()
      check_eq(title, title_bar('s1'))
      check_eq(meta, meta_bar('deepseek/chat', 'workspace-write'))
    end)
  end)

  it('open中のメタを返す', function()
    with_stubs({}, nil, function()
      local fresh = connect_open({
        provider = 'deepseek',
        model = 'chat',
        effort = 'high',
        permission = 'workspace-write',
      })
      check_eq(fresh.open_session_meta(), {
        provider = 'deepseek',
        model = 'chat',
        effort = 'high',
        permission = 'workspace-write',
      })
      bridge_options.on_notification('session.meta', { sessionId = 's1', permission = 'read-only' })
      check_eq(fresh.open_session_meta(), { permission = 'read-only' })
    end)
  end)

  it('タイトル変更で履歴のwinbarを更新する', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, { sessions = { { id = 's1', title = '旧名前', status = 'idle' } } })
              elseif method == 'session.open' then
                callback(nil, {
                  sessionId = 's1',
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 1,
                  meta = { sessionId = 's1', provider = 'deepseek', model = 'chat', permission = 'workspace-write' },
                })
              elseif method == 'session.rename' then
                callback(nil, { title = params.title })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.sessions(function() end)
      fresh.open('s1')
      local title = winbars()
      check_eq(title, title_bar('旧名前'))
      fresh.rename('新名前')
      title = winbars()
      check_eq(title, title_bar('新名前'))
    end)
  end)

  it('不正なメタ通知で壊れない', function()
    with_stubs({}, nil, function()
      connect_open({ provider = 'deepseek', model = 'chat', permission = 'workspace-write' })
      local ok = pcall(bridge_options.on_notification, 'session.meta', nil)
      check_true(ok)
      ok = pcall(bridge_options.on_notification, 'session.meta', {
        sessionId = 's1',
        provider = 1,
        model = {},
        permission = '',
      })
      check_true(ok)
      local title, meta = winbars()
      check_eq(title, title_bar('s1'))
      check_eq(meta, meta_bar('--', '--'))
    end)
  end)
end)

describe('init open_session_queue', function()
  local function connect_open(queue)
    local fresh = fresh_init()
    package.loaded['dsh_nvim.chat'] = { open = function() end, refresh_queue = function() end }
    bridge_responses = {
      {
        err = nil,
        handle = {
          request = function(method, params, callback)
            if method == 'session.open' then
              callback(nil, {
                sessionId = 's1',
                state = { status = 'idle', hasMore = false },
                items = {},
                revision = 1,
                meta = { sessionId = 's1' },
                queue = queue,
              })
            end
          end,
          close = function() end,
        },
      },
    }
    fresh.connect('http://x/?token=t')
    fresh.open('s1')
    return fresh
  end

  it('session.openのqueueを返す', function()
    with_stubs({}, nil, function()
      local fresh = connect_open({ { id = 'q1', text = 'one', attachments = {}, editable = true } })
      check_eq(fresh.open_session_queue(), { { id = 'q1', text = 'one', attachments = {}, editable = true } })
    end)
  end)

  it('queueが無ければ空を返す', function()
    with_stubs({}, nil, function()
      local fresh = connect_open(nil)
      check_eq(fresh.open_session_queue(), {})
    end)
  end)

  it('session.queue通知で置き換えてchatを更新する', function()
    with_stubs({}, nil, function()
      local fresh = connect_open({ { id = 'q1', text = 'one', attachments = {}, editable = true } })
      local refreshed = 0
      package.loaded['dsh_nvim.chat'].refresh_queue = function()
        refreshed = refreshed + 1
      end
      bridge_options.on_notification('session.queue', {
        sessionId = 's1',
        items = { { id = 'q2', text = 'two', attachments = { 'file' }, editable = false } },
      })
      check_eq(fresh.open_session_queue(), { { id = 'q2', text = 'two', attachments = { 'file' }, editable = false } })
      check_eq(refreshed, 1)
    end)
  end)

  it('別セッションのqueue通知を捨てる', function()
    with_stubs({}, nil, function()
      local fresh = connect_open({ { id = 'q1', text = 'one', attachments = {}, editable = true } })
      bridge_options.on_notification('session.queue', { sessionId = 's9', items = {} })
      check_eq(fresh.open_session_queue(), { { id = 'q1', text = 'one', attachments = {}, editable = true } })
    end)
  end)

  it('不正なqueue通知で壊れない', function()
    with_stubs({}, nil, function()
      local fresh = connect_open({ { id = 'q1', text = 'one', attachments = {}, editable = true } })
      local ok = pcall(bridge_options.on_notification, 'session.queue', nil)
      check_true(ok)
      ok = pcall(bridge_options.on_notification, 'session.queue', { sessionId = 's1' })
      check_true(ok)
      check_eq(fresh.open_session_queue(), { { id = 'q1', text = 'one', attachments = {}, editable = true } })
    end)
  end)
end)

describe('init update_queue', function()
  it('未接続でcallbackがあればcallbackにだけ知らせる', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local results = {}
      fresh.update_queue('q1', 'remove', nil, function(ok, err)
        results[#results + 1] = { ok = ok, message = err ~= nil and err.message or nil }
      end)
      check_eq(results, { { ok = false, message = '未接続です' } })
      check_eq(#notified, 0)
    end)
  end)

  it('未接続でcallbackが無ければ一度だけ知らせる', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      fresh.update_queue('q1', 'remove', nil)
      check_eq(#notified, 1)
    end)
  end)
end)

describe('init open_session_state', function()
  local function connect_open(session_state, chat_stub)
    local fresh = fresh_init()
    package.loaded['dsh_nvim.chat'] = chat_stub
      or {
        open = function() end,
        show_placeholder = function() end,
        update_winbar = function() end,
      }
    bridge_responses = {
      {
        err = nil,
        handle = {
          request = function(method, params, callback)
            if method == 'session.open' then
              callback(nil, {
                sessionId = 's1',
                state = session_state,
                items = {},
                revision = 1,
              })
            end
          end,
          close = function() end,
        },
      },
    }
    fresh.connect('http://x/?token=t')
    fresh.open('s1')
    return fresh
  end

  it('open時の状態を返す', function()
    with_stubs({}, nil, function()
      local fresh = connect_open({ status = 'busy', hasMore = false, turnStartedAt = 1234 })
      check_eq(fresh.open_session_state(), { status = 'busy', turn_started_at = 1234 })
    end)
  end)

  it('open時のmetricsを返す', function()
    with_stubs({}, nil, function()
      local fresh = connect_open({
        status = 'idle',
        hasMore = false,
        metrics = { promptTokens = 12345, contextWindow = 128000, tokensPerSecond = 12.5 },
      })
      check_eq(fresh.open_session_state(), {
        status = 'idle',
        metrics = { prompt_tokens = 12345, context_window = 128000, tokens_per_second = 12.5 },
      })
    end)
  end)

  it('通知でmetricsを更新する', function()
    with_stubs({}, nil, function()
      local fresh = connect_open({ status = 'idle', hasMore = false })
      bridge_options.on_notification('session.state', {
        sessionId = 's1',
        status = 'busy',
        hasMore = false,
        revision = 2,
        metrics = { promptTokens = 100, contextWindow = 1000, tokensPerSecond = 5 },
      })
      check_eq(fresh.open_session_state(), {
        status = 'busy',
        metrics = { prompt_tokens = 100, context_window = 1000, tokens_per_second = 5 },
      })
    end)
  end)

  it('不正なmetrics値は捨てる', function()
    with_stubs({}, nil, function()
      local fresh = connect_open({
        status = 'idle',
        hasMore = false,
        metrics = { promptTokens = math.huge, contextWindow = 'many', tokensPerSecond = 0 / 0 },
      })
      check_eq(fresh.open_session_state(), { status = 'idle' })
    end)
  end)

  it('通知で状態を更新する', function()
    with_stubs({}, nil, function()
      local updates = 0
      local fresh = connect_open({ status = 'busy', hasMore = false, turnStartedAt = 1234 }, {
        open = function() end,
        show_placeholder = function() end,
        update_winbar = function() end,
        update_statusline = function()
          updates = updates + 1
        end,
      })
      bridge_options.on_notification('session.state', {
        sessionId = 's1',
        status = 'idle',
        hasMore = false,
        revision = 2,
      })
      check_eq(fresh.open_session_state(), { status = 'idle' })
      check_eq(updates, 1)
    end)
  end)

  it('別セッションの通知では更新しない', function()
    with_stubs({}, nil, function()
      local updates = 0
      local fresh = connect_open({ status = 'busy', hasMore = false, turnStartedAt = 1234 }, {
        open = function() end,
        show_placeholder = function() end,
        update_winbar = function() end,
        update_statusline = function()
          updates = updates + 1
        end,
      })
      bridge_options.on_notification('session.state', {
        sessionId = 's9',
        status = 'idle',
        hasMore = false,
        revision = 2,
      })
      check_eq(fresh.open_session_state(), { status = 'busy', turn_started_at = 1234 })
      check_eq(updates, 0)
    end)
  end)

  it('切断後は nil を返す', function()
    with_stubs({}, nil, function()
      local updates = 0
      local fresh = connect_open({ status = 'busy', hasMore = false, turnStartedAt = 1234 }, {
        open = function() end,
        show_placeholder = function() end,
        update_winbar = function() end,
        update_statusline = function()
          updates = updates + 1
        end,
      })
      bridge_options.on_exit()
      check_eq(fresh.open_session_state(), nil)
      check_eq(updates, 1)
    end)
  end)

  it('再接続後に前の接続の状態を出さない', function()
    with_stubs({}, nil, function()
      local updates = 0
      local fresh = connect_open({ status = 'busy', hasMore = false, turnStartedAt = 1234 }, {
        open = function() end,
        show_placeholder = function() end,
        update_winbar = function() end,
        update_statusline = function()
          updates = updates + 1
        end,
      })
      bridge_options.on_exit()
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://y/?token=t')
      check_eq(fresh.open_session_state(), nil)
      bridge_options.on_notification('session.state', {
        sessionId = 's1',
        status = 'busy',
        hasMore = false,
        revision = 9,
        turnStartedAt = 1234,
      })
      check_eq(fresh.open_session_state(), nil)
      check_eq(updates, 1)
    end)
  end)

  it('切断後にwinbarとstatuslineへ古い状態を出さない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'session.open' then
                callback(nil, {
                  sessionId = 's1',
                  state = { status = 'busy', hasMore = false, turnStartedAt = os.time() * 1000 - 125000 },
                  items = {},
                  revision = 1,
                  meta = { sessionId = 's1', provider = 'deepseek', model = 'chat', permission = 'workspace-write' },
                })
              elseif method == 'commands.list' then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local input = nil
      for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
        if name:sub(-#'dsh-nvim-input') == 'dsh-nvim-input' then
          input = winid
        end
      end
      check_true(input ~= nil)
      check_eq(vim.api.nvim_win_get_config(input).relative, '')
      check_eq(input_winbar(input), meta_bar('deepseek/chat', 'workspace-write'))
      check_eq(
        vim.api.nvim_get_option_value('statusline', { win = input }),
        status_line({
          { 'DshNvimStatusBusy', '実行中 2分' },
          { 'DshNvimStatusContext', 'ctx --' },
          { 'DshNvimStatusSpeed', '-- tok/s' },
        })
      )
      bridge_options.on_exit()
      check_eq(input_winbar(input), meta_bar('--', '--'))
      check_eq(
        vim.api.nvim_get_option_value('statusline', { win = input }),
        status_line({ { 'DshNvimStatusUnknown', '--' } })
      )
    end)
  end)
end)

describe('init pending と neo-tree 読み直し', function()
  local function with_neotree_refresh_counter(fn)
    local saved = package.loaded['dsh_nvim.neotree']
    local refresh_calls = 0
    package.loaded['dsh_nvim.neotree'] = {
      refresh = function()
        refresh_calls = refresh_calls + 1
      end,
    }
    local ok, err = pcall(fn, function()
      return refresh_calls
    end)
    package.loaded['dsh_nvim.neotree'] = saved
    if not ok then
      error(err, 2)
    end
  end

  local function with_open_s1(fn)
    local fresh = fresh_init()
    local saved_chat = package.loaded['dsh_nvim.chat']
    package.loaded['dsh_nvim.chat'] = {
      open = function() end,
      show_placeholder = function() end,
      update_winbar = function() end,
    }
    bridge_responses = {
      {
        err = nil,
        handle = {
          request = function(method, params, callback)
            if method == 'session.open' then
              callback(nil, {
                sessionId = 's1',
                state = { status = 'idle', hasMore = false },
                items = {},
                revision = 1,
              })
            end
          end,
          close = function() end,
        },
      },
    }
    local ok, err = pcall(function()
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      fn()
    end)
    package.loaded['dsh_nvim.chat'] = saved_chat
    if not ok then
      error(err, 2)
    end
  end

  it('pendingが増えるとneotreeの読み直し口を呼ぶ', function()
    with_stubs({}, nil, function()
      with_neotree_refresh_counter(function(refresh_calls)
        local fresh = fresh_init()
        bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
        fresh.connect('http://x/?token=t')
        bridge_options.on_notification('interaction', {
          request = { kind = 'approval', id = 'a1', sessionId = 's1', toolName = 'bash' },
        })
        check_eq(refresh_calls(), 1)
        bridge_options.on_notification('interaction', {
          request = { kind = 'approval', id = 'a1', sessionId = 's1', toolName = 'bash' },
        })
        check_eq(refresh_calls(), 1)
        bridge_options.on_notification('interaction.closed', { id = 'unknown', outcome = 'allowed-once' })
        check_eq(refresh_calls(), 1)
        bridge_options.on_notification('interaction.closed', { id = 'a1', outcome = 'allowed-once' })
        check_eq(refresh_calls(), 2)
      end)
    end)
  end)

  it('開いているセッションの状態通知でneotreeを読み直す', function()
    with_stubs({}, nil, function()
      with_neotree_refresh_counter(function(refresh_calls)
        with_open_s1(function()
          bridge_options.on_notification('session.state', {
            sessionId = 's1',
            status = 'busy',
            hasMore = false,
            revision = 2,
          })
          check_eq(refresh_calls(), 1)
        end)
      end)
    end)
  end)

  it('別セッションの状態通知ではneotreeを読み直さない', function()
    with_stubs({}, nil, function()
      with_neotree_refresh_counter(function(refresh_calls)
        with_open_s1(function()
          bridge_options.on_notification('session.state', {
            sessionId = 's9',
            status = 'busy',
            hasMore = false,
            revision = 2,
          })
          check_eq(refresh_calls(), 0)
        end)
      end)
    end)
  end)

  it('statusが変わらない通知ではneotreeを読み直さない', function()
    with_stubs({}, nil, function()
      with_neotree_refresh_counter(function(refresh_calls)
        with_open_s1(function()
          bridge_options.on_notification('session.state', {
            sessionId = 's1',
            status = 'busy',
            hasMore = false,
            revision = 2,
          })
          check_eq(refresh_calls(), 1)
          bridge_options.on_notification('session.state', {
            sessionId = 's1',
            status = 'busy',
            hasMore = false,
            revision = 3,
            metrics = { promptTokens = 100, contextWindow = 1000, tokensPerSecond = 5 },
          })
          check_eq(refresh_calls(), 1)
        end)
      end)
    end)
  end)

  it('unread通知でneotreeを1回だけ読み直す', function()
    with_stubs({}, nil, function()
      with_neotree_refresh_counter(function(refresh_calls)
        local fresh = fresh_init()
        bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
        fresh.connect('http://x/?token=t')
        bridge_options.on_notification('session.unread', { type = 'changed', sessionId = 's1', unread = true })
        check_eq(refresh_calls(), 1)
        bridge_options.on_notification('session.unread', { type = 'changed', sessionId = 's1', unread = true })
        check_eq(refresh_calls(), 1)
        bridge_options.on_notification('session.unread', { type = 'changed', sessionId = 's2', unread = false })
        check_eq(refresh_calls(), 1)
        bridge_options.on_notification('session.unread', { type = 'changed', sessionId = 's1' })
        check_eq(refresh_calls(), 1)
        bridge_options.on_notification('session.unread', nil)
        check_eq(refresh_calls(), 1)
      end)
    end)
  end)

  it('切断後のunread通知は状態を戻さない', function()
    with_stubs({}, nil, function()
      with_neotree_refresh_counter(function(refresh_calls)
        local fresh = fresh_init()
        bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
        fresh.connect('http://x/?token=t')
        bridge_options.on_notification('session.unread', { type = 'changed', sessionId = 's1', unread = true })
        check_eq(refresh_calls(), 1)
        local old_options = bridge_options
        old_options.on_exit()
        old_options.on_notification('session.unread', { type = 'changed', sessionId = 's1', unread = true })
        check_eq(refresh_calls(), 1)
        bridge_responses = {
          {
            err = nil,
            handle = {
              request = function(method, params, callback)
                if method == 'sessions.list' then
                  callback(nil, { sessions = { { id = 's1', title = 'T', status = 'idle' } } })
                end
              end,
              close = function() end,
            },
          },
        }
        fresh.connect('http://x/?token=t')
        local got = nil
        fresh.sessions(function(entries)
          got = entries
        end)
        check_eq(got[1].unread, false)
      end)
    end)
  end)
end)

describe('init disconnect', function()
  local function plain_handle()
    return {
      request = function(method, params, callback)
        if callback ~= nil then
          callback(nil, {})
        end
      end,
      close = function() end,
    }
  end

  it('切断時に再接続の案内を1回出す', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = plain_handle() } }
      fresh.connect('http://x/?token=t')
      check_eq(#notified, 1)
      bridge_options.on_exit(1)
      check_eq(#notified, 2)
      check_true(notified[2]:find('切断されました', 1, true) ~= nil)
      check_true(notified[2]:find(':DshConnect <url>', 1, true) ~= nil)
      check_eq(fresh.status(), 'dsh:--')
      bridge_options.on_exit(1)
      check_eq(#notified, 2)
    end)
  end)

  it('shutdown後の切断はエラーにしない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = plain_handle() } }
      fresh.connect('http://x/?token=t')
      fresh.shutdown()
      check_eq(#notified, 2)
      check_true(notified[2]:find('切断しました', 1, true) ~= nil)
      bridge_options.on_exit(0)
      check_eq(#notified, 2)
      check_eq(fresh.status(), 'dsh:--')
    end)
  end)

  it('接続が成立する前に切断されても案内を出さない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { defer = true } }
      fresh.connect('http://x/?token=t')
      check_eq(#notified, 0)
      bridge_options.on_exit(1)
      check_eq(#notified, 0)
    end)
  end)

  it('shutdownして再接続した接続を旧切断で壊さない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        { err = nil, handle = plain_handle() },
        { err = nil, handle = plain_handle() },
      }
      fresh.connect('http://x/?token=t')
      local first_options = bridge_options
      fresh.shutdown()
      fresh.connect('http://y/?token=t')
      check_eq(fresh.status(), 'dsh:idle')
      local before = #notified
      first_options.on_exit(0)
      check_eq(#notified, before)
      check_eq(fresh.status(), 'dsh:idle')
    end)
  end)

  it('遅延した旧接続完了で再接続を上書きしない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      local new_requests = {}
      local old_requests = {}
      local function recording_handle(store)
        return {
          request = function(method, params, callback)
            store[#store + 1] = method
            if callback ~= nil then
              callback(nil, { sessions = {} })
            end
          end,
          close = function() end,
        }
      end
      bridge_responses = {
        { defer = true },
        { err = nil, handle = recording_handle(new_requests) },
      }
      fresh.connect('http://x/?token=t')
      check_eq(open_count, 1)
      local stale_ready = pending_ready[1]
      check_true(type(stale_ready) == 'function')
      local first_options = bridge_options
      bridge_options.on_exit(1)
      fresh.connect('http://y/?token=t')
      check_eq(open_count, 2)
      check_eq(fresh.status(), 'dsh:idle')
      local before = #notified
      first_options.on_log('古いbridgeのログ')
      check_eq(#notified, before)
      bridge_options.on_log('新しいbridgeのログ')
      check_eq(#notified, before + 1)
      check_true(notified[#notified]:find('新しいbridgeのログ', 1, true) ~= nil)
      before = #notified
      stale_ready(nil, recording_handle(old_requests))
      check_eq(#notified, before)
      stale_ready('遅れた失敗', nil)
      check_eq(#notified, before)
      fresh.sessions(function() end)
      check_eq(new_requests, { 'sessions.list' })
      check_eq(old_requests, {})
    end)
  end)

  it('旧世代の通知は無視し現行通知は効く', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        { defer = true },
        {
          err = nil,
          handle = {
            request = function() end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      local first_options = bridge_options
      bridge_options.on_exit(1)
      fresh.connect('http://y/?token=t')
      check_eq(fresh.pending_icon('s1'), nil)
      first_options.on_notification('interaction', {
        request = { kind = 'approval', id = 'old1', sessionId = 's1', toolName = 'bash' },
      })
      check_eq(fresh.pending_icon('s1'), nil)
      bridge_options.on_notification('interaction', {
        request = { kind = 'approval', id = 'new1', sessionId = 's1', toolName = 'bash' },
      })
      check_eq(fresh.pending_icon('s1'), '!')
    end)
  end)

  it('接続先なしの案内にtoken_urlを含める', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      fresh.connect('')
      check_eq(#notified, 1)
      check_true(notified[1]:find('token_url', 1, true) ~= nil)
    end)
  end)

  it('読めないentryの案内にbridge_entryとDSH_NVIM_BRIDGEを含める', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init({ bridge_entry = 'no/such/file.ts' })
      fresh.connect('http://x/?token=t')
      check_eq(#notified, 1)
      check_true(notified[1]:find('bridge_entry', 1, true) ~= nil)
      check_true(notified[1]:find('DSH_NVIM_BRIDGE', 1, true) ~= nil)
    end)
  end)

  it('0件の一覧でセッションが無いと知らせる', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, { sessions = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.list()
      check_true(notified[#notified]:find('セッションがありません', 1, true) ~= nil)
    end)
  end)

  it('subagentだけの一覧でもセッションが無いと知らせる', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, { sessions = { { id = 's2', title = '子', status = 'busy', origin = 'subagent' } } })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.list()
      check_true(notified[#notified]:find('セッションがありません', 1, true) ~= nil)
    end)
  end)

  it('空の検索ワードで知らせる', function()
    with_stubs({}, '', function()
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      fresh.search('')
      check_true(notified[#notified]:find('検索ワードがありません', 1, true) ~= nil)
    end)
  end)

  it('検索入力のキャンセルでは知らせない', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = { request = function() end, close = function() end } } }
      fresh.connect('http://x/?token=t')
      local before = #notified
      fresh.search('')
      check_eq(#notified, before)
    end)
  end)

  it('空のタイトルで知らせる', function()
    with_stubs({}, '', function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local before = #notified
      fresh.rename('')
      check_eq(#notified, before + 1)
      check_true(notified[#notified]:find('タイトルがありません', 1, true) ~= nil)
    end)
  end)

  it('タイトル入力のキャンセルでは知らせない', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local before = #notified
      fresh.rename('')
      check_eq(#notified, before)
    end)
  end)

  it('setupなしの案内にnode_cmdとDSH_NVIM_NODEを含める', function()
    with_stubs({}, nil, function()
      without_env(env_names, function()
        reset_init()
        bridge_options = nil
        bridge_responses = {}
        open_count = 0
        pending_ready = {}
        local fresh = require('dsh_nvim')
        fresh.connect('http://x/?token=t')
        check_eq(#notified, 1)
        check_true(notified[1]:find('node_cmd', 1, true) ~= nil)
        check_true(notified[1]:find('DSH_NVIM_NODE', 1, true) ~= nil)
        check_true(notified[1]:find('DSH_NVIM_BRIDGE', 1, true) ~= nil)
      end)
    end)
  end)
end)
describe('init status', function()
  it('接続中で別セッションがbusyならbusy:Nを含む', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 's1', title = 'A', status = 'idle' },
                    { id = 's2', title = 'B', status = 'busy' },
                    { id = 's3', title = 'C', status = 'busy', origin = 'subagent', parentId = 's2' },
                  },
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.sessions(function(entries) end)
      check_eq(fresh.status(), 'dsh:idle busy:1')
    end)
  end)
  it('開いているセッションがあり配下のsubagentがbusyなら祖先側のbusy:Nを含む', function()
    with_stubs({}, nil, function()
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'sessions.list' then
                callback(nil, {
                  sessions = {
                    { id = 's1', title = 'A', status = 'idle' },
                    { id = 's2', title = 'B', status = 'idle' },
                    { id = 's3', title = 'C', status = 'busy', origin = 'subagent', parentId = 's2' },
                  },
                })
              elseif method == 'session.open' then
                callback(nil, {
                  sessionId = 's1',
                  state = { status = 'idle', hasMore = false },
                  items = {},
                  revision = 1,
                })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.sessions(function(entries) end)
      fresh.open('s1')
      check_eq(fresh.status(), 'dsh:idle busy:1')
    end)
  end)
end)

describe('init rename cancel', function()
  local function failing_handle(sent, failing_method)
    return {
      request = function(method, params, callback)
        sent[#sent + 1] = { method = method, params = params }
        if method == 'session.open' then
          callback(nil, {
            sessionId = 's1',
            state = { status = 'idle', hasMore = false },
            items = { { kind = 'user', id = 'e1', seq = 1, text = 'hello' } },
            revision = 1,
          })
        elseif method == failing_method then
          callback({ message = 'boom' })
        elseif callback ~= nil then
          callback(nil, { accepted = true })
        end
      end,
      close = function() end,
    }
  end

  it('renameに成功したらタイトルを変更したとINFOで1回知らせる', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local before = #notified
      fresh.rename('新しい名前')
      check_eq(#notified, before + 1)
      check_true(notified[#notified]:find('タイトルを変更しました', 1, true) ~= nil)
      check_eq(notified_levels[#notified], vim.log.levels.INFO)
      check_eq(sent[#sent].method, 'session.rename')
      check_eq(sent[#sent].params, { sessionId = 's1', title = '新しい名前' })
    end)
  end)

  it('renameに失敗したらタイトル変更のINFOを出さずエラーを知らせる', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = failing_handle(sent, 'session.rename') } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local before = #notified
      fresh.rename('新しい名前')
      check_eq(#notified, before + 1)
      check_true(notified[#notified]:find('boom', 1, true) ~= nil)
      check_true(notified[#notified]:find('タイトルを変更しました', 1, true) == nil)
      check_eq(notified_levels[#notified], vim.log.levels.ERROR)
    end)
  end)

  it('renameを引数なしで入力から呼ぶとタイトルを変更したとINFOで1回知らせる', function()
    with_stubs({}, '入力した名前', function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local before = #notified
      fresh.rename('')
      check_eq(#notified, before + 1)
      check_true(notified[#notified]:find('タイトルを変更しました', 1, true) ~= nil)
      check_eq(notified_levels[#notified], vim.log.levels.INFO)
      check_eq(sent[#sent].method, 'session.rename')
      check_eq(sent[#sent].params, { sessionId = 's1', title = '入力した名前' })
    end)
  end)

  it('idleセッションへのcancelでもキャンセルを受け付けたとINFOで1回知らせる', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local before = #notified
      fresh.cancel()
      check_eq(#notified, before + 1)
      check_true(notified[#notified]:find('キャンセルを受け付けました', 1, true) ~= nil)
      check_eq(notified_levels[#notified], vim.log.levels.INFO)
      check_eq(sent[#sent].method, 'session.cancel')
      check_eq(sent[#sent].params, { sessionId = 's1' })
      fresh.cancel()
      check_eq(#notified, before + 2)
      check_eq(notified_levels[#notified], vim.log.levels.INFO)
    end)
  end)

  it('cancelに失敗したらキャンセル受付のINFOを出さずエラーを知らせる', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = failing_handle(sent, 'session.cancel') } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local before = #notified
      fresh.cancel()
      check_eq(#notified, before + 1)
      check_true(notified[#notified]:find('boom', 1, true) ~= nil)
      check_true(notified[#notified]:find('キャンセルを受け付けました', 1, true) == nil)
      check_eq(notified_levels[#notified], vim.log.levels.ERROR)
    end)
  end)
end)

describe('init open', function()
  local function switching_handle(requests)
    return {
      request = function(method, params, callback)
        requests[#requests + 1] = { method = method, params = params }
        if method == 'session.open' then
          callback(nil, {
            sessionId = params.sessionId,
            state = { status = 'idle', hasMore = false },
            items = { { kind = 'user', id = 'e1', seq = 1, text = params.sessionId } },
            revision = 1,
          })
        elseif callback ~= nil then
          callback(nil, { commands = {} })
        end
      end,
      close = function() end,
    }
  end

  local function releases(requests, from)
    local ids = {}
    for index = from, #requests do
      if requests[index].method == 'session.release' then
        ids[#ids + 1] = requests[index].params.sessionId
      end
    end
    return ids
  end

  it('別セッションを開くと前のセッションを解放する', function()
    with_stubs({}, nil, function()
      local requests = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = switching_handle(requests) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local first_buf = fresh.current_transcript_buffer()
      check_true(vim.api.nvim_buf_is_valid(first_buf))
      local before = #requests
      fresh.open('s2')
      check_eq(releases(requests, before + 1), { 's1' })
      check_eq(vim.api.nvim_buf_is_valid(first_buf), false)
      check_eq(fresh.open_session_id(), 's2')
      check_true(vim.api.nvim_buf_is_valid(fresh.current_transcript_buffer()))
    end)
  end)

  it('最初のセッションを開くときは解放しない', function()
    with_stubs({}, nil, function()
      local requests = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = switching_handle(requests) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      check_eq(releases(requests, 1), {})
    end)
  end)

  it('同じセッションを開き直しても解放しない', function()
    with_stubs({}, nil, function()
      local requests = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = switching_handle(requests) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local first_buf = fresh.current_transcript_buffer()
      local before = #requests
      fresh.open('s1')
      check_eq(releases(requests, before + 1), {})
      check_eq(fresh.current_transcript_buffer(), first_buf)
    end)
  end)

  it('前のセッションの解放に失敗するとバッファを残す', function()
    with_stubs({}, nil, function()
      local requests = {}
      local fresh = fresh_init()
      local handle = switching_handle(requests)
      local original = handle.request
      handle.request = function(method, params, callback)
        if method == 'session.release' then
          requests[#requests + 1] = { method = method, params = params }
          callback({ message = 'release failed' })
          return
        end
        return original(method, params, callback)
      end
      bridge_responses = { { err = nil, handle = handle } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local first_buf = fresh.current_transcript_buffer()
      fresh.open('s2')
      check_eq(releases(requests, 1), { 's1' })
      check_eq(vim.api.nvim_buf_is_valid(first_buf), true)
      check_eq(fresh.session_id_for_buffer(first_buf), 's1')
      check_eq(fresh.open_session_id(), 's2')
    end)
  end)

  it('並行Openの応答が逆順でも最後に開いたセッションを保つ', function()
    with_stubs({}, nil, function()
      local requests = {}
      local pending = {}
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              requests[#requests + 1] = { method = method, params = params }
              if method == 'session.open' then
                pending[#pending + 1] = { sessionId = params.sessionId, callback = callback }
              elseif callback ~= nil then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      fresh.open('s2')
      check_eq(#pending, 2)
      pending[2].callback(nil, {
        sessionId = 's2',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      local second_buf = fresh.current_transcript_buffer()
      check_eq(fresh.open_session_id(), 's2')
      pending[1].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(fresh.open_session_id(), 's2')
      check_eq(fresh.current_transcript_buffer(), second_buf)
      check_eq(releases(requests, 1), { 's1' })
    end)
  end)

  it('同じsessionIdの並行openでは古い応答が成功しても解放しない', function()
    with_stubs({}, nil, function()
      local requests = {}
      local pending = {}
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              requests[#requests + 1] = { method = method, params = params }
              if method == 'session.open' then
                pending[#pending + 1] = { sessionId = params.sessionId, callback = callback }
              elseif callback ~= nil then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      fresh.open('s1')
      check_eq(#pending, 2)
      pending[1].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(requests, 1), {})
      pending[2].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(requests, 1), {})
      check_eq(fresh.open_session_id(), 's1')
    end)
  end)

  it('古いopenの後に同じsessionIdの新しいopenが飛んでいれば解放しない', function()
    with_stubs({}, nil, function()
      local requests = {}
      local pending = {}
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              requests[#requests + 1] = { method = method, params = params }
              if method == 'session.open' then
                pending[#pending + 1] = { sessionId = params.sessionId, callback = callback }
              elseif callback ~= nil then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      fresh.open('s2')
      fresh.open('s1')
      check_eq(#pending, 3)
      pending[1].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(requests, 1), {})
      pending[2].callback(nil, {
        sessionId = 's2',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(requests, 1), { 's2' })
      pending[3].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(requests, 1), { 's2' })
      check_eq(fresh.open_session_id(), 's1')
    end)
  end)

  it('同じsessionIdの並行openで古い方が成功し新しい方が失敗したら解放する', function()
    with_stubs({}, nil, function()
      local requests = {}
      local pending = {}
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              requests[#requests + 1] = { method = method, params = params }
              if method == 'session.open' then
                pending[#pending + 1] = { sessionId = params.sessionId, callback = callback }
              elseif callback ~= nil then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      fresh.open('s1')
      check_eq(#pending, 2)
      pending[1].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(requests, 1), {})
      pending[2].callback({ message = 'open failed' })
      check_eq(releases(requests, 1), { 's1' })
      check_eq(fresh.open_session_id(), nil)
    end)
  end)

  it('同じsessionIdの並行openで古い方が失敗したら解放しない', function()
    with_stubs({}, nil, function()
      local requests = {}
      local pending = {}
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              requests[#requests + 1] = { method = method, params = params }
              if method == 'session.open' then
                pending[#pending + 1] = { sessionId = params.sessionId, callback = callback }
              elseif callback ~= nil then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      fresh.open('s1')
      check_eq(#pending, 2)
      pending[1].callback({ message = 'open failed' })
      check_eq(releases(requests, 1), {})
      pending[2].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(requests, 1), {})
      check_eq(fresh.open_session_id(), 's1')
    end)
  end)

  it('古いopenの保留が新しいin-flightの失敗で解けたときに解放する', function()
    with_stubs({}, nil, function()
      local requests = {}
      local pending = {}
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              requests[#requests + 1] = { method = method, params = params }
              if method == 'session.open' then
                pending[#pending + 1] = { sessionId = params.sessionId, callback = callback }
              elseif callback ~= nil then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      fresh.open('s1')
      fresh.open('s2')
      check_eq(#pending, 3)
      pending[1].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(requests, 1), {})
      pending[3].callback(nil, {
        sessionId = 's2',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(requests, 1), {})
      pending[2].callback({ message = 'open failed' })
      check_eq(releases(requests, 1), { 's1' })
      check_eq(fresh.open_session_id(), 's2')
    end)
  end)

  it('shutdown後に遅延したopen応答ではsession.releaseを送らない', function()
    with_stubs({}, nil, function()
      local requests = {}
      local pending = {}
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              requests[#requests + 1] = { method = method, params = params }
              if method == 'session.open' then
                pending[#pending + 1] = { sessionId = params.sessionId, callback = callback }
              elseif method == 'shutdown' then
                callback(nil, {})
              elseif callback ~= nil then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      fresh.shutdown()
      pending[1].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(requests, 1), {})
    end)
  end)

  it('切断後に遅延したopen応答ではsession.releaseを送らない', function()
    with_stubs({}, nil, function()
      local requests = {}
      local pending = {}
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              requests[#requests + 1] = { method = method, params = params }
              if method == 'session.open' then
                pending[#pending + 1] = { sessionId = params.sessionId, callback = callback }
              elseif callback ~= nil then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      bridge_options.on_exit()
      pending[1].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(requests, 1), {})
    end)
  end)

  it('切断と再接続のあとの旧接続open応答はabandoned_opensを汚染しない', function()
    with_stubs({}, nil, function()
      local old_requests = {}
      local old_pending = {}
      local new_requests = {}
      local new_pending = {}
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              old_requests[#old_requests + 1] = { method = method, params = params }
              if method == 'session.open' then
                old_pending[#old_pending + 1] = callback
              elseif callback ~= nil then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      check_eq(#old_pending, 1)
      bridge_options.on_exit()

      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              new_requests[#new_requests + 1] = { method = method, params = params }
              if method == 'session.open' then
                new_pending[#new_pending + 1] = { sessionId = params.sessionId, callback = callback }
              elseif callback ~= nil then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://y/?token=t')
      fresh.open('s2')
      check_eq(#new_pending, 1)
      new_pending[1].callback(nil, {
        sessionId = 's2',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      old_pending[1](nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(releases(new_requests, 1), {})
      fresh.open('s1')
      check_eq(#new_pending, 2)
      new_pending[2].callback({ message = 'open failed' })
      check_eq(releases(new_requests, 1), {})
      check_eq(fresh.open_session_id(), 's2')
    end)
  end)

  it('切断と再接続のあと案内へ切り替えても履歴窓の設定を保つ', function()
    with_stubs({}, nil, function()
      local sent = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      bridge_options.on_exit()
      bridge_responses = { { err = nil, handle = connected_open_handle(sent) } }
      fresh.connect('http://y/?token=t')
      require('dsh_nvim.chat').show_placeholder()
      check_eq(fresh.current_transcript_buffer(), nil)
      local hist_buf = nil
      local hist_win = nil
      for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_get_current_tabpage())) do
        local buf = vim.api.nvim_win_get_buf(winid)
        local name = vim.api.nvim_buf_get_name(buf)
        if name:sub(-#'dsh-nvim-input') ~= 'dsh-nvim-input' then
          hist_buf = buf
          hist_win = winid
        end
      end
      check_true(hist_buf ~= nil)
      check_eq(vim.api.nvim_get_option_value('modifiable', { buf = hist_buf }), false)
      local lines = vim.api.nvim_buf_get_lines(hist_buf, 0, -1, false)
      check_true(lines[1]:find('セッションがありません', 1, true) ~= nil)
      check_eq(vim.api.nvim_get_option_value('signcolumn', { win = hist_win }), 'yes:1')
      check_eq(vim.api.nvim_get_option_value('wrap', { win = hist_win }), true)
      check_eq(vim.api.nvim_get_option_value('breakindent', { win = hist_win }), true)
      check_eq(vim.api.nvim_get_option_value('cursorline', { win = hist_win }), true)
      check_eq(vim.api.nvim_get_option_value('statusline', { win = hist_win }), ' ')
      local winhighlight = vim.api.nvim_get_option_value('winhighlight', { win = hist_win })
      check_true(winhighlight:find('StatusLine:DshNvimHistoryStatusLine', 1, true) ~= nil)
      check_true(winhighlight:find('WinBar:DshNvimWinbarNormal', 1, true) ~= nil)
    end)
  end)

  it('遅延したsession.release応答は再open後の現行バッファを破棄しない', function()
    with_stubs({}, nil, function()
      local pending_open = {}
      local pending_release = {}
      local fresh = fresh_init()
      bridge_responses = {
        {
          err = nil,
          handle = {
            request = function(method, params, callback)
              if method == 'session.open' then
                pending_open[#pending_open + 1] = { sessionId = params.sessionId, callback = callback }
              elseif method == 'session.release' then
                pending_release[#pending_release + 1] = { sessionId = params.sessionId, callback = callback }
              elseif callback ~= nil then
                callback(nil, { commands = {} })
              end
            end,
            close = function() end,
          },
        },
      }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      pending_open[1].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      local first_buf = fresh.current_transcript_buffer()
      fresh.open('s2')
      pending_open[2].callback(nil, {
        sessionId = 's2',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(#pending_release, 1)
      check_eq(pending_release[1].sessionId, 's1')
      fresh.open('s1')
      pending_open[3].callback(nil, {
        sessionId = 's1',
        state = { status = 'idle', hasMore = false },
        items = {},
        revision = 0,
      })
      check_eq(fresh.open_session_id(), 's1')
      check_eq(fresh.current_transcript_buffer(), first_buf)
      pending_release[1].callback(nil)
      check_eq(vim.api.nvim_buf_is_valid(first_buf), true)
      check_eq(fresh.current_transcript_buffer(), first_buf)
      check_eq(vim.api.nvim_win_get_buf(require('dsh_nvim.chat').history_window()), first_buf)
    end)
  end)

  it('切断と再接続のあと別セッションを開くと古いバッファを片付ける', function()
    with_stubs({}, nil, function()
      local requests = {}
      local fresh = fresh_init()
      bridge_responses = { { err = nil, handle = switching_handle(requests) } }
      fresh.connect('http://x/?token=t')
      fresh.open('s1')
      local first_buf = fresh.current_transcript_buffer()
      bridge_options.on_exit()
      bridge_responses = { { err = nil, handle = switching_handle(requests) } }
      fresh.connect('http://y/?token=t')
      fresh.open('s2')
      check_eq(vim.api.nvim_buf_is_valid(first_buf), false)
      check_eq(fresh.open_session_id(), 's2')
      check_eq(releases(requests, 1), {})
    end)
  end)
end)
