local store = require("purr.store")

describe("store keys", function()
  it("slugs branch names", function()
    assert.equal("feature-notebook-members", store.slug("feature/notebook-members"))
    assert.equal("a.b_c-d", store.slug("a.b_c-d"))
    assert.equal("x-y-z--", store.slug("x y@z/ä"):sub(1, 7))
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

  vim.fn.delete(top, "rf")
end)
