-- The demo repo builds reproducibly.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local function sh(cmd, cwd)
  local res = vim.system(cmd, { cwd = cwd, text = true }):wait()
  assert(res.code == 0, table.concat(cmd, " ") .. ": " .. (res.stderr or ""))
  return res.stdout
end

describe("make-demo-repo.sh", function()
  local dir, dir2 = vim.fn.tempname(), vim.fn.tempname()
  sh({ root .. "/fixtures/make-demo-repo.sh", dir })
  local head = "feature/notebook-members"

  it("has stable commit ids", function()
    sh({ root .. "/fixtures/make-demo-repo.sh", dir2 })
    assert.equal(sh({ "git", "rev-parse", head }, dir2), sh({ "git", "rev-parse", head }, dir))
  end)

  it("changes eight files, including an added, a deleted, a renamed and a generated one", function()
    local files = vim.split(vim.trim(sh({ "git", "diff", "-M", "--name-status", "main", head }, dir)), "\n")
    assert.equal(8, #files)
    assert.contains(files, "A\tapp/authz.py")
    assert.contains(files, "D\tapp/legacy_acl.py")
    assert.contains(files, "M\tapp/generated/api_types.py")
    assert.contains(files, "R081\tdocs/api.md\tdocs/notebooks.md")
    assert.equal("app/generated/api_types.py: linguist-generated: set",
      vim.trim(sh({ "git", "check-attr", "linguist-generated", "app/generated/api_types.py" }, dir)))
  end)

  it("refuses a non-empty directory", function()
    local res = vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait()
    assert.equal(1, res.code)
  end)

  vim.fn.delete(dir, "rf")
  vim.fn.delete(dir2, "rf")
end)
