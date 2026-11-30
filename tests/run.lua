-- Tiny test runner: `nvim -l tests/run.lua [pattern]`.
-- Loads tests/*_spec.lua (optionally filtered by a Lua pattern on the file
-- name) and provides describe / it / assert helpers. Exits 1 on failure.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
package.path = ("%s/lua/?.lua;%s/lua/?/init.lua;%s/tests/?.lua;"):format(root, root, root) .. package.path
vim.opt.runtimepath:prepend(root)

local stack, results = {}, { passed = 0, failed = {} }

function describe(name, fn)
  table.insert(stack, name)
  fn()
  table.remove(stack)
end

function it(name, fn)
  local full = table.concat(stack, " ") .. " " .. name
  local ok, err = xpcall(fn, debug.traceback)
  if ok then
    results.passed = results.passed + 1
  else
    table.insert(results.failed, { name = full, err = err })
  end
end

local lua_assert = assert
assert = setmetatable({}, { __call = function(_, ...) return lua_assert(...) end })

local function fail(msg, level) error(msg, (level or 1) + 2) end

function assert.equal(expected, actual, msg)
  if not vim.deep_equal(expected, actual) then
    fail(("%sexpected %s\n     got %s"):format(msg and msg .. ": " or "", vim.inspect(expected), vim.inspect(actual)))
  end
end

function assert.truthy(v, msg)
  if not v then fail(msg or ("expected truthy, got " .. vim.inspect(v))) end
end

function assert.falsy(v, msg)
  if v then fail(msg or ("expected falsy, got " .. vim.inspect(v))) end
end

--- `list` contains an item equal to `item` (strings: exact match).
function assert.contains(list, item, msg)
  for _, v in ipairs(list) do
    if vim.deep_equal(v, item) then return end
  end
  fail(("%sexpected %s in %s"):format(msg and msg .. ": " or "", vim.inspect(item), vim.inspect(list)))
end

function assert.matches(pattern, s, msg)
  if type(s) ~= "string" or not s:find(pattern) then
    fail(("%sexpected %s to match %q"):format(msg and msg .. ": " or "", vim.inspect(s), pattern))
  end
end

-- Headless `nvim -l` keeps windows 80 columns wide whatever 'columns' says:
-- a narrower panel leaves the code window room for boxes and side by side.
do
  local purr = require("purr")
  purr.defaults.panel_width = 30
  purr.config.panel_width = 30
end

local filter = _G.arg and _G.arg[1]
local files = vim.fn.glob(root .. "/tests/*_spec.lua", false, true)
table.sort(files)
for _, file in ipairs(files) do
  if not filter or vim.fn.fnamemodify(file, ":t"):find(filter) then
    describe(vim.fn.fnamemodify(file, ":t:r"), function()
      local chunk, err = loadfile(file)
      local ok, run_err = chunk ~= nil, err
      if chunk then ok, run_err = xpcall(chunk, debug.traceback) end
      if not ok then table.insert(results.failed, { name = file, err = run_err }) end
    end)
  end
end

for _, f in ipairs(results.failed) do
  io.stderr:write(("FAIL %s\n%s\n\n"):format(f.name, f.err))
end
io.stdout:write(("%d passed, %d failed\n"):format(results.passed, #results.failed))
os.exit(#results.failed == 0 and 0 or 1)
