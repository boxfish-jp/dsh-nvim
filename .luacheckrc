std = "lua51"
max_line_length = false
globals = { "vim" }

files["test/lua"] = {
  globals = { "describe", "it", "check_eq", "check_true" },
  ignore = { "212" },
}
