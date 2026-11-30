-- Comments, headless on the demo branch target, plus the pure parts and `purr`.
local purr = require("purr")
local dv = require("purr.diffview")
local cm = require("purr.comments")
local store = require("purr.store")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

describe("pure", function()
  it("next ids, locations and wrapping", function()
    assert.equal("c1", cm.next_id({}))
    assert.equal("c4", cm.next_id({ { id = "c3" }, { id = "c1" } }))
    assert.equal("a.py:3-5", cm.location({ file = "a.py", line = 3, endLine = 5, side = "head" }))
    assert.equal("a.py:3 (base)", cm.location({ file = "a.py", line = 3, side = "base" }))
    assert.equal("a.py (file)", cm.location({ file = "a.py", fileLevel = true }))
    assert.equal({ "one two", "three", "", "four" }, cm.wrap("one two three\n\nfour", 8))
  end)

  it("boxes: open with a border, resolved as a dim line and the reply", function()
    local b = cm.box({ id = "c1", type = "issue", body = "Too long a line here", status = "open" }, 22)
    assert.equal(4, #b)
    local function text(l) return table.concat(vim.tbl_map(function(c) return c[1] end, l)) end
    assert.equal(" ╭─ you · issue ── c1 ╮", text(b[1]))
    assert.equal(" │ Too long a line    │", text(b[2]))
    assert.equal(" ╰────────────────────╯", text(b[4]))
    local r = cm.box({ id = "c2", type = "note", body = "x\ny", status = "resolved", reply = "done" }, 40)
    assert.equal({ " ✓ c2 · note · resolved  x", "   ↳ done" }, vim.tbl_map(text, r))
  end)

  it("collapsed boxes: one line, cut to the width; set_collapsed toggles", function()
    local function text(l) return table.concat(vim.tbl_map(function(c) return c[1] end, l)) end
    local c = { id = "c1", type = "issue", body = "Too long a line here\nsecond", status = "open" }
    assert.equal({ " ▸ c1 · issue  Too long a…" }, vim.tbl_map(text, cm.box(c, 26, true)))
    local f = { id = "f1", severity = "nit", title = "Rename it", body = "b" }
    assert.equal({ " ▸ AI f1 · nit  Rename it" }, vim.tbl_map(text, cm.finding_box(f, 40, "open", true)))
    local r = { id = "c2", type = "note", body = "x", status = "resolved", reply = "done" }
    assert.equal({ " ✓ c2 · note · resolved  x" }, vim.tbl_map(text, cm.box(r, 40, true)))
    local s = {}
    assert.equal(true, cm.set_collapsed(s, { c }, {}))
    assert.equal({ true, false }, { cm.is_collapsed(s, c), cm.is_collapsed(s, c, true) })
    assert.equal(true, cm.set_collapsed(s, { c }, { f }), "some expanded: collapse all")
    assert.equal(false, cm.set_collapsed(s, { c }, { f }), "all collapsed: expand")
    assert.equal({}, s.collapsed)
  end)

  it("section box: title and tier on the border, why and check inside; collapsed: one line", function()
    local function text(l) return table.concat(vim.tbl_map(function(c) return c[1] end, l)) end
    local sec = { id = "s1", n = 1, title = "Routes", tier = "read", tags = { "entry point" },
      why = { "The handlers call can_read before loading a notebook." }, check = "Is every route covered?" }
    assert.equal({
      " ╭─ § 1 · read · entry point ─────────────────────╮",
      " │ Routes                                         │",
      " │ • The handlers call can_read before loading a  │",
      " │   notebook.                                    │",
      " │ ? Is every route covered?                      │",
      " ╰────────────────────────────────────────────────╯",
    }, vim.tbl_map(text, cm.section_box(sec, 50)))
    assert.equal({ " ▸ § 1 · read  Routes" }, vim.tbl_map(text, cm.section_box(sec, 50, true)))
    local s = {}
    assert.equal(true, cm.set_collapsed(s, {}, {}, { sec }))
    assert.equal({ true, false }, { cm.is_collapsed(s, sec, "s"), cm.is_collapsed(s, sec) })
  end)
end)

local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
local feature = "feature/notebook-members"
local key = "branch-feature-notebook-members"
vim.cmd("runtime plugin/purr.lua")
local notify = purr.notify
local said = {}
purr.notify = function(m) table.insert(said, m) end

local function open()
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(dir)
  vim.cmd("Purr close")
  vim.cmd("Purr " .. feature)
  vim.cmd("Purr diff")
  vim.fn.chdir(cwd)
  return dv.state
end
local function lines() return vim.api.nvim_buf_get_lines(dv.state.buf, 0, -1, false) end
local function keys(k) vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "mx", false) end
local function line_of(text, from)
  for l = (from or 1), #lines() do
    if lines()[l] == text then return l end
  end
