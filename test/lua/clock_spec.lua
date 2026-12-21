local clock = require('dsh_nvim.clock')

describe('clock.format', function()
  local now = os.time({ year = 2026, month = 12, day = 21, hour = 23, min = 30, sec = 0 })

  it('今日はHH:MMにする', function()
    local at = os.time({ year = 2026, month = 12, day = 21, hour = 9, min = 5, sec = 0 })
    check_eq(clock.format(at * 1000, now * 1000), '09:05')
  end)

  it('同じ年ならMM/DD HH:MMにする', function()
    local at = os.time({ year = 2026, month = 3, day = 4, hour = 9, min = 5, sec = 0 })
    check_eq(clock.format(at * 1000, now * 1000), '03/04 09:05')
  end)

  it('別の年ならYYYY/MM/DD HH:MMにする', function()
    local at = os.time({ year = 2025, month = 3, day = 4, hour = 9, min = 5, sec = 0 })
    check_eq(clock.format(at * 1000, now * 1000), '2025/03/04 09:05')
  end)
end)
