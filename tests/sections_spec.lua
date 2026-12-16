-- Guide sections: validation, mapping to diff hunks, guide order in the
-- diff tab (headless on the demo repo with fixtures/demo-guide.json).
local guide = require("purr.guide")
local model = require("purr.model")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local demo = vim.json.decode(table.concat(vim.fn.readfile(root .. "/fixtures/demo-guide.json"), "\n"))

-- a.py: two hunks (head 10-12, 30-31); gone.py deleted; new.py added (not covered).
local files = {
  { path = "a.py", old_path = "a.py", status = "modified", hunks = {
    { base = { start = 10, count = 2 }, head = { start = 10, count = 3 }, lines = { " x", "-y", "+z", "+w" } },
    { base = { start = 29, count = 2 }, head = { start = 30, count = 2 }, lines = { " p", "-q", "+r" } } } },
  { path = "gone.py", old_path = "gone.py", status = "deleted",
    hunks = { { base = { start = 1, count = 4 }, head = { start = 0, count = 0 }, lines = { "-a" } } } },
  { path = "new.py", old_path = "new.py", status = "added",
    hunks = { { base = { start = 0, count = 0 }, head = { start = 1, count = 5 }, lines = { "+n" } } } },
}
local lens = { head = { ["a.py"] = 40, ["new.py"] = 5 }, base = { ["a.py"] = 39, ["gone.py"] = 4 } }
local ctx = { target = { kind = "branch", branch = "x" }, files = files,
  line_count = function(p, side) return lens[side][p] end }
local function sec(extra)
  return vim.tbl_extend("force", { id = "s1", title = "t", tier = "read",
    hunks = { { file = "a.py", start = 10, ["end"] = 12 } } }, extra or {})
end
local function g0(sections, extra)
  return vim.tbl_extend("force", { version = 2, target = { kind = "branch", branch = "x" }, summary = "s",
    sections = sections }, extra or {})
end
local function errs(g) return guide.check(g, ctx).errors end

describe("section validation", function()
  it("accepts good sections", function()
    assert.equal({ errors = {}, warnings = {} }, guide.check(g0({ sec(), sec({ id = "s2", hunks = {
      { file = "gone.py", start = 1, ["end"] = 4, side = "base" } } }) }), ctx))
  end)
  it("checks shape, ids, ranges and references", function()
    assert.equal({ "sections[0].tier: required" }, errs(g0({ (function() local x = sec(); x.tier = nil; return x end)() })))
    assert.equal({ "sections[0].hunks: must not be empty" }, errs(g0({ sec({ hunks = {} }) })))
    assert.equal({ 'sections[1].id: duplicate id "s1" (also sections[0])' }, errs(g0({ sec(), sec() })))
    assert.equal({ 'sections[0].id: "other" is reserved for Other changes' }, errs(g0({ sec({ id = "other" }) })))
    assert.equal({ "sections[0].hunks[0].end: 9 is before start 10" },
      errs(g0({ sec({ hunks = { { file = "a.py", start = 10, ["end"] = 9 } } }) })))
    assert.equal({ 'findings[0].section: no section with id "s9"' }, errs(g0({ sec() }, { findings = {
      { id = "F1", severity = "nit", title = "t", body = "b", file = "a.py", line = 11, section = "s9" } } })))
    assert.equal({ "sections[1].n: 1 is also used by sections[0]" },
      guide.validate(g0({ sec({ n = 1 }), sec({ id = "s2", n = 1 }) })).warnings)
  end)
  it("checks section hunks against the diff", function()
    local function one(h) return errs(g0({ sec({ hunks = { h } }) })) end
    assert.equal({ "sections[0].hunks[0].file: nope.py is not in the diff" }, one({ file = "nope.py", start = 1, ["end"] = 2 }))
    assert.equal({ 'sections[0].hunks[0].side: gone.py is deleted; use side "base"' }, one({ file = "gone.py", start = 1, ["end"] = 2 }))
    assert.equal({ "sections[0].hunks[0].end: line 50 is past the end of a.py (40 lines, head side)" },
      one({ file = "a.py", start = 1, ["end"] = 50 }))
    assert.equal({ "sections[0].hunks[0]: a.py:20-25 (head side) misses every diff hunk of the file" },
      one({ file = "a.py", start = 20, ["end"] = 25 }))
  end)
end)

