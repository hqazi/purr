-- The file tree and the overview in the Purr panel, headless on the demo repo.
local purr = require("purr")
local panel = require("purr.panel")
local ov = require("purr.overlay")
local tree = require("purr.tree")
local overview = require("purr.overview")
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
local notify = purr.notify
purr.notify = function() end

local function open(args)
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(dir)
  vim.cmd("Purr close")
  vim.cmd("silent! only")
  vim.cmd("enew")
  vim.cmd("Purr " .. (args or ""))
  vim.fn.chdir(cwd)
  return panel.state.pst
end
local function keys(k) vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "mx", false) end
local function buf_lines(b) return vim.api.nvim_buf_get_lines(b, 0, -1, false) end
local function tree_line(pst, text)
  for l, s in ipairs(buf_lines(pst.tree.buf)) do
    if s == text then return l end
  end
end
local function right_text(b)
  local ns = vim.api.nvim_get_namespaces()["purr.overview"]
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(b, ns, 0, 0, { details = true })) do
    if m[4].virt_text then return m[4].virt_text[1][1] end
  end
end

describe("tree.build", function()
  local function e(path, extra) return { file = vim.tbl_extend("force", { path = path, status = "modified" }, extra or {}) } end
  local entries = { e("README.md"), e("app/generated/types.py", { status = "added" }), e("app/x.py"),
    e("lib/deep/one.py", { status = "deleted" }) }
  entries[3].viewed = "viewed"
  it("lays out directories, squashes single-child chains, counts and the footer", function()
    local t = tree.build(entries, { counts = { ["app/x.py"] = 2 } })
    assert.equal({ "Overview", "  M README.md", "▾ app/", "  ▾ generated/", "      A types.py", "  ✓ M x.py 2",
      "▾ lib/deep/", "    D one.py", "", "1/4 viewed" }, t.lines)
    assert.equal({ 2, 5, 6, 8 }, t.file_line)
  end)
  it("collapses a directory to its count", function()
    local t = tree.build(entries, { collapsed = { app = true } })
    assert.equal({ "Overview", "  M README.md", "▸ app/ (2)", "▾ lib/deep/", "    D one.py", "", "1/4 viewed" }, t.lines)
    assert.equal({ 2, 3, 3, 5 }, t.file_line)
  end)
end)

describe("changes target", function()
  git("checkout", "-q", feature)
  vim.fn.writefile({ "notes" }, dir .. "/NOTES.txt")
  vim.fn.writefile({ "# edited" }, dir .. "/README.md")
  git("rm", "-q", "tests/test_notebooks_authz.py")
  local pst = open()

  it("the panel's files view lists the tree, the current file marked", function()
    assert.equal({ "Overview", "  ? NOTES.txt", "  M README.md", "▾ tests/", "    D test_notebooks_authz.py", "",
      "0/3 viewed" }, buf_lines(pst.tree.buf))
    assert.equal("purr-files", vim.bo[pst.tree.buf].filetype)
    assert.equal(dir .. "/NOTES.txt", vim.api.nvim_buf_get_name(0))
  end)

  it("<CR> on a directory collapses it", function()
    vim.api.nvim_set_current_win(panel.win())
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    keys("<CR>")
    assert.equal("▸ tests/ (1)", buf_lines(pst.tree.buf)[4])
    keys("<CR>")
    assert.equal("▾ tests/", buf_lines(pst.tree.buf)[4])
  end)

  it(":Purr viewed updates the tree mark and the footer", function()
    vim.api.nvim_set_current_win(ov.code_win())
    ov.open_file(ov.current() + 1)
    vim.cmd("Purr viewed")
    assert.equal({ "✓ M README.md", "1/3 viewed" }, { buf_lines(pst.tree.buf)[3], buf_lines(pst.tree.buf)[7] })
  end)

  it("the overview: target, commits, comments, viewed count", function()
    vim.cmd("Purr overview")
    local ob = pst.overview.buf
    local ls = buf_lines(ob)
    assert.equal("uncommitted changes in " .. vim.fn.fnamemodify(dir, ":~"), ls[1])
    assert.matches("^%x+%.%.working tree$", ls[2])
    assert.contains(ls, "YOUR COMMENTS (0 open)")
    assert.equal("1/3 viewed", right_text(ob))
  end)
  vim.cmd("Purr close")
  git("reset", "-q", "--hard")
  vim.fn.delete(dir .. "/NOTES.txt")
end)

