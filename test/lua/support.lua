local support = {}

function support.close_extra_tabs()
  local tabs = vim.api.nvim_list_tabpages()
  for i = #tabs, 2, -1 do
    vim.api.nvim_set_current_tabpage(tabs[i])
    vim.cmd('tabclose')
  end
  if tabs[1] ~= nil then
    vim.api.nvim_set_current_tabpage(tabs[1])
  end
end

function support.status_line(parts)
  local segments = {}
  for _, part in ipairs(parts) do
    segments[#segments + 1] = '%#' .. part[1] .. '#' .. part[2] .. '%*'
  end
  return table.concat(segments, '  ')
end

return support
