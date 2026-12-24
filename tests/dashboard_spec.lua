-- The dashboard: build (pure), then :Purr home / reviews / prs on the demo repo with a stub gh.
local dash = require("purr.dashboard")
local purr = require("purr")
local store = require("purr.store")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

-- 2026-03-10T12:00:00Z
local now = 1773144000

--- The lines of `b` (from build) with group `group`, as their highlighted text.
local function hl_texts(b, group)
  local out = {}
  for _, h in ipairs(b.hls) do
    if h[4] == group then table.insert(out, b.lines[h[1] + 1]:sub(h[2] + 1, h[3])) end
  end
  return out
end

describe("dashboard.build", function()
  it("an empty repo: no changes, no reviews, the PRs loading in the header", function()
    local b = dash.build({ tab = "reviews", here = {}, reviews = {}, prs = { loading = true } }, { width = 72, now = now })
    assert.matches("^  %[R%] Reviews %(0%)   %[P%] Pull requests %(…%) +g%? help   q close$", b.lines[1])
    assert.equal(70, vim.fn.strdisplaywidth(b.lines[1]), "two columns short of the width")
    assert.equal({ "  Here", "    no changes here", "", "  Reviews", "    no reviews in .purr/ yet" },
      vim.list_slice(b.lines, 3, 7))
    assert.matches("<CR> open   dd remove   D remove merged/closed   r refresh", b.lines[#b.lines])
    assert.equal({}, b.rows)
    assert.equal({ "[R] Reviews (0)" }, hl_texts(b, "PurrDashTabActive"))
  end)

  it("here rows and reviews with each marker; the open one marked", function()
    local reviews = {
      { key = "pr-42", target = { kind = "pr", number = 42, title = "Authorise notebook reads", state = "open" },
        open = 2, worktree = true, when = now - 7200, viewed = 3, total = 7, guide = true,
        risks = { unsaved = {}, edited = false } },
      { key = "branch-feature-x", target = { kind = "branch", branch = "feature/x" }, open = 0, viewed = 0, total = 4,
        risks = { unsaved = {} } },
      { key = "pr-38", target = { kind = "pr", number = 38, title = "Old migration", state = "merged" }, open = 0,
        worktree = true, when = now - 3 * 86400, risks = { unsaved = { "a.py" }, edited = true } },
    }
    local b = dash.build({ tab = "reviews", current = "pr-42", reviews = reviews, prs = { groups = {} },
      here = { { label = "uncommitted changes", files = 4, words = {} },
        { label = "feature/x vs main", files = 1, words = { "feature/x" } } } }, { width = 72, now = now })
    assert.matches("Pull requests %(0%)", b.lines[1])
    assert.matches("^    uncommitted changes +4 files$", b.lines[4])
    assert.matches("^    feature/x vs main +1 file$", b.lines[5])
    assert.equal({ kind = "here", words = { "feature/x" } }, b.rows[5])
    assert.matches("^  ▸ PR #42  Authorise notebook reads +3/7 viewed · 2 open · guide$", b.lines[8])
    assert.equal("      worktree · opened 2h ago", b.lines[9])
    assert.matches("^    branch feature/x +0/4 viewed$", b.lines[10])
    assert.matches("^    PR #38  Old migration +merged · ⚠ edited · ⚠ unsaved$", b.lines[11])
    assert.equal("      worktree · opened 3d ago", b.lines[12])
    assert.equal(reviews[1], b.rows[8].entry)
    assert.equal(b.rows[8], b.rows[9])
    assert.equal(reviews[3], b.rows[12].entry)
    assert.equal({ "merged", "⚠ edited", "⚠ unsaved" }, hl_texts(b, "PurrDashWarn"))
  end)

  it("a long title is cut to its column", function()
    local b = dash.build({ tab = "reviews", here = {}, reviews = { { key = "pr-1", open = 0, risks = {},
      target = { kind = "pr", number = 1, title = ("x"):rep(80) } } } }, { width = 60, now = now })
    assert.matches("^    PR #1  x+…  $", b.lines[7])
    assert.equal(4 + 26 + 2, vim.fn.strdisplaywidth(b.lines[7]))
  end)

  it("Here while git answers: checking", function()
    local b = dash.build({ tab = "reviews", reviews = {}, prs = { loading = true } }, { width = 72 })
    assert.equal({ "  Here", "    checking…" }, vim.list_slice(b.lines, 3, 4))
  end)

  it("the PRs loading: a spinner", function()
    local b = dash.build({ tab = "prs", reviews = {}, prs = { loading = true } }, { width = 72, frame = 1 })
    assert.equal("  ⠙ loading…", b.lines[3])
    assert.equal({ "[P] Pull requests (…)" }, hl_texts(b, "PurrDashTabActive"))
  end)

  it("gh failing: the error", function()
    local b = dash.build({ tab = "prs", reviews = {}, prs = { err = "gh pr list: not logged in" } }, { width = 72 })
    assert.equal("  gh pr list: not logged in", b.lines[3])
    assert.equal({ "  gh pr list: not logged in" }, hl_texts(b, "PurrDashWarn"))
    assert.matches("Pull requests   ", b.lines[1])
  end)

  it("both PR groups, a PR in both once, a reviewed one marked", function()
    local groups = {
      { label = "review requested", prs = {
        { number = 7, title = "Add members", author = { login = "demo" }, updatedAt = "2026-03-08T11:00:00Z" },
        { number = 9, title = "Fix ACL", author = { login = "sam" }, isDraft = true, updatedAt = "2026-03-10T09:00:00Z" },
      } },
      { label = "yours", prs = {
        { number = 9, title = "Fix ACL", author = { login = "sam" }, updatedAt = "2026-03-10T09:00:00Z" },
        { number = 3, title = "Docs", author = { login = "me" }, updatedAt = "2026-03-10T11:55:00Z" },
      } },
    }
    local reviews = { { key = "pr-7", open = 1, risks = {}, target = { kind = "pr", number = 7 } } }
    local b = dash.build({ tab = "prs", reviews = reviews, prs = { groups = groups } }, { width = 72, now = now })
    assert.matches("%[R%] Reviews %(1%)   %[P%] Pull requests %(3%)", b.lines[1])
    assert.equal("  Review requested", b.lines[3])
    assert.matches("^    #7  Add members +demo · 2d · in %.purr/ · 1 open$", b.lines[4])
    assert.matches("^    #9  Fix ACL +draft · sam · 3h$", b.lines[5])
    assert.equal({ "", "  Yours" }, { b.lines[6], b.lines[7] })
    assert.matches("^    #3  Docs +me · 5m$", b.lines[8])
    assert.equal({ { kind = "pr", number = 7 }, { kind = "pr", number = 9 }, { kind = "pr", number = 3 } },
      { b.rows[4], b.rows[5], b.rows[8] })
    assert.equal(3, vim.tbl_count(b.rows))
  end)

  it("an empty group says none", function()
    local b = dash.build({ tab = "prs", reviews = {}, prs = { groups = { { label = "review requested", prs = {} },
      { label = "yours", prs = {} } } } }, { width = 72 })
    assert.equal({ "  Review requested", "    none", "", "  Yours", "    none" }, vim.list_slice(b.lines, 3, 7))
  end)

  it("g?: the keys", function()
    local b = dash.build({ tab = "reviews", help = true, reviews = {}, prs = {} }, { width = 72 })
    assert.equal("  Keys", b.lines[3])
    assert.matches("^    dd +remove the review", b.lines[6])
    assert.equal({}, b.rows)
  end)
end)

-- The demo repo, main checked out, behind a stub gh that answers `pr list` and `pr view` (PR #12 = the demo branch).
local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
local feature = "feature/notebook-members"
local key = "branch-feature-notebook-members"
local wt = dir .. "/.purr/" .. key .. "/wt"
local function git(...) return vim.trim(vim.system({ "git", "-C", dir, ... }, { text = true }):wait().stdout) end
git("remote", "add", "origin", dir)
local oid = git("rev-parse", feature)
local bin = vim.fn.tempname()
vim.fn.mkdir(bin, "p")
vim.fn.writefile({
  "#!/usr/bin/env bash",
  'case "$1 $2" in',
  '  "pr list") case "$*" in *review-requested*) cat "$PURR_GH_DIR/requested.json";; *) cat "$PURR_GH_DIR/mine.json";; esac;;',
  '  *) cat "$PURR_GH_DIR/pr.json";;',
  "esac",
}, bin .. "/gh")
vim.fn.setfperm(bin .. "/gh", "rwxr-xr-x")
local function json(name, v) vim.fn.writefile({ vim.json.encode(v) }, bin .. "/" .. name) end
json("requested.json", { { number = 12, title = "Authorise reads by membership", author = { login = "demo" },
  updatedAt = "2026-03-08T11:00:00Z" } })
json("mine.json", { { number = 15, title = "Docs tidy", author = { login = "me" }, updatedAt = "2026-03-10T11:00:00Z" } })
json("pr.json", { number = 12, title = "Authorise reads by membership", body = "", url = "https://github.com/demo/n/pull/12",
  author = { login = "demo" }, baseRefName = "main", headRefName = feature, headRefOid = oid, state = "OPEN" })
local path, gh_dir = vim.env.PATH, vim.env.PURR_GH_DIR
vim.env.PATH, vim.env.PURR_GH_DIR = bin .. ":" .. path, bin

local notes = {}
local notify, confirm = purr.notify, vim.fn.confirm
purr.notify = function(msg, level) table.insert(notes, { msg = msg, level = level }) end
local confirmed, answer = {}, 1
vim.fn.confirm = function(msg) table.insert(confirmed, msg); return answer end
local config = purr.config
purr.setup({ guide = false })
vim.cmd("runtime plugin/purr.lua")
vim.cmd("Purr close")
vim.cmd("silent! tabonly | silent! only | enew")
local cwd = vim.fn.getcwd()
vim.fn.chdir(dir)

local function lines() return vim.api.nvim_buf_get_lines(dash.state.buf, 0, -1, false) end
--- Put the cursor on the first line of the dashboard that has `text`.
local function on(text)
  for i, l in ipairs(lines()) do
    if l:find(text, 1, true) then return vim.api.nvim_win_set_cursor(dash.state.win, { i, 0 }) end
  end
  error("no line with " .. text .. " in\n" .. table.concat(lines(), "\n"))
end
local function press(keys) vim.api.nvim_feedkeys(vim.keycode(keys), "mx", false) end
--- Wait for the PR list to land.
local function settle() vim.wait(5000, function() return dash.state and not dash.state.data.prs.loading end) end
--- Open the dashboard with `cmd` and wait for its git calls (Here, each review's counts and worktree status).
local function home(cmd)
  vim.cmd(cmd or "Purr home")
  assert.truthy(vim.wait(5000, function() return dash.state and dash.state.pending == 0 end), "git calls pending")
end

describe(":Purr home on the demo repo", function()
  it("opens a centred float on Reviews, with the current branch's changes under Here", function()
    vim.fn.writefile({ "new" }, dir .. "/NEW.md")
    vim.cmd("Purr home")
    assert.truthy(dash.state.pending > 0, "the float opens before git answers")
    assert.equal("    checking…", lines()[4])
    assert.truthy(vim.wait(5000, function() return dash.state.pending == 0 end))
    assert.matches("uncommitted changes", vim.api.nvim_get_current_line(), "the cursor stays on the first row")
    local st = dash.state
    assert.equal(st.win, vim.api.nvim_get_current_win())
    local cfg = vim.api.nvim_win_get_config(st.win)
    assert.equal("editor", cfg.relative)
    assert.equal("reviews", st.tab)
    assert.equal("purr-dashboard", vim.bo[st.buf].filetype)
    assert.matches("%[R%] Reviews %(0%)", lines()[1])
    on("uncommitted changes")
    assert.matches("1 file$", vim.api.nvim_get_current_line())
    settle()
    press("q")
    assert.equal(nil, dash.state)
    vim.fn.delete(dir .. "/NEW.md")
  end)

  it("<CR> on a review opens it", function()
    purr.open({ feature })
    vim.cmd("Purr close")
    home()
    on("branch feature/")
    assert.matches("0/%d+ viewed", vim.api.nvim_get_current_line())
    settle()
    press("<CR>")
    assert.equal(nil, dash.state)
    assert.equal({ key, wt }, { purr.session.target.key, purr.session.top })
  end)

  it("marks the open review; dd says no on a line that isn't a review", function()
    home("Purr reviews")
    on("branch feature/")
    assert.matches("^  ▸ ", vim.api.nvim_get_current_line())
    on("worktree · opened")
    local l = vim.api.nvim_win_get_cursor(0)[1]
    dash.render()
    assert.equal(l, vim.api.nvim_win_get_cursor(0)[1], "a redraw keeps the cursor on a review's second line")
    on("Here")
    notes = {}
    press("dd")
    assert.matches("dd removes a review", notes[#notes].msg)
    settle()
    dash.close()
  end)

  it("dd keeps the review when the confirm says no, and warns about what would be lost", function()
    vim.fn.writefile({ "edited" }, wt .. "/EDITED.md")
    vim.cmd("edit " .. wt .. "/app/handlers/notebooks.py")
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "# unsaved" })
    home()
    on("branch feature/")
    assert.matches("⚠ edited · ⚠ unsaved", vim.api.nvim_get_current_line())
    answer, confirmed = 2, {}
    press("dd")
    answer = 1
    assert.matches("^Remove the review " .. vim.pesc(key), confirmed[1])
    assert.matches("1 unsaved buffer and uncommitted edits in the worktree will be lost", confirmed[1])
    assert.equal(1, vim.fn.isdirectory(dir .. "/.purr/" .. key))
    settle()
    dash.close()
  end)

  it("dd removes a worktree review after the confirm: closed, worktree, buffers and state gone", function()
    home()
    on("branch feature/")
    settle()
    local prs = dash.state.data.prs
    press("dd")
    assert.equal(nil, purr.session)
    assert.equal(1, #vim.api.nvim_list_tabpages())
    assert.equal(0, vim.fn.isdirectory(dir .. "/.purr/" .. key))
    assert.falsy(git("worktree", "list"):find(key, 1, true))
    assert.equal(prs, dash.state.data.prs, "the PR list is kept, not fetched again")
    assert.truthy(vim.wait(5000, function() return vim.fn.isdirectory(dir .. "/.purr/.trash") == 0 end))
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      assert.falsy(vim.api.nvim_buf_get_name(b):find(wt, 1, true), vim.api.nvim_buf_get_name(b))
    end
    assert.truthy(dash.state, "the dashboard stays open")
    assert.matches("%[R%] Reviews %(0%)", lines()[1])
    settle()
    dash.close()
  end)

  it("D removes the reviews of merged or closed PRs in one confirm", function()
    for _, n in ipairs({ 30, 31, 32 }) do
      store.write_target(dir, { kind = "pr", key = "pr-" .. n, number = n, title = "PR " .. n, base = oid,
        head = oid, state = n == 32 and "open" or (n == 30 and "merged" or "closed") })
    end
    home()
    confirmed = {}
    press("D")
    assert.matches("^Remove 2 reviews of merged or closed PRs%?", confirmed[1])
    assert.matches("pr%-30 %(merged%)", confirmed[1])
    assert.matches("pr%-31 %(closed%)", confirmed[1])
    assert.equal({ 0, 0, 1 }, vim.tbl_map(function(n) return vim.fn.isdirectory(dir .. "/.purr/pr-" .. n) end,
      { 30, 31, 32 }))
    notes = {}
    press("D")
    assert.matches("no reviews of merged or closed PRs", notes[#notes].msg)
    settle()
    dash.close()
  end)

  it("P lists the PRs from gh, review requested first; <CR> opens one", function()
    home()
    press("P")
    assert.equal("prs", dash.state.tab)
    settle()
    local text = table.concat(lines(), "\n")
    assert.matches("Review requested\n    #12  Authorise reads by mem[^\n]-  demo · ", text)
    assert.matches("Yours\n    #15  Docs tidy +me · ", text)
    assert.matches("Pull requests %(2%)", lines()[1])
    on("#12")
    press("<CR>")
    vim.wait(5000, function() return purr.session ~= nil end)
    assert.equal("pr-12", purr.session.target.key)
    purr.close()
  end)

  it(":Purr prs opens on Pull requests; <Tab> switches; gh failing shows why", function()
    dash.close()
    vim.fn.writefile({ "#!/usr/bin/env bash", "echo 'not logged in' >&2", "exit 4" }, bin .. "/gh")
    vim.cmd("Purr prs")
    assert.equal("prs", dash.state.tab)
    settle()
    assert.matches("gh pr list: not logged in", table.concat(lines(), "\n"))
    press("<Tab>")
    assert.equal("reviews", dash.state.tab)
    assert.matches("pr%-12", vim.inspect(dash.state.data.reviews))
    dash.close()
  end)
end)

vim.fn.chdir(cwd)
purr.notify, vim.fn.confirm, purr.config = notify, confirm, config
vim.env.PATH, vim.env.PURR_GH_DIR = path, gh_dir
vim.fn.delete(bin, "rf")
vim.fn.delete(dir, "rf")
