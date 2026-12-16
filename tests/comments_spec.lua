-- Comments, headless in the real files of the demo branch target, plus the pure parts and `purr`.
local purr = require("purr")
local ov = require("purr.overlay")
local panel = require("purr.panel")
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

  it("file_list: the file's comments and findings in line order, rows to jump to", function()
    local review = { dismissed = { F2 = true }, comments = {
      { id = "c1", file = "a.py", line = 9, endLine = 11, type = "issue", body = "Leaks", status = "open" },
      { id = "c2", file = "a.py", fileLevel = true, type = "note", body = "Overall fine", status = "open" },
      { id = "c3", file = "b.py", line = 1, type = "note", body = "elsewhere", status = "open" },
      { id = "c4", file = "a.py", line = 3, side = "base", type = "question", body = "Why?", status = "resolved", reply = "gone" },
      { id = "c5", file = "a.py", line = 20, type = "issue", body = "from F3", status = "open", finding = "F3" },
    } }
    local findings = {
      { id = "F1", file = "a.py", line = 5, severity = "required", title = "No auth", body = "Check it" },
      { id = "F2", file = "a.py", line = 30, severity = "nit", title = "Name", body = "Rename" },
      { id = "F3", file = "a.py", line = 20, severity = "optional", title = "Promoted", body = "x" },
    }
    local o = cm.file_list(review, findings, "a.py", 40)
    assert.equal({
      "note  file  c2", "  Overall fine", "",
      "question  L3 base  c4  resolved", "  Why?", "  ↳ gone", "",
      "required  L5  F1  AI", "  No auth", "  Check it", "",
      "issue  L9-11  c1", "  Leaks", "",
      "issue  L20  c5", "  from F3", "",
      "nit  L30  F2  dismissed", "  Name", "  Rename",
    }, o.lines)
    assert.equal(4, o.open)
    assert.equal({ line = 11, side = "head", id = "c1", finding = false }, o.rows[13])
    assert.equal({ line = 3, side = "base", id = "c4", finding = false }, o.rows[6])
    assert.equal({ side = "head", id = "c2", finding = false }, o.rows[1])
    assert.falsy(o.rows[3])
    assert.equal({}, cm.file_list(review, findings, "c.py", 40).lines)
  end)

  it("boxes: open with a bar, resolved as a dim line and the reply", function()
    local b = cm.box({ id = "c1", type = "issue", body = "Too long a line here", status = "open" }, 22)
    assert.equal(3, #b)
    local function text(l) return table.concat(vim.tbl_map(function(c) return c[1] end, l)) end
    assert.equal(" ▎ you · issue     c1 ", text(b[1]))
    assert.equal(" ▎ Too long a line    ", text(b[2]))
    assert.equal(" ▎ here               ", text(b[3]))
    -- the bar follows the type, the rest sits on the type's background
    assert.equal("PurrCommentType_issue", b[2][2][2])
    assert.equal({ "PurrCommentBody", "PurrCommentBg_issue" }, b[2][3][2])
    assert.equal("PurrCommentBg_issue", b[1][4][2])
    local r = cm.box({ id = "c2", type = "note", body = "x\ny", status = "resolved", reply = "done" }, 40)
    assert.equal({ " ✓ c2 · note · resolved  x", "   ↳ done" }, vim.tbl_map(text, r))
  end)

  it("the bar group follows severity for findings, type for comments and the section's own", function()
    local function bar(l) return l[2][2] end
    for _, sev in ipairs({ "required", "optional", "nit" }) do
      local b = cm.finding_box({ id = "f1", severity = sev, title = "t", body = "b" }, 40, "open")
      assert.equal("PurrFinding_" .. sev, bar(b[1]))
      assert.equal({ "PurrFinding_" .. sev, "PurrFindingBg_" .. sev }, b[1][3][2])
      assert.equal("PurrFindingBg_" .. sev, b[2][3][2][2])
      assert.equal("PurrFinding_" .. sev, bar(cm.finding_box({ id = "f1", severity = sev, title = "t" }, 40, "open", true)[1]))
    end
    for _, ty in ipairs(cm.types) do
      assert.equal("PurrCommentType_" .. ty, bar(cm.box({ id = "c1", type = ty, body = "x", status = "open" }, 30)[1]))
    end
    assert.equal("PurrSectionBorder", bar(cm.section_box({ id = "s1", title = "t", tier = "read" }, 40)[1]))
    assert.equal({ "PurrSectionTitle", "PurrSectionBg" }, cm.section_box({ id = "s1", title = "t", tier = "read" }, 40)[1][3][2])
  end)

  it("collapsed boxes: one line, cut to the width; set_collapsed toggles", function()
    local function text(l) return table.concat(vim.tbl_map(function(c) return c[1] end, l)) end
    local c = { id = "c1", type = "issue", body = "Too long a line here\nsecond", status = "open" }
    assert.equal({ " ▎ ▸ c1 · issue  Too long…" }, vim.tbl_map(text, cm.box(c, 26, true)))
    local f = { id = "f1", severity = "nit", title = "Rename it", body = "b" }
    assert.equal({ " ▎ ▸ AI f1 · nit  Rename it" }, vim.tbl_map(text, cm.finding_box(f, 40, "open", true)))
    local r = { id = "c2", type = "note", body = "x", status = "resolved", reply = "done" }
    assert.equal({ " ✓ c2 · note · resolved  x" }, vim.tbl_map(text, cm.box(r, 40, true)))
    local s = {}
    assert.equal(true, cm.set_collapsed(s, { c }, {}))
    assert.equal({ true, false }, { cm.is_collapsed(s, c), cm.is_collapsed(s, c, true) })
    assert.equal(true, cm.set_collapsed(s, { c }, { f }), "some expanded: collapse all")
    assert.equal(false, cm.set_collapsed(s, { c }, { f }), "all collapsed: expand")
    assert.equal({}, s.collapsed)
  end)

  it("section box: title and tier on the head row, why and check inside; collapsed: one line", function()
    local function text(l) return table.concat(vim.tbl_map(function(c) return c[1] end, l)) end
    local sec = { id = "s1", n = 1, title = "Routes", tier = "read", tags = { "entry point" },
      why = { "The handlers call can_read before loading a notebook." }, check = "Is every route covered?" }
    assert.equal({
      " ▎ § 1 · read · entry point                       ",
      " ▎ Routes                                         ",
      " ▎ • The handlers call can_read before loading a  ",
      " ▎   notebook.                                    ",
      " ▎ ? Is every route covered?                      ",
    }, vim.tbl_map(text, cm.section_box(sec, 50)))
    assert.equal({ " ▎ ▸ § 1 · read  Routes" }, vim.tbl_map(text, cm.section_box(sec, 50, true)))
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
local path = "app/handlers/notebooks.py"
vim.cmd("runtime plugin/purr.lua")
-- the branch is not checked out: review it in read-only buffers, not a worktree
purr.config.worktree = false
local notify = purr.notify
local said = {}
purr.notify = function(m) table.insert(said, m) end

--- Open the review and the handler file (a `git show` buffer: the branch is not checked out).
local function open()
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(dir)
  vim.cmd("Purr close")
  vim.cmd("silent! only")
  vim.cmd("enew")
  vim.cmd("Purr " .. feature)
  vim.fn.chdir(cwd)
  for i, f in ipairs(purr.session.files) do
    if f.path == path then ov.open_file(i, 1, true) end
  end
  assert.equal(path, vim.b.purr_file)
end
local function keys(k) vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "mx", false) end
local function at(l) vim.api.nvim_win_set_cursor(0, { l, 0 }) end
--- Type `body` into the open write float and save it.
local function type_and_save(body, cycles)
  assert.truthy(cm.writing, "write float open")
  vim.api.nvim_buf_set_lines(cm.writing.buf, 0, -1, false, vim.split(body, "\n"))
  for _ = 1, cycles or 0 do cm.writing.cycle() end
  cm.writing.save()
end
--- Virtual line texts of the boxes: { [buffer line] = { "text", ... } } (removed lines left out).
local function virt()
  local out = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, ov.ns, 0, -1, { details = true })) do
    for _, l in ipairs(m[4].virt_lines or {}) do
      local text = vim.trim(table.concat(vim.tbl_map(function(c) return c[1] end, l)))
      if l[1][2] ~= "PurrRemoved" then
        out[m[2] + 1] = out[m[2] + 1] or {}
        table.insert(out[m[2] + 1], text)
      end
    end
  end
  return out
