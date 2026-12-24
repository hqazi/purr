local store = require("purr.store")

describe("store keys", function()
  it("slugs branch names", function()
    assert.equal("feature-notebook-members", store.slug("feature/notebook-members"))
    assert.equal("a.b_c-d", store.slug("a.b_c-d"))
    assert.equal("x-y-z--", store.slug("x y@z/ä"):sub(1, 7))
  end)

  it("finds the checkout that holds .purr/ from a review worktree", function()
    assert.equal({ "/src/app" }, { store.home("/src/app") })
    assert.equal({ "/src/app", "pr-12" }, { store.home("/src/app/.purr/pr-12/wt") })
    assert.equal({ "/src/app/.purr/pr-12/wt/x" }, { store.home("/src/app/.purr/pr-12/wt/x") })
    assert.equal("/src/app/.purr/branch-x/wt", store.worktree("/src/app", "branch-x"))
  end)

  it("labels reviews for the list", function()
    assert.equal("#12 Fix it · 1 open comment · merged · worktree", store.label({ key = "pr-12", open = 1, worktree = true,
      target = { kind = "pr", number = 12, title = "Fix it", state = "merged" } }))
    assert.equal("#12 · 0 open comments", store.label({ key = "pr-12", open = 0, target = { kind = "pr", number = 12, state = "open" } }))
    assert.equal("me/x · 2 open comments", store.label({ key = "branch-me-x", open = 2, target = { kind = "branch", branch = "me/x" } }))
    assert.equal("uncommitted changes · 0 open comments", store.label({ key = "changes", open = 0, target = { kind = "changes" } }))
  end)

  it("warns about what removing a review would lose", function()
    assert.equal(nil, store.risk_text({ unsaved = {}, edited = false }))
    assert.equal("1 unsaved buffer will be lost", store.risk_text({ unsaved = { "a.py" }, edited = false }))
    assert.equal("uncommitted edits in the worktree will be lost", store.risk_text({ unsaved = {}, edited = true }))
    assert.equal("2 unsaved buffers and uncommitted edits in the worktree will be lost",
      store.risk_text({ unsaved = { "a.py", "b.py" }, edited = true }))
  end)

  it("makes keys per kind", function()
    assert.equal("changes", store.key({ kind = "changes" }))
    assert.equal("branch-me-fix-1", store.key({ kind = "branch", branch = "me/fix#1" }))
    assert.equal("pr-42", store.key({ kind = "pr", number = 42 }))
  end)
end)

describe("store files", function()
  local top = vim.fn.tempname()
  vim.fn.mkdir(top, "p")

  it("writes and reads target.json", function()
    local t = { kind = "pr", key = "pr-7", number = 7, base = "abc", baseRef = "origin/main", body = "x\ny" }
    assert.truthy(store.write_target(top, t))
    assert.equal(t, store.read_target(top, "pr-7"))
  end)

  it("defaults review.json and writes empty maps as objects", function()
    local r = store.read_review(top, "changes")
    assert.equal({ viewed = {}, sections = {}, comments = {}, dismissed = {} }, r)
    assert.truthy(store.write_review(top, "changes", r))
    local raw = table.concat(vim.fn.readfile(top .. "/.purr/changes/review.json"))
    for _, part in ipairs({ '"comments":%[%]', '"dismissed":{}', '"viewed":{}', '"sections":{}' }) do assert.matches(part, raw) end
    r.viewed["a.lua"] = "h1"
    store.write_review(top, "changes", r)
    assert.equal("h1", store.read_review(top, "changes").viewed["a.lua"])
  end)

  it("reports a broken file", function()
    vim.fn.writefile({ "{nope" }, top .. "/.purr/changes/review.json")
    local r, err = store.read_review(top, "changes")
    assert.equal(nil, r)
    assert.matches("review.json", err)
  end)

  it("cleans a key", function()
    assert.truthy(store.clean(top, "pr-7"))
    assert.falsy(store.clean(top, "pr-7"))
    assert.equal(0, vim.fn.isdirectory(top .. "/.purr/pr-7"))
  end)

  it("cleans a key in the background: gone from .purr/ at once, deleted from the trash after", function()
    store.write_target(top, { kind = "pr", key = "pr-8", number = 8 })
    vim.fn.mkdir(store.trash(top) .. "/pr-1-123/wt", "p") -- left behind by an earlier rm
    assert.truthy(store.clean(top, "pr-8", true))
    assert.equal(0, vim.fn.isdirectory(top .. "/.purr/pr-8"))
    assert.equal({}, vim.tbl_map(function(e) return e.key end, store.reviews(top)))
    assert.truthy(vim.wait(5000, function() return vim.fn.isdirectory(store.trash(top)) == 0 end), "the trash is emptied")
    assert.falsy(store.clean(top, "pr-8", true))
  end)

  it("takes a known worktree state instead of running git status", function()
    assert.equal({ unsaved = {}, edited = true }, store.risks(top, "pr-9", true))
    assert.equal({ unsaved = {}, edited = false }, store.risks(top, "pr-9"))
  end)

  vim.fn.delete(top, "rf")
end)