describe("guide.sections", function()
  it("maps section hunks to diff hunks, shares a hunk, and collects Other changes", function()
    local g = g0({
      sec({ id = "s1", tier = "skim", hunks = { { file = "a.py", start = 11, ["end"] = 31 } } }),
      sec({ id = "s2", hunks = { { file = "gone.py", start = 2, ["end"] = 2, side = "base" }, { file = "a.py", start = 30, ["end"] = 30 } } }),
    })
    local s = guide.sections(g, files)
    assert.equal({ "s2", "s1", "other" }, vim.tbl_map(function(x) return x.id end, s))
    assert.equal({ { file = 2, hunks = { 1 } }, { file = 1, hunks = { 2 } } }, s[1].parts)
    assert.equal({ { file = 1, hunks = { 1, 2 } } }, s[2].parts)
    assert.equal({ { file = 3, hunks = { 1 } } }, s[3].parts)
    assert.equal("Other changes", s[3].title)
    assert.equal({ { section = 1, file = 2, hunk = 1 }, { section = 1, file = 1, hunk = 2 }, { section = 2, file = 1, hunk = 1 },
      { section = 2, file = 1, hunk = 2 }, { section = 3, file = 3, hunk = 1 } }, guide.steps(s))
    assert.equal(nil, guide.sections(g0(nil), files))
  end)
  it("rolls section viewed marks up to files", function()
    local s = guide.sections(g0({ sec({ id = "s1", hunks = { { file = "a.py", start = 10, ["end"] = 10 } } }),
      sec({ id = "s2", hunks = { { file = "a.py", start = 30, ["end"] = 30 } } }) }), files)
    local r = {}
    model.mark_section(r, s, files, 1, true)
    assert.equal(nil, r.viewed["a.py"])
    model.mark_section(r, s, files, 2, true)
    assert.equal(model.hash(files[1]), r.viewed["a.py"])
    model.mark_section(r, s, files, 1, false)
    assert.equal(nil, r.viewed["a.py"])
    assert.equal(nil, r.sections.s1)
  end)
end)

-- Headless on the demo repo ----------------------------------------------------------

local purr = require("purr")
local store = require("purr.store")
local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
assert(vim.system({ "git", "checkout", "-q", "feature/notebook-members" }, { cwd = dir }):wait().code == 0)
vim.cmd("runtime plugin/purr.lua")
local key = "branch-feature-notebook-members"
vim.fn.mkdir(store.dir(dir, key), "p")
vim.fn.writefile(vim.fn.readfile(root .. "/fixtures/demo-guide.json"), store.dir(dir, key) .. "/guide.json")

