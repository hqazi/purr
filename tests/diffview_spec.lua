-- The diff buffer, headless on the demo repo.
local purr = require("purr")
local dv = require("purr.diffview")
local store = require("purr.store")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
local feature = "feature/notebook-members"
local function git(...)
  local res = vim.system({ "git", "-c", "user.name=a", "-c", "user.email=a@b", ... },
    { cwd = dir, text = true, env = { GIT_CONFIG_GLOBAL = "/dev/null" } }):wait()
  assert(res.code == 0, table.concat({ ... }, " ") .. ": " .. (res.stderr or ""))
  return vim.trim(res.stdout)
end
vim.cmd("runtime plugin/purr.lua")

local function open(args)
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(dir)
  vim.cmd("Purr close")
  vim.cmd("Purr " .. (args or ""))
  vim.cmd("Purr diff")
  vim.fn.chdir(cwd)
  return dv.state
end
local function lines() return vim.api.nvim_buf_get_lines(dv.state.buf, 0, -1, false) end
local function cur() return vim.api.nvim_win_get_cursor(0)[1] end
-- quiet the "LSP is not available" notice
local notify = purr.notify
purr.notify = function() end
local function keys(k) vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "mx", false) end
local function header(path)
  for _, e in ipairs(dv.state.model.files) do
    if e.file.path == path then return e.start, e end
  end
end
--- The statuscolumn text of buffer line `l`, trimmed.
local function numbers(l)
  local s = vim.api.nvim_eval_statusline(vim.wo.statuscolumn, { winid = 0, use_statuscol_lnum = l }).str
  return vim.trim(s)
end
--- First buffer line whose text is `text`, after line `from`.
local function line_of(text, from)
  for l = (from or 1), #lines() do
    if lines()[l] == text then return l end
  end
end

