-- End to end in real files on the demo repo: open uncommitted changes,
-- comment, `purr comments`, `purr resolve`, reopen and see the reply.
local cm = require("purr.comments")
local ov = require("purr.overlay")
local store = require("purr.store")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
assert(vim.system({ "git", "checkout", "-q", "feature/notebook-members" }, { cwd = dir }):wait().code == 0)
vim.fn.writefile({ "", "def audit(event):", "    return event" }, dir .. "/app/authz.py", "a")
vim.cmd("runtime plugin/purr.lua")

local function purr_cli(...)
  local r = vim.system({ root .. "/bin/purr", ... }, { cwd = dir, text = true }):wait()
  return r.code, r.stdout, r.stderr
end
local function virt(buf)
  local out = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
    for _, vl in ipairs(m[4].virt_lines or {}) do
      table.insert(out, table.concat(vim.tbl_map(function(c) return c[1] end, vl)))
    end
  end
  return table.concat(out, "\n")
end

describe("end to end in real files", function()
  local cwd = vim.fn.getcwd()
  it("open changes, comment, purr comments, purr resolve, reopen", function()
    vim.cmd("silent! tabonly")
    vim.o.columns, vim.o.lines = 200, 50
    vim.fn.chdir(dir)
    vim.cmd("Purr close")
    vim.cmd("Purr")
    assert.equal("changes", require("purr").session.target.key)
    assert.equal(dir .. "/app/authz.py", vim.api.nvim_buf_get_name(0))
    local n = vim.api.nvim_buf_line_count(0)
    vim.api.nvim_win_set_cursor(0, { n - 1, 0 })
    vim.cmd("Purr comment")
    vim.api.nvim_buf_set_lines(cm.writing.buf, 0, -1, false, { "audit() is never called." })
    cm.writing.save()
    assert.truthy(virt(0):find("audit() is never", 1, true), virt(0))
    local md = table.concat(vim.fn.readfile(store.dir(dir, "changes") .. "/comments.md"), "\n")
    assert.truthy(md:find("[c1] **note** `app/authz.py:" .. (n - 1) .. "`", 1, true), md)

    local code, out = purr_cli("comments")
    assert.equal(0, code)
    assert.truthy(out:find("audit() is never called.", 1, true), out)
    code, out = purr_cli("comments", "--json")
    assert.equal("c1", vim.json.decode(out)[1].id)
    code, out = purr_cli("resolve", "c1", "Called it from can_read.")
    assert.equal(0, code)
    assert.matches("^resolved c1", out)
    code, out = purr_cli("comments")
    assert.truthy(out:find("No open comments.", 1, true), out)

    vim.cmd("Purr close")
    assert.equal("", virt(0))
    vim.cmd("Purr")
    local c = require("purr").session.review.comments[1]
    assert.equal({ "resolved", "Called it from can_read." }, { c.status, c.reply })
    vim.cmd("e " .. dir .. "/app/authz.py")
    assert.truthy(virt(0):find("↳ Called it from can_read.", 1, true), virt(0))
    vim.cmd("Purr close")
    vim.fn.chdir(cwd)
    assert.truthy(ov.state == nil or not ov.state.on)
  end)
end)

vim.fn.delete(dir, "rf")
