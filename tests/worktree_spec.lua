-- Worktree reviews, headless on the demo repo with main checked out: the
-- review tab, the code in .purr/<key>/wt, state in the main checkout, the chat.
local purr = require("purr")
local ask = require("purr.ask")
local store = require("purr.store")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local FIXTURE = root .. "/fixtures/chat-stream.jsonl"

local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
local feature = "feature/notebook-members"
local key = "branch-feature-notebook-members"
local wt = dir .. "/.purr/" .. key .. "/wt"

local stub_dir = vim.fn.tempname()
vim.fn.mkdir(stub_dir, "p")
local stub = stub_dir .. "/claude"
vim.fn.writefile({
  "#!/bin/bash",
  "d=" .. vim.fn.shellescape(stub_dir),
  "printf '%s\\n' \"$@\" > \"$d/args\"; pwd > \"$d/cwd\"; cat > \"$d/stdin\"",
  "cat " .. vim.fn.shellescape(FIXTURE),
}, stub)
vim.fn.setfperm(stub, "rwxr-xr-x")
local function read(path) return table.concat(vim.fn.readfile(path), "\n") end

local notify = purr.notify
purr.notify = function() end
vim.cmd("runtime plugin/purr.lua")
vim.cmd("Purr close")
local config = purr.config
purr.setup({ claude = stub, panel_width = 30, guide = false })
vim.cmd("silent! tabonly | silent! only | enew")
local cwd = vim.fn.getcwd()

