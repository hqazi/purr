-- Syntax highlighting and word diff in the diff buffer, headless with the
-- bundled Lua parser on a small scratch repo.
local dv = require("purr.diffview")
local syntax = require("purr.syntax")

local dir = vim.fn.resolve(vim.fn.tempname())
vim.fn.mkdir(dir, "p")
local function git(...)
  local res = vim.system({ "git", "-c", "user.name=a", "-c", "user.email=a@b", ... },
    { cwd = dir, text = true, env = { GIT_CONFIG_GLOBAL = "/dev/null" } }):wait()
  assert(res.code == 0, table.concat({ ... }, " ") .. ": " .. (res.stderr or ""))
end
local function write(path, lines) vim.fn.writefile(lines, dir .. "/" .. path) end
git("init", "-q", "-b", "main")
write("m.lua", { "local M = {}", "", "function M.greet(name)", "  return 'hello ' .. name", "end", "", "return M" })
write("notes.zzz", { "alpha", "x beta y z" })
git("add", ".")
git("commit", "-q", "-m", "base")
write("m.lua", { "local M = {}", "", "function M.greet(name)", "  return 'hi ' .. name", "end",
  "", "local function shout(s)", "  return s:upper()", "end", "", "return M" })
write("notes.zzz", { "alpha", "x gamma y z" })
vim.cmd("runtime plugin/purr.lua")

local function open()
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(dir)
  vim.cmd("Purr close")
  vim.cmd("Purr")
  vim.cmd("Purr diff")
  vim.fn.chdir(cwd)
  return dv.state
end

local function line_of(text)
  for l, s in ipairs(vim.api.nvim_buf_get_lines(dv.state.buf, 0, -1, false)) do
    if s == text then return l end
  end
  error("no line " .. text)
end

--- Highlight groups of syntax extmarks covering buffer line `l`, column `col` (0-based).
local function groups_at(l, col)
  local out = {}
  local marks = vim.api.nvim_buf_get_extmarks(dv.state.buf, syntax.ns, { l - 1, 0 }, { l - 1, -1 }, { details = true })
  for _, mk in ipairs(marks) do
    local d = mk[4]
    if mk[3] <= col and col < d.end_col then table.insert(out, d.hl_group) end
  end
  return out
end

describe("syntax", function()
  local st = open()

  it("puts treesitter captures on added and context lines, after the prefix", function()
    local add = line_of("+local function shout(s)")
    assert.contains(groups_at(add, 1), "@keyword.lua")
    -- the prefix column is not highlighted
    assert.equal(0, #groups_at(add, 0))
    local ctx = line_of(" function M.greet(name)")
    assert.contains(groups_at(ctx, 1), "@keyword.function.lua")
    assert.contains(groups_at(line_of(" return M"), 1), "@keyword.return.lua")
  end)

  it("highlights removed lines from the base contents", function()
    assert.contains(groups_at(line_of("-  return 'hello ' .. name"), 12), "@string.lua")
  end)

  it("ranks syntax below the add/remove tint", function()
    local add = line_of("+local function shout(s)")
    local marks = vim.api.nvim_buf_get_extmarks(st.buf, syntax.ns, { add - 1, 0 }, { add - 1, -1 }, { details = true })
    for _, mk in ipairs(marks) do
      assert.truthy(mk[4].priority < 110 or mk[4].hl_group == "PurrAddedText")
    end
  end)

  it("emphasises the changed word of a one-word change", function()
    local del, add = line_of("-  return 'hello ' .. name"), line_of("+  return 'hi ' .. name")
    local function words(l, group)
      local out = {}
      for _, mk in ipairs(vim.api.nvim_buf_get_extmarks(st.buf, syntax.ns, { l - 1, 0 }, { l - 1, -1 }, { details = true })) do
        if mk[4].hl_group == group then
          table.insert(out, vim.api.nvim_buf_get_lines(st.buf, l - 1, l, false)[1]:sub(mk[3] + 1, mk[4].end_col))
        end
      end
      return out
    end
    assert.equal({ "hello" }, words(del, "PurrRemovedText"))
    assert.equal({ "hi" }, words(add, "PurrAddedText"))
    -- no parser: no syntax, word diff still works
    assert.equal({ "beta" }, words(line_of("-x beta y z"), "PurrRemovedText"))
    assert.equal({ "gamma" }, words(line_of("+x gamma y z"), "PurrAddedText"))
  end)

  it("leaves a file type without a parser plain", function()
    assert.equal(nil, syntax.captures("notes.zzz", { "alpha" }))
    assert.equal(nil, syntax.captures("x.nosuchlang", { "a" }))
    assert.equal({}, groups_at(line_of(" alpha"), 1))
  end)

  it("skips emphasis on lines that share too little", function()
    assert.equal(nil, (syntax.word_diff("local a = 1", "print(totally, different)")))
    local ra, rb = syntax.word_diff("foo(a, b)", "foo(a, c)")
    assert.equal({ { 7, 8 } }, ra)
    assert.equal({ { 7, 8 } }, rb)
  end)

  it("timing: a 2,000-line diff", function()
    local big = {}
    for k = 1, 1000 do big[#big + 1] = ("local v%d = { name = 'x%d', n = %d }"):format(k, k, k) end
    write("big.lua", big)
    git("add", "big.lua")
    git("commit", "-q", "-m", "big")
    for k = 1, 1000 do big[k] = big[k]:gsub("name", "label") end
    write("big.lua", big)
    local t0 = vim.uv.hrtime()
    open()
    local total = (vim.uv.hrtime() - t0) / 1e6
    t0 = vim.uv.hrtime()
    syntax.apply(dv.state)
    local own = (vim.uv.hrtime() - t0) / 1e6
    io.stderr:write(("  [timing] 2,000-line diff: open %.0f ms, syntax+word diff %.0f ms\n"):format(total, own))
  end)
end)