local function lines(b) return vim.api.nvim_buf_get_lines(b, 0, -1, false) end
describe("guide order in real files", function()
  local ov = require("purr.overlay")
  local function name() return vim.api.nvim_buf_get_name(0) end
  local function section_virt()
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, ov.section_ns, 0, -1, { details = true })) do
      for _, vl in ipairs(m[4].virt_lines or {}) do
        table.insert(out, vim.trim(table.concat(vim.tbl_map(function(c) return c[1] end, vl))))
      end
    end
    return out
  end
  it("]] / [[ step through the section hunks' changes with the section box above", function()
    vim.fn.writefile({ vim.json.encode({ viewed = vim.empty_dict(), comments = {} }) }, store.dir(dir, key) .. "/review.json")
    vim.cmd("silent! tabonly")
    vim.fn.chdir(dir)
    vim.cmd("Purr close")
    vim.cmd("Purr")
    assert.equal(dir .. "/app/handlers/notebooks.py", name())
    assert.matches("^purr §1 1/10 · app/handlers/notebooks.py", ov.last_echo)
    assert.matches("^▎ § 1 · read · entry point", section_virt()[1])
    assert.matches("^▎ Routes: the read handlers call", section_virt()[2])
    -- the collapse key folds the box when the cursor is on the hunk's first line
    vim.cmd("Purr collapse")
    assert.equal(1, #section_virt())
    assert.matches("^▎ ▸ § 1 · read  Routes: the read handlers", section_virt()[1])
    vim.cmd("Purr collapse")
    assert.truthy(#section_virt() > 1, "expanded again")
    -- ]] (:Purr next) stops at each change in the section's hunk, then moves on
    local function line() return vim.api.nvim_win_get_cursor(0)[1] end
    local seen = { line() }
    for _ = 1, 5 do
      ov.key_actions.next_hunk()
      table.insert(seen, line())
    end
    assert.equal({ 3, 5, 12, 19, 21, 29 }, seen)
    assert.matches("^purr §1 1/10", ov.last_echo)
    vim.cmd("Purr next")
    assert.equal({ dir .. "/migrations/0007_notebook_members.sql", 1 }, { name(), line() })
    assert.matches("^purr §4 2/10", ov.last_echo)
    vim.cmd("Purr next")
    assert.equal(dir .. "/app/authz.py", name())
    vim.cmd("Purr next") -- the shared handlers hunk again, in section 2, at its first change
    assert.equal({ dir .. "/app/handlers/notebooks.py", 3 }, { name(), line() })
    assert.matches("^purr §2 4/10", ov.last_echo)
    assert.matches("^▎ Policy: authz%.can_read", section_virt()[2])
    vim.cmd("Purr prev")
    assert.equal(dir .. "/app/authz.py", name())
    for _ = 1, 7 do vim.cmd("Purr next") end -- through section 2's hunk into section 3
    assert.equal({ dir .. "/app/repo/notebooks.py", 23 }, { name(), line() })
    -- [[ back into a section hunk lands on its last change
    ov.key_actions.prev_hunk()
    assert.equal({ dir .. "/app/handlers/notebooks.py", 29 }, { name(), line() })
    assert.matches("^purr §2 4/10", ov.last_echo)
    -- back to section 2's hunk at its first change, where the next tests expect it
    for _ = 1, 5 do ov.key_actions.prev_hunk() end
    assert.equal({ dir .. "/app/handlers/notebooks.py", 3 }, { name(), line() })
  end)
  it(":Purr viewed marks the section and moves on to the next unviewed one", function()
    vim.cmd("Purr viewed") -- section 2 (authz + handlers)
    local r = store.read_review(dir, key)
    assert.truthy(r.sections.s2)
    assert.truthy(r.viewed["app/authz.py"], vim.inspect(r))
    assert.equal(nil, r.viewed["app/handlers/notebooks.py"]) -- section 1 is not viewed yet
    assert.equal(dir .. "/app/repo/notebooks.py", name())
  end)
  it("rolls up to a file once every section covering it is viewed, and keeps it across a reopen", function()
    ov.open_section(1)
    vim.cmd("Purr viewed") -- section 1: the handlers' other section
    local r = store.read_review(dir, key)
    assert.truthy(r.sections.s1)
    assert.truthy(r.viewed["app/handlers/notebooks.py"])
    vim.cmd("Purr close")
    vim.cmd("Purr")
    local t = lines(require("purr.panel").state.pst.tree.buf)
    assert.matches("^▸ 1%. Routes", t[7]) -- the current section: ▸ stands in for its ✓ (T8)
    assert.contains(t, "  6. Generated API types · trust")
    assert.contains(t, "  Other changes")
    assert.contains(t, "    A test_notebooks_authz.py tests")
    assert.matches("^2 of %d+ sections viewed$", t[2])
    -- unmarking a section unmarks its files
    ov.open_section(1)
    vim.cmd("Purr viewed")
    assert.equal(nil, store.read_review(dir, key).viewed["app/handlers/notebooks.py"])
    vim.cmd("Purr close")
  end)
end)

describe("the Purr panel with guide sections", function()
  local ov, panel = require("purr.overlay"), require("purr.panel")
  local function name() return vim.api.nvim_buf_get_name(0) end
  local function current(buf)
    local out = {}
    local ns = vim.api.nvim_get_namespaces()["purr.panel"]
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      table.insert(out, vim.api.nvim_buf_get_lines(buf, m[2], m[2] + 1, false)[1])
    end
    return out
  end
  it("files lists the sections, marks viewed and current; <CR> opens a section's first hunk", function()
    vim.fn.writefile({ vim.json.encode({ viewed = vim.empty_dict(), comments = {}, sections = vim.empty_dict() }) }, store.dir(dir, key) .. "/review.json")
    vim.cmd("silent! tabonly")
    vim.fn.chdir(dir)
    vim.cmd("Purr close")
    vim.cmd("Purr")
    local pst = panel.state.pst
    local buf = pst.tree.buf
    local ls = lines(buf)
    assert.equal("To read", ls[6])
    assert.equal("▸ 1. Routes: the read handlers call can_read", ls[7])
    assert.truthy(vim.tbl_contains(ls, "Skim or trust"), vim.inspect(ls))
    assert.equal({ "▸ 1. Routes: the read handlers call can_read", "    M notebooks.py ●2 app/handlers" }, current(buf))
    vim.cmd("Purr viewed") -- section 1 viewed, on to section 2
    ls = lines(buf)
    assert.equal("✓ 1. Routes: the read handlers call can_read", ls[7])
    local l2 = pst.tree.layout.section_line[2]
    assert.matches("^▸ 4%. Data", ls[l2])
    assert.matches("^▸ 4%. Data", current(buf)[1])
    -- <CR> on section 3 in the panel opens its first hunk in the code window
    local code = vim.api.nvim_get_current_win()
    vim.api.nvim_set_current_win(panel.win())
    vim.api.nvim_win_set_cursor(0, { pst.tree.layout.section_line[3], 0 })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    assert.equal(code, vim.api.nvim_get_current_win())
    local p = ov.current_step()
    assert.equal(3, p.section)
    local f = purr.session.files[p.file]
    assert.equal(dir .. "/" .. f.path, name())
    assert.equal(ov.hunk_line(f, p.hunk), vim.api.nvim_win_get_cursor(0)[1])
    assert.matches("^▸ 2%. Policy", current(buf)[1])
  end)
  it("overview <CR> on a section line opens its first hunk", function()
    require("purr.overview").open()
    local pst = panel.state.pst
    local l
    for i, j in pairs(pst.overview.content.jumps) do if j.section == 1 then l = i end end
    assert.truthy(l)
    vim.api.nvim_win_set_cursor(0, { l, 0 })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    assert.falsy(require("purr.overview").is_open(), "the float closed")
    assert.equal(1, ov.current_step().section)
    assert.equal(dir .. "/app/handlers/notebooks.py", name())
    vim.cmd("Purr close")
  end)
end)

vim.fn.delete(dir, "rf")