describe("a branch that isn't checked out", function()
  vim.fn.chdir(dir)
  vim.cmd("Purr " .. feature)
  local s = purr.session

  it("opens in a tab page of its own whose directory is the worktree", function()
    assert.equal({ wt, dir }, { s.top, s.home })
    assert.equal(2, #vim.api.nvim_list_tabpages())
    assert.equal(s.tab, vim.api.nvim_get_current_tabpage())
    assert.equal(wt, vim.fn.getcwd(-1, 0))
    assert.equal(dir, vim.fn.getcwd(-1, 1))
    assert.equal(true, s.from_disk)
    assert.equal(wt .. "/" .. s.files[1].path, vim.api.nvim_buf_get_name(0))
    assert.equal("main", vim.trim(vim.fn.system({ "git", "-C", dir, "branch", "--show-current" })))
  end)

  it("keeps state in the main checkout's .purr/<key>/", function()
    require("purr.overlay").viewed()
    assert.equal(1, vim.tbl_count(store.read_review(dir, key).viewed))
    assert.equal(wt, store.read_target(dir, key).worktree)
  end)

  it("runs the chat in the worktree, with the diff's directory added", function()
    vim.cmd("edit " .. wt .. "/app/handlers/notebooks.py")
    vim.cmd("26,29Purr ask Why?")
    assert.truthy(vim.wait(5000, function() return next(ask.runs) == nil end, 10))
    assert.equal(wt, vim.fn.resolve(vim.trim(read(stub_dir .. "/cwd"))))
    local args = vim.fn.readfile(stub_dir .. "/args")
    assert.equal(dir .. "/.purr/" .. key, args[vim.fn.index(args, "--add-dir") + 2])
    local diff = dir .. "/.purr/" .. key .. "/diff.patch"
    assert.truthy(read(stub_dir .. "/stdin"):find("(whole diff: " .. diff .. ")", 1, true))
    assert.equal(1, vim.fn.filereadable(diff))
    assert.equal(1, #store.read_threads(dir, key))
  end)

  it(":Purr close closes the tab page", function()
    vim.cmd("Purr close")
    assert.equal(1, #vim.api.nvim_list_tabpages())
    assert.equal(dir, vim.fn.getcwd())
    assert.equal(1, vim.fn.isdirectory(wt))
  end)
end)

describe(":Purr reviews", function()
  local select, confirm = vim.ui.select, vim.fn.confirm
  local picks, shown = {}, {}
  vim.ui.select = function(items, opts, cb)
    table.insert(shown, vim.tbl_map(opts.format_item or tostring, items))
    local want = table.remove(picks, 1)
    for i, item in ipairs(items) do
      if (opts.format_item or tostring)(item) == want then return cb(item, i) end
    end
    cb(nil)
  end
  local confirmed = {}
  local answer = 1
  vim.fn.confirm = function(msg) table.insert(confirmed, msg); return answer end
  vim.cmd("Purr close")
  local feature_label = feature .. " · 0 open comments · worktree"

  it("lists the reviews and opens the chosen one in its worktree, in one step", function()
    shown, picks = {}, { feature_label }
    vim.cmd("Purr reviews")
    assert.equal({ { feature_label } }, shown)
    assert.equal({ key, wt }, { purr.session.target.key, purr.session.top })
    assert.equal(wt, vim.fn.getcwd(-1, 0))
  end)

  it("reviews! keeps the review when the confirm says no", function()
    answer, confirmed = 2, {}
    picks = { feature_label }
    vim.cmd("Purr reviews!")
    answer = 1
    assert.matches("^Remove the review " .. vim.pesc(key), confirmed[1])
    assert.equal(key, purr.session.target.key)
    assert.equal(1, vim.fn.isdirectory(dir .. "/.purr/" .. key))
  end)

  it("reviews! warns about unsaved buffers and uncommitted edits", function()
    assert.equal({ unsaved = {}, edited = false }, store.risks(dir, key))
    vim.fn.writefile({ "edited" }, wt .. "/EDITED.md")
    vim.cmd("edit " .. wt .. "/app/handlers/notebooks.py")
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "# unsaved" })
    assert.equal({ unsaved = { "app/handlers/notebooks.py" }, edited = true }, store.risks(dir, key))
    answer, confirmed = 2, {}
    picks = { feature_label }
    vim.cmd("Purr reviews!")
    answer = 1
    assert.matches("1 unsaved buffer and uncommitted edits in the worktree will be lost", confirmed[1])
    assert.truthy(vim.bo.modified)
    assert.equal(1, vim.fn.filereadable(wt .. "/EDITED.md"))
  end)

  it("reviews! removes the open review: closed, worktree, buffers and state gone", function()
    picks = { feature_label }
    vim.cmd("Purr reviews!")
    assert.equal(nil, purr.session)
    assert.equal(1, #vim.api.nvim_list_tabpages())
    assert.equal(0, vim.fn.isdirectory(dir .. "/.purr/" .. key))
    assert.falsy(vim.fn.system({ "git", "-C", dir, "worktree", "list" }):find(key, 1, true))
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      assert.falsy(vim.api.nvim_buf_get_name(b):find(wt, 1, true), vim.api.nvim_buf_get_name(b))
    end
  end)

  vim.ui.select, vim.fn.confirm = select, confirm
end)

describe("purr clean", function()
  local function clean(...)
    return vim.system({ root .. "/bin/purr", "clean", feature, ... }, { cwd = dir, text = true }):wait()
  end

  it("refuses to drop uncommitted edits in the worktree without --force", function()
    vim.cmd("Purr " .. feature)
    vim.cmd("Purr close")
    vim.fn.writefile({ "edited" }, wt .. "/EDITED.md")
    local res = clean()
    assert.equal(1, res.code)
    assert.matches("uncommitted edits in the worktree will be lost", res.stderr)
    assert.equal(1, vim.fn.filereadable(wt .. "/EDITED.md"))
    res = clean("--force")
    assert.equal(0, res.code, res.stderr)
    assert.equal(0, vim.fn.isdirectory(dir .. "/.purr/" .. key))
  end)
end)

describe("a PR that isn't checked out", function()
  local bin = vim.fn.tempname()
  vim.fn.mkdir(bin, "p")
  local oid = vim.trim(vim.fn.system({ "git", "-C", dir, "rev-parse", feature }))
  vim.fn.writefile({ vim.json.encode({ number = 12, title = "Members", body = "", url = "https://github.com/demo/n/pull/12",
    author = { login = "demo" }, baseRefName = "main", headRefName = feature, headRefOid = oid, state = "OPEN" }) },
    bin .. "/pr.json")
  vim.fn.writefile({ "#!/usr/bin/env bash", "cat " .. vim.fn.shellescape(bin .. "/pr.json") }, bin .. "/gh")
  vim.fn.setfperm(bin .. "/gh", "rwxr-xr-x")
  local path = vim.env.PATH
  vim.env.PATH = bin .. ":" .. path
  vim.fn.system({ "git", "-C", dir, "remote", "add", "origin", dir })

  it("opens the overview over the worktree tab; :Purr close closes both", function()
    purr.close()
    vim.cmd("Purr 12")
    vim.wait(5000, function() return purr.session ~= nil end)
    local pwt = dir .. "/.purr/pr-12/wt"
    assert.equal(pwt, purr.session.top)
    assert.equal(3, #vim.api.nvim_list_tabpages())
    assert.equal(pwt, vim.fn.getcwd(-1, 0))
    vim.cmd("Purr close")
    assert.equal(1, #vim.api.nvim_list_tabpages())
    assert.equal(dir, vim.fn.getcwd())
  end)

  vim.env.PATH = path
  vim.fn.delete(bin, "rf")
end)

vim.fn.chdir(cwd)
purr.notify = notify
purr.config = config
vim.fn.delete(dir, "rf")
vim.fn.delete(stub_dir, "rf")
