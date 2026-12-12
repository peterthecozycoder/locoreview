std = "luajit"
globals = { "vim" }
max_line_length = false -- StyLua handles wrapping.

files["tests"] = {
  read_globals = { "describe", "it", "before_each", "after_each" },
}

-- Simulate a failed atomic replacement.
files["tests/persistence_spec.lua"] = { globals = { "os.rename" } }