end
--- Type `body` into the open write float and save it.
local function type_and_save(body, cycles)
  assert.truthy(cm.writing, "write float open")
  vim.api.nvim_buf_set_lines(cm.writing.buf, 0, -1, false, vim.split(body, "\n"))
  for _ = 1, cycles or 0 do cm.writing.cycle() end
  cm.writing.save()
end
--- Virtual line texts in the diff buffer: { [buffer line] = { "text", ... } }.
local function virt()
  local out = {}
  local ns = vim.api.nvim_create_namespace("purr.comments")
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(dv.state.buf, ns, 0, -1, { details = true })) do
    out[m[2] + 1] = vim.tbl_map(function(l)
      return vim.trim(table.concat(vim.tbl_map(function(c) return c[1] end, l)))
    end, m[4].virt_lines)
  end
  return out
end
local function review() return store.read_review(dir, key) end
local function tree_line(name)
  for _, l in ipairs(vim.api.nvim_buf_get_lines(dv.state.tree.buf, 0, -1, false)) do
    if l:find(name, 1, true) then return l end
  end
end

describe("comments in the diff", function()
  local st = open()
  local auth = line_of("+from app import authz")
  local del = line_of("-    visible = [n for n in notebooks if legacy_acl.allowed(request.user, n)]",
    line_of("+    if not authz.can_read(request.user, notebook, repo):"))

  it("c on a line opens the float with the type picker and saves an issue", function()
    vim.api.nvim_win_set_cursor(0, { auth, 0 })
    keys("c")
    local cfg = vim.api.nvim_win_get_config(cm.writing.win)
    local title = table.concat(vim.tbl_map(function(c) return c[1] end, cfg.title))
    assert.equal(" issue · suggestion · question · [note] · praise ", title)
    vim.cmd("stopinsert")
    type_and_save("Is authz imported\nanywhere else?", 2) -- note → praise → issue
    local c = review().comments[1]
    assert.equal({ "c1", "app/handlers/notebooks.py", 3, "head", "issue", "Is authz imported\nanywhere else?", "open" },
      { c.id, c.file, c.line, c.side, c.type, c.body, c.status })
    assert.equal(dv.state.buf, vim.api.nvim_get_current_buf())
  end)

  it("a visual range, a file and a base-side comment", function()
    local a = line_of("+    if not authz.can_read(request.user, notebook, repo):")
    vim.api.nvim_win_set_cursor(0, { a, 0 })
    keys("Vj")
    keys("c")
    type_and_save("Forbidden leaks that the notebook exists.", 0)
    vim.api.nvim_win_set_cursor(0, { del, 0 })
    keys("c")
    type_and_save("Search no longer filters at all?", 3) -- note → praise → issue → suggestion
    vim.api.nvim_win_set_cursor(0, { line_of("+from app import authz") + 3, 0 })
    keys("C")
    type_and_save("Nice cleanup.", 1)
    local cs = review().comments
    assert.equal({ 21, 22, "head" }, { cs[2].line, cs[2].endLine, cs[2].side })
    assert.equal({ 27, "base", "suggestion" }, { cs[3].line, cs[3].side, cs[3].type })
    assert.equal({ true, "praise", "app/handlers/notebooks.py" }, { cs[4].fileLevel, cs[4].type, cs[4].file })
  end)

  it("boxes under the anchored lines and counts in the tree", function()
    local v = virt()
    assert.equal("╭─ you · issue ─", v[auth][1]:sub(1, #"╭─ you · issue ─"))
    assert.equal("│ Is authz imported", v[auth][2]:sub(1, #"│ Is authz imported"))
    assert.truthy(v[line_of("+        raise Forbidden(\"notebook\")")], "range box under its last line")
    assert.truthy(v[del])
    assert.truthy(v[st.model.files[3].start], "file comment under the header")
    assert.equal("      M notebooks.py 4", tree_line("notebooks.py"))
  end)

  it("x collapses the boxes on the line, X all of them, again expands", function()
    vim.api.nvim_win_set_cursor(0, { auth, 0 })
    keys("x")
    assert.equal({ "▸ c1 · issue  Is authz imported" }, virt()[auth])
    assert.truthy(#virt()[del] > 1, "other boxes stay open")
    keys("X")
    assert.equal(1, #virt()[del])
    keys("X")
    assert.truthy(#virt()[auth] > 1 and #virt()[del] > 1)
    keys("x")
    keys("x")
    assert.truthy(#virt()[auth] > 1)
  end)

  it("]n / [n move between comment lines", function()
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    keys("]n")
    assert.equal(st.model.files[3].start, vim.api.nvim_win_get_cursor(0)[1])
    keys("]n")
    assert.equal(auth, vim.api.nvim_win_get_cursor(0)[1])
    keys("]n[n")
    assert.equal(auth, vim.api.nvim_win_get_cursor(0)[1])
  end)

  it("<CR> lists them; e edits, x resolves, d deletes", function()
    vim.api.nvim_win_set_cursor(0, { auth, 0 })
    keys("<CR>")
    assert.equal("c1 · issue · open · app/handlers/notebooks.py:3", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
    keys("e")
    assert.equal("Is authz imported", vim.api.nvim_buf_get_lines(cm.writing.buf, 0, 1, false)[1])
    type_and_save("Is authz imported anywhere else?")
    assert.equal("Is authz imported anywhere else?", review().comments[1].body)
    keys("<CR>x")
    assert.equal("resolved", review().comments[1].status)
    assert.equal(1, #virt()[auth])
    assert.matches("^✓ c1 · issue · resolved  Is authz im", virt()[auth][1])
    assert.equal("      M notebooks.py 3", tree_line("notebooks.py"))
    keys("<CR>x")
    assert.equal("open", review().comments[1].status)
    vim.api.nvim_win_set_cursor(0, { del, 0 })
    keys("<CR>d")
    assert.equal(3, #review().comments)
    assert.equal(nil, virt()[del])
  end)

  it("comments.md matches the golden file; y copies it", function()
    local md = vim.fn.readfile(store.dir(dir, key) .. "/comments.md")
    if os.getenv("PURR_GOLDEN") then vim.fn.writefile(md, root .. "/tests/golden/comments.md") end
    assert.equal(vim.fn.readfile(root .. "/tests/golden/comments.md"), md)
    local text = cm.copy()
    assert.equal(table.concat(md, "\n") .. "\n", vim.fn.getreg('"'))
    assert.equal(text, vim.fn.getreg('"'))
  end)

  it("the overview lists the open comments; :Purr comments fills the quickfix list", function()
    require("purr.overview").show(st)
    local ov = vim.api.nvim_buf_get_lines(st.overview.buf, 0, -1, false)
    assert.contains(ov, "YOUR COMMENTS (3 open)")
    assert.contains(ov, "  issue       app/handlers/notebooks.py:3  Is authz imported anywhere else?")
    local l = vim.fn.index(ov, "  praise      app/handlers/notebooks.py (file)  Nice cleanup.") + 1
    vim.api.nvim_win_set_cursor(0, { l, 0 })
    keys("<CR>")
    assert.equal({ dv.state.buf, st.model.files[3].start }, { vim.api.nvim_get_current_buf(), vim.api.nvim_win_get_cursor(0)[1] })
    vim.cmd("Purr comments")
    local qf = vim.fn.getqflist()
    assert.equal(3, #qf)
    assert.equal(auth, qf[1].lnum)
    vim.cmd("cclose")
  end)

  it("reopen keeps them; purr resolve from the shell shows the reply", function()
    dv.close()
    open()
    assert.truthy(virt()[auth])
    local res = vim.system({ root .. "/bin/purr", "resolve", "c2", "Now", "404s", "--target", feature }, { cwd = dir, text = true }):wait()
    assert.equal(0, res.code, res.stderr)
    assert.equal("resolved c2 (app/handlers/notebooks.py:21-22)\n", res.stdout)
    local out = vim.system({ root .. "/bin/purr", "comments", "--json" }, { cwd = dir, text = true }):wait()
    assert.equal({ "c1", "c4" }, vim.tbl_map(function(c) return c.id end, vim.json.decode(out.stdout)))
    keys("R")
    local v = virt()[line_of("+        raise Forbidden(\"notebook\")")]
    assert.matches("^✓ c2 · note · resolved  Forbidden", v[1])
    assert.equal("↳ Now 404s", v[2])
    local md = vim.fn.readfile(store.dir(dir, key) .. "/comments.md")
    assert.falsy(table.concat(md, "\n"):find("c2"))
  end)

  it("the tab label reads purr: <key>", function()
    assert.equal("purr: " .. key, vim.fn.bufname(dv.state.buf))
    dv.close()
  end)
end)

vim.fn.delete(dir, "rf")
purr.notify = notify