end
local function review() return store.read_review(dir, key) end
local function tree_line(name)
  for _, l in ipairs(vim.api.nvim_buf_get_lines(panel.state.pst.tree.buf, 0, -1, false)) do
    if l:find(name, 1, true) then return l end
  end
end

describe("comments in real files", function()
  open()
  local auth, range, del = 3, 22, 29 -- `from app import authz`, `raise Forbidden`, under the removed `visible =`
  local select = vim.ui.select
  -- a removed line sits at `auth` and `del`: the head line, unless a test picks the removed one
  local pick = 1
  vim.ui.select = function(items, _, cb) cb(items[pick], pick) end

  it(":Purr comment opens the float with the type picker and saves an issue", function()
    at(auth)
    vim.cmd("Purr comment")
    local cfg = vim.api.nvim_win_get_config(cm.writing.win)
    local title = table.concat(vim.tbl_map(function(c) return c[1] end, cfg.title))
    assert.equal(" issue · suggestion · question · [note] · praise ", title)
    vim.cmd("stopinsert")
    type_and_save("Is authz imported\nanywhere else?", 2) -- note → praise → issue
    local c = review().comments[1]
    assert.equal({ "c1", path, 3, "head", "issue", "Is authz imported\nanywhere else?", "open" },
      { c.id, c.file, c.line, c.side, c.type, c.body, c.status })
    assert.equal(path, vim.b.purr_file)
  end)

  it("a range, a removed line (base side) and the file", function()
    vim.cmd("21,22Purr comment")
    type_and_save("Forbidden leaks that the notebook exists.", 0)
    pick = 2 -- the removed line, not the head one
    at(del)
    vim.cmd("Purr comment")
    pick = 1
    type_and_save("Search no longer filters at all?", 3) -- note → praise → issue → suggestion
    vim.cmd("Purr comment!")
    type_and_save("Nice cleanup.", 1)
    local cs = review().comments
    assert.equal({ 21, 22, "head" }, { cs[2].line, cs[2].endLine, cs[2].side })
    assert.equal({ 27, "base", "suggestion" }, { cs[3].line, cs[3].side, cs[3].type })
    assert.equal({ true, "praise", path }, { cs[4].fileLevel, cs[4].type, cs[4].file })
  end)

  it("boxes under the anchored lines and counts in the panel", function()
    local v = virt()
    assert.equal("▎ you · issue", v[auth][1]:sub(1, #"▎ you · issue"))
    assert.equal("▎ Is authz imported", v[auth][2]:sub(1, #"▎ Is authz imported"))
    assert.truthy(v[range], "range box under its last line")
    assert.truthy(v[del], "base box in the removed block")
    assert.truthy(v[1], "file box above the first line")
    assert.equal("    ▸ M notebooks.py ●4", tree_line("notebooks.py"))
  end)

  it(":Purr collapse folds the boxes on the line, ! all of them, again expands", function()
    at(auth)
    vim.cmd("Purr collapse")
    assert.equal(1, #virt()[auth])
    assert.matches("^▎ ▸ c1 · issue  Is authz", virt()[auth][1])
    assert.truthy(#virt()[range] > 1, "other boxes stay open")
    vim.cmd("Purr collapse!")
    assert.equal(1, #virt()[range])
    vim.cmd("Purr collapse!")
    assert.truthy(#virt()[auth] > 1 and #virt()[range] > 1)
  end)

  it("]n / [n move between the lines with boxes", function()
    at(2)
    keys("]n")
    assert.equal(auth, vim.api.nvim_win_get_cursor(0)[1])
    keys("]n")
    assert.equal(range, vim.api.nvim_win_get_cursor(0)[1])
    keys("]n[n")
    assert.equal(range, vim.api.nvim_win_get_cursor(0)[1])
  end)

  it("<CR> lists them; e edits, x resolves, d deletes", function()
    at(auth)
    keys("<CR>")
    assert.equal("c1 · issue · open · app/handlers/notebooks.py:3", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
    keys("e")
    assert.equal("Is authz imported", vim.api.nvim_buf_get_lines(cm.writing.buf, 0, 1, false)[1])
    type_and_save("Is authz imported anywhere else?")
    assert.equal("Is authz imported anywhere else?", review().comments[1].body)
    keys("<CR>x")
    assert.equal("resolved", review().comments[1].status)
    assert.equal(1, #virt()[auth])
    assert.matches("^✓ c1 · issue · resolved", virt()[auth][1])
    assert.equal("    ▸ M notebooks.py ●3", tree_line("notebooks.py"))
    keys("<CR>x")
    assert.equal("open", review().comments[1].status)
    at(del)
    keys("<CR>d")
    assert.equal(3, #review().comments)
    assert.equal(nil, virt()[del])
  end)

  it("comments.md matches the golden file", function()
    local md = vim.fn.readfile(store.dir(dir, key) .. "/comments.md")
    if os.getenv("PURR_GOLDEN") then vim.fn.writefile(md, root .. "/tests/golden/comments.md") end
    assert.equal(vim.fn.readfile(root .. "/tests/golden/comments.md"), md)
  end)

  it("the panel's comments view lists the file's comments; <CR> goes to one", function()
    vim.cmd("Purr panel comments")
    local w = panel.win()
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false)
    assert.equal({ path, "3 open", "" }, vim.list_slice(lines, 1, 3))
    local l = vim.fn.index(lines, "issue  L3  c1") + 1
    assert.truthy(l > 0, vim.inspect(lines))
    assert.matches("^  Is authz imported", lines[l + 1])
    vim.api.nvim_set_current_win(w)
    vim.api.nvim_win_set_cursor(w, { l + 1, 0 })
    keys("<CR>")
    assert.equal({ path, auth }, { vim.b.purr_file, vim.api.nvim_win_get_cursor(0)[1] })
    assert.falsy(panel.is_panel(vim.api.nvim_get_current_win()))
    vim.cmd("Purr panel files")
  end)

  it("the overview lists the open comments; :Purr comments fills the quickfix list", function()
    vim.cmd("Purr overview")
    local w = vim.api.nvim_get_current_win()
    assert.truthy(require("purr.overview").is_open())
    assert.equal("editor", vim.api.nvim_win_get_config(w).relative, "a float")
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false)
    assert.contains(lines, "YOUR COMMENTS (3 open)")
    assert.contains(lines, "  issue       app/handlers/notebooks.py:3  Is authz imported anywhere else?")
    local l = vim.fn.index(lines, "  issue       app/handlers/notebooks.py:3  Is authz imported anywhere else?") + 1
    vim.api.nvim_win_set_cursor(w, { l, 0 })
    keys("<CR>")
    assert.falsy(require("purr.overview").is_open(), "the float closed")
    assert.equal({ path, auth }, { vim.b.purr_file, vim.api.nvim_win_get_cursor(0)[1] })
    vim.cmd("Purr comments")
    local qf = vim.fn.getqflist()
    assert.equal(3, #qf)
    assert.equal(auth, qf[1].lnum)
    vim.cmd("cclose")
    vim.cmd("Purr panel files")
  end)

  it("a chat's file:line outside the diff opens from the branch, not the checkout", function()
    local ask = require("purr.ask")
    assert.equal(true, ask.open_ref("README.md", 2))
    assert.matches("^purr://%x+/README.md$", vim.api.nvim_buf_get_name(0))
    assert.equal(2, vim.api.nvim_win_get_cursor(0)[1])
    assert.equal(true, ask.open_ref(dir .. "/" .. path, 5), "an absolute path in the review's code")
    assert.equal({ path, 5 }, { vim.b.purr_file, vim.api.nvim_win_get_cursor(0)[1] })
    assert.equal(false, ask.open_ref("no/such.py", 1))
  end)

  it("reopen keeps them; purr resolve from the shell shows the reply", function()
    open()
    assert.truthy(virt()[auth])
    local res = vim.system({ root .. "/bin/purr", "resolve", "c2", "Now", "404s", "--target", feature }, { cwd = dir, text = true }):wait()
    assert.equal(0, res.code, res.stderr)
    assert.equal("resolved c2 (app/handlers/notebooks.py:21-22)\n", res.stdout)
    local out = vim.system({ root .. "/bin/purr", "comments", "--json" }, { cwd = dir, text = true }):wait()
    assert.equal({ "c1", "c4" }, vim.tbl_map(function(c) return c.id end, vim.json.decode(out.stdout)))
    vim.cmd("Purr refresh")
    local v = virt()[range]
    assert.matches("^✓ c2 · note · resolved", v[1])
    assert.equal("↳ Now 404s", v[2])
    local md = vim.fn.readfile(store.dir(dir, key) .. "/comments.md")
    assert.falsy(table.concat(md, "\n"):find("c2"))
    vim.cmd("Purr close")
    vim.ui.select = select
  end)
end)

vim.fn.delete(dir, "rf")
purr.notify = notify
purr.config.worktree = true
