local snacks = {}

local function loaded()
  local ok, module = pcall(require, 'snacks')
  if not ok or type(module) ~= 'table' then
    return nil
  end
  return module
end

function snacks.select()
  local module = loaded()
  if module == nil then
    return nil
  end
  local picker = module.picker
  if type(picker) ~= 'table' or type(picker.select) ~= 'function' then
    return nil
  end
  return picker.select
end

function snacks.input()
  local module = loaded()
  if module == nil or type(module.input) ~= 'function' then
    return nil
  end
  return module.input
end

return snacks