describe("branch target, not checked out", function()
  local st = open(feature)

  it("renders added, modified, deleted and renamed files", function()
    assert.equal("purr-diff", vim.bo.filetype)
    local ls = lines()
    assert.contains(ls, "▾ app/authz.py  +11 −0  added")
    assert.contains(ls, "▾ app/legacy_acl.py  +0 −8  deleted")
    assert.contains(ls, "▾ docs/api.md → docs/notebooks.md  +4 −4  renamed")
    assert.equal(8, #st.model.files)
    assert.equal(false, st.from_disk)
  end)

  it("shows old and new numbers in the statuscolumn", function()
    local h = header("app/authz.py")
    assert.equal("1", numbers(h + 2))
    local d = header("app/legacy_acl.py")
    assert.equal("1", numbers(d + 2))
    assert.matches("^%-", lines()[d + 2])
    local r = header("docs/notebooks.md")
    local l = line_of(" ## GET /notebooks", r)
    assert.equal("3  3", numbers(l))
    local add = line_of("+Lists the notebooks of the caller's team that the caller is a member of.", r)
    assert.equal("5", numbers(add))
    assert.equal("", numbers(header("app/authz.py")))
  end)

  it("folds the generated file", function()
    local g = header("app/generated/api_types.py")
    assert.equal(g, vim.fn.foldclosed(g + 1))
    assert.equal(-1, vim.fn.foldclosed(header("app/authz.py") + 1))
  end)

  it("gf opens a read-only git show buffer", function()
    local h = header("app/authz.py")
    vim.api.nvim_win_set_cursor(0, { h + 3, 2 })
    keys("gf")
    assert.matches("^purr://%x+/app/authz.py$", vim.api.nvim_buf_get_name(0))
    assert.equal({ 2, false }, { cur(), vim.bo.modifiable })
    assert.equal("python", vim.bo.filetype)
    keys("<C-o>")
    assert.equal({ dv.state.buf, h + 3 }, { vim.api.nvim_get_current_buf(), cur() })
  end)

  dv.close()
end)

describe("changes target", function()
  git("checkout", "-q", feature)
  vim.fn.writefile({ "notes" }, dir .. "/NOTES.txt")
  local authz = vim.fn.readfile(dir .. "/app/authz.py")
  table.insert(authz, 3, "# edited")
  vim.fn.writefile(authz, dir .. "/app/authz.py")
  git("rm", "-q", "tests/test_notebooks_authz.py")
  git("mv", "migrations/0007_notebook_members.sql", "migrations/0008_notebook_members.sql")
  local st = open()

  it("renders untracked, modified, deleted and renamed files", function()
    assert.equal("changes", st.session.target.key)
    assert.equal(true, st.from_disk)
    assert.equal({
      "▾ NOTES.txt  +1 −0  untracked", "@@ -0,0 +1,1 @@", "+notes", "",
      "▾ app/authz.py  +1 −0",
    }, vim.list_slice(lines(), 1, 5))
    assert.contains(lines(), "▾ migrations/0007_notebook_members.sql → migrations/0008_notebook_members.sql  +0 −0  renamed")
    assert.contains(lines(), "▾ tests/test_notebooks_authz.py  +0 −33  deleted")
    assert.equal("1", numbers(3))
    local l = line_of("+# edited")
    assert.equal({ "3", "2  2" }, { numbers(l), numbers(l - 1) })
  end)

  it("] and [ move by hunk across files, } and { by file", function()
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    keys("]")
    assert.equal(header("app/authz.py") + 1, cur())
    keys("[")
    assert.equal(2, cur())
    keys("}")
    assert.equal(header("app/authz.py"), cur())
    keys("}")
    assert.equal(header("migrations/0008_notebook_members.sql"), cur())
    keys("{{")
    assert.equal(1, cur())
  end)

  it("gf opens the real file at the head line and <C-o> comes back", function()
    local l = line_of("+# edited")
    vim.api.nvim_win_set_cursor(0, { l, 0 })
    keys("gf")
    assert.equal({ dir .. "/app/authz.py", 3 }, { vim.api.nvim_buf_get_name(0), cur() })
    keys("<C-o>")
    assert.equal({ dv.state.buf, l }, { vim.api.nvim_get_current_buf(), cur() })
    assert.matches("statuscolumn", vim.wo.statuscolumn)
  end)

  it("code keys replay in the real buffer at the mapped line", function()
    local hit
    vim.keymap.set("n", "gd", function() hit = { vim.api.nvim_buf_get_name(0), cur(), vim.fn.col(".") } end)
    local l = line_of("+# edited")
    vim.api.nvim_win_set_cursor(0, { l, 3 })
    keys("gd")
    assert.equal({ dir .. "/app/authz.py", 3, 3 }, hit)
    keys("<C-o>")
    assert.equal({ dv.state.buf, l }, { vim.api.nvim_get_current_buf(), cur() })
    -- a removed line: git show of the base, no replay
    hit = nil
    vim.api.nvim_win_set_cursor(0, { header("tests/test_notebooks_authz.py") + 2, 0 })
    keys("gd")
    assert.equal(nil, hit)
    assert.matches("^purr://%x+/tests/test_notebooks_authz.py$", vim.api.nvim_buf_get_name(0))
    keys("<C-o>")
    vim.keymap.del("n", "gd")
  end)

  it("r marks viewed, folds and moves on; the mark survives reopen", function()
    local h = header("app/authz.py")
    vim.api.nvim_win_set_cursor(0, { h + 2, 0 })
    keys("r")
    assert.equal("▾ app/authz.py  +1 −0  ✓ viewed", lines()[h])
    assert.equal(h, vim.fn.foldclosed(h))
    assert.equal(header("migrations/0008_notebook_members.sql"), cur())
    assert.truthy(store.read_review(dir, "changes").viewed["app/authz.py"])
    dv.close()
    assert.equal(nil, dv.state)
    open()
    h = header("app/authz.py")
    assert.equal({ "▾ app/authz.py  +1 −0  ✓ viewed", h }, { lines()[h], vim.fn.foldclosed(h) })
  end)

  it("a changed diff clears the viewed mark", function()
    local authz2 = vim.fn.readfile(dir .. "/app/authz.py")
    table.insert(authz2, 1, "# more")
    vim.fn.writefile(authz2, dir .. "/app/authz.py")
    keys("R")
    local h = header("app/authz.py")
    assert.equal({ "▾ app/authz.py  +2 −0  changed since viewed", -1 }, { lines()[h], vim.fn.foldclosed(h + 1) })
  end)

  it("? shows the keys and q closes the tab", function()
    local tabs = #vim.api.nvim_list_tabpages()
    keys("?")
    assert.equal("purr keys", vim.trim(vim.api.nvim_win_get_config(0).title[1][1]))
    keys("q")
    assert.equal(dv.state.buf, vim.api.nvim_get_current_buf())
    keys("q")
    assert.equal({ tabs - 1, nil }, { #vim.api.nvim_list_tabpages(), dv.state })
  end)
end)

vim.fn.delete(dir, "rf")
purr.notify = notify