describe("branch target", function()
  local pst = open()
  it("the overview lists the commit subjects", function()
    vim.cmd("Purr overview")
    local ls = buf_lines(pst.overview.buf)
    assert.equal("branch feature/notebook-members vs main", ls[1])
    assert.equal(("%s..working tree"):format(git("rev-parse", "--short=7", "main")), ls[2])
    assert.equal({ "", "COMMITS (1)", ("  %s Authorise notebook reads by membership"):format(git("rev-parse", "--short", "HEAD")),
      "", "YOUR COMMENTS (0 open)", "  none yet" }, vim.list_slice(ls, 3))
    assert.equal("0/8 viewed", right_text(pst.overview.buf))
  end)
  it("the tree squashes nothing it should not", function()
    assert.contains(buf_lines(pst.tree.buf), "  ▾ generated/")
  end)
  vim.cmd("Purr close")
end)

describe("PR target with a stub gh", function()
  local bin = vim.fn.tempname()
  vim.fn.mkdir(bin, "p")
  vim.fn.writefile({ "#!/usr/bin/env bash", 'cat "$PURR_GH_PR"' }, bin .. "/gh")
  vim.fn.setfperm(bin .. "/gh", "rwxr-xr-x")
  local path = vim.env.PATH
  vim.env.PATH, vim.env.PURR_GH_PR = bin .. ":" .. path, bin .. "/pr.json"
  vim.fn.writefile({ vim.json.encode({ number = 12, title = "Authorise reads by membership",
    body = "Adds **members**.\r\n\r\n- reads check `notebook_members`\r\n- drops the legacy ACL\r\n",
    url = "https://github.com/demo/notebooks/pull/12", author = { login = "demo" }, baseRefName = "main",
    headRefName = feature, headRefOid = git("rev-parse", "HEAD"), state = "OPEN" }) }, bin .. "/pr.json")
  git("remote", "add", "origin", dir)
  local pst = open("12")

  it("opens on the overview, in its own tab, with the description", function()
    assert.truthy(require("purr.overview").shown())
    assert.equal({ pst.overview.buf, 2 }, { vim.api.nvim_get_current_buf(), #vim.api.nvim_list_tabpages() })
    assert.equal("files", panel.state.view)
    assert.equal({ "PR #12 · Authorise reads by membership", "https://github.com/demo/notebooks/pull/12", "",
      "DESCRIPTION", "  Adds **members**.", "", "  - reads check `notebook_members`", "  - drops the legacy ACL", "",
      "YOUR COMMENTS (0 open)", "  none yet" }, buf_lines(pst.overview.buf))
    assert.equal("open · demo · 0/8 viewed", right_text(pst.overview.buf))
  end)

  it("highlights the description as markdown", function()
    local groups = {}
    local ns = vim.api.nvim_get_namespaces()["purr.overview"]
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(pst.overview.buf, ns, { 4, 0 }, { 7, -1 }, { details = true })) do
      groups[m[4].hl_group or ""] = { m[2], m[3] }
    end
    assert.equal({ 4, 7 }, groups["@markup.strong.markdown_inline"])
    assert.equal({ 6, 16 }, groups["@markup.raw.markdown_inline"])
  end)

  it("<CR> on a tree file opens it in the code window", function()
    vim.cmd("Purr panel files")
    local g = tree_line(pst, "  ▾ generated/") + 1
    vim.api.nvim_set_current_win(panel.win())
    vim.api.nvim_win_set_cursor(0, { g, 0 })
    keys("<CR>")
    local f = purr.session.files[pst.tree.layout.rows[g].file]
    assert.equal(dir .. "/" .. f.path, vim.api.nvim_buf_get_name(0))
  end)
  vim.cmd("Purr close")
  vim.env.PATH = path
  vim.fn.delete(bin, "rf")
end)

vim.fn.delete(dir, "rf")
purr.notify = notify
