-- Real files and the Purr panel, headless on the demo branch checked out.
local purr = require("purr")
local ov = require("purr.overlay")
local panel = require("purr.panel")
local dv = require("purr.diffview")
local cm = require("purr.comments")
local store = require("purr.store")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

describe("pure", function()
  local f = { hunks = { { base = { start = 1, count = 6 }, head = { start = 1, count = 5 },
    lines = { " a", "-b", "+B", " c", "-d", "-e", " f", "+g" } } } }
  it("marks: added rows, removed blocks above their replacement or below the line before", function()
    local m = ov.marks(f, "head", 5)
    assert.equal({ [1] = "PurrAdded", [4] = "PurrAdded" }, m.tint)
    assert.equal({ row = 1, above = true, first = 2, last = 2, lines = { "b" } }, m.blocks[1])
    assert.equal({ row = 3, above = true, first = 4, last = 5, lines = { "d", "e" } }, m.blocks[2])
    assert.equal({ [1] = "PurrRemoved", [3] = "PurrRemoved", [4] = "PurrRemoved" }, ov.marks(f, "base", 6).tint)
    local tail = { hunks = { { base = { start = 1, count = 2 }, head = { start = 1, count = 1 }, lines = { " a", "-b" } } } }
    assert.equal({ 0, false }, { ov.marks(tail, "head", 1).blocks[1].row, ov.marks(tail, "head", 1).blocks[1].above })
  end)
  it("base_to_head maps through the hunks", function()
    assert.equal(3, ov.base_to_head(f, 3))
    assert.equal(4, ov.base_to_head(f, 6))
    assert.equal(9, ov.base_to_head(f, 10))
  end)
end)

local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
assert(vim.system({ "git", "checkout", "-q", "feature/notebook-members" }, { cwd = dir }):wait().code == 0)
local key = "branch-feature-notebook-members"
vim.cmd("runtime plugin/purr.lua")
local notify = purr.notify
purr.notify = function() end

local function buf() return vim.api.nvim_get_current_buf() end
local function name() return vim.api.nvim_buf_get_name(0) end
local function marks(b)
  return vim.api.nvim_buf_get_extmarks(b or 0, ov.ns, 0, -1, { details = true })
end
local function tinted(b, group)
  local rows = {}
  for _, m in ipairs(marks(b)) do
    if m[4].line_hl_group == group then table.insert(rows, m[2]) end
  end
  table.sort(rows)
  return rows
end
local function virt_at(b, row)
  local out = {}
  for _, m in ipairs(marks(b)) do
    if m[2] == row and m[4].virt_lines then
      for _, l in ipairs(m[4].virt_lines) do
        table.insert(out, vim.trim(table.concat(vim.tbl_map(function(c) return c[1] end, l))))
      end
    end
  end
  return out
end
local function has_key(b, desc)
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(b, "n")) do
    if m.desc == "purr: " .. desc then return true end
  end
  return false
end
local function review() return store.read_review(dir, key) end
local function type_and_save(body)
  assert.truthy(cm.writing, "write float open")
  vim.api.nvim_buf_set_lines(cm.writing.buf, 0, -1, false, { body })
  cm.writing.save()
end
local function panel_lines() return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(panel.win()), 0, -1, false) end

vim.cmd("Purr close")
vim.o.columns, vim.o.lines = 200, 50
vim.cmd("silent! only")
vim.cmd("enew")
-- the user's explorer on the left
vim.cmd("topleft vnew")
vim.bo.buftype, vim.bo.filetype = "nofile", "explorer"
local explorer = vim.api.nvim_get_current_win()
vim.cmd("wincmd l")
local code = vim.api.nvim_get_current_win()
local cwd = vim.fn.getcwd()
vim.fn.chdir(dir)
vim.cmd("Purr")
vim.fn.chdir(cwd)

describe("real files", function()
  it(":Purr opens the first file in file order, tinted, in the current window", function()
    assert.equal({ code, dir .. "/app/authz.py" }, { vim.api.nvim_get_current_win(), name() })
    assert.equal({ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, tinted(0, "PurrAdded"))
    assert.equal("purr 1/8 · app/authz.py · A +11 −0", ov.last_echo)
    assert.truthy(has_key(buf(), "next"))
  end)

  it(":Purr next / prev follow file order; removed lines are virtual lines", function()
    vim.cmd("Purr next")
    vim.cmd("Purr next")
    assert.equal(dir .. "/app/handlers/notebooks.py", name())
    assert.equal({ 2, 4, 11, 18, 20, 21, 28 }, tinted(0, "PurrAdded"))
    assert.equal({ "from app import legacy_acl" }, virt_at(0, 2))
    assert.equal(3, vim.api.nvim_win_get_cursor(0)[1]) -- the first changed line
    vim.cmd("Purr next")
    assert.equal({ "app/legacy_acl.py", "base", true }, { vim.b.purr_file, vim.b.purr_side, vim.bo.readonly })
    assert.equal({ 0, 1, 2, 3, 4, 5, 6, 7 }, tinted(0, "PurrRemoved"))
    vim.cmd("Purr prev")
    assert.equal(dir .. "/app/handlers/notebooks.py", name())
    assert.equal(code, vim.api.nvim_get_current_win())
  end)

  it("a changed file opened with :e gets the overlay, an unchanged one does not", function()
    local nb = buf()
    vim.cmd("edit " .. dir .. "/README.md")
    assert.equal({ 0, false }, { #marks(), has_key(buf(), "next") })
    vim.cmd("edit " .. dir .. "/app/repo/notebooks.py")
    assert.truthy(#tinted(0, "PurrAdded") > 0)
    vim.api.nvim_set_current_buf(nb)
  end)

  it(":Purr overlay clears and restores the extmarks, keys stay", function()
    vim.cmd("Purr overlay")
    assert.equal({ 0, true }, { #marks(), has_key(buf(), "next") })
    vim.cmd("Purr overlay")
    assert.equal(7, #tinted(0, "PurrAdded"))
  end)

  it("comments: head side on a real line, base side on a removed line, both in the diff tab", function()
    vim.api.nvim_win_set_cursor(0, { 20, 0 })
    vim.cmd("Purr comment")
    type_and_save("Check the order of these two.")
    local c = review().comments[1]
    assert.equal({ "app/handlers/notebooks.py", 20, "head" }, { c.file, c.line, c.side })
    assert.matches("you · note", virt_at(0, 19)[1])
    -- line 19 replaces a removed line: ask which side
    local select = vim.ui.select
    vim.ui.select = function(items, _, cb) assert.equal(2, #items); cb(items[2], 2) end
    vim.api.nvim_win_set_cursor(0, { 19, 0 })
    vim.cmd("Purr comment")
    vim.ui.select = select
    type_and_save("The old check hid forbidden notebooks.")
    c = review().comments[2]
    assert.equal({ 19, "base" }, { c.line, c.side })
    local v = virt_at(0, 18)
    assert.matches("legacy_acl.allowed", v[1])
    assert.matches("you · note", v[2])
    -- <CR> on the line opens the float
    assert.truthy(ov.enter())
    assert.equal("comments", vim.trim(vim.api.nvim_win_get_config(0).title[1][1]))
    vim.cmd("close")
    -- the diff tab shows both at the same lines
    vim.cmd("Purr diff")
    local st = dv.state
    assert.equal(require("purr.model").find(st.model, "app/handlers/notebooks.py", "head", 19), vim.api.nvim_win_get_cursor(0)[1])
    local cns = vim.api.nvim_create_namespace("purr.comments")
    local function diff_virt(l)
      local m = vim.api.nvim_buf_get_extmarks(st.buf, cns, { l - 1, 0 }, { l - 1, -1 }, { details = true })[1]
      return m and table.concat(vim.tbl_map(function(x) return x[1] end, m[4].virt_lines[2]))
    end
    local model = require("purr.model")
    assert.matches("Check the order", diff_virt(model.find(st.model, "app/handlers/notebooks.py", "head", 20)))
    assert.matches("The old check", diff_virt(model.find(st.model, "app/handlers/notebooks.py", "base", 19)))
    -- one made in the diff tab shows in the real buffer
    vim.api.nvim_win_set_cursor(0, { model.find(st.model, "app/handlers/notebooks.py", "head", 12), 0 })
    cm.comment()
    type_and_save("From the diff tab.")
    vim.cmd("normal q")
    assert.equal({ nil, dir .. "/app/handlers/notebooks.py" }, { dv.state, name() })
    assert.matches("From the diff tab", virt_at(0, 11)[2])
  end)

  it(":Purr collapse folds the boxes on the line, ! all of them, in both views", function()
    vim.api.nvim_win_set_cursor(0, { 20, 0 })
    vim.cmd("Purr collapse")
    local v = virt_at(0, 19)
    assert.equal(1, #v)
    assert.matches("^▸ c1 · note  Check the order", v[1])
    local function box_at(row)
      for _, t in ipairs(virt_at(0, row)) do
        if t:find("c3", 1, true) then return t end
      end
    end
    assert.matches("^╭─ you · note", box_at(11), "the others stay open")
    vim.cmd("Purr collapse!")
    assert.matches("^▸ c3 · note  From the diff tab", box_at(11))
    vim.cmd("Purr diff")
    local st = dv.state
    local l = require("purr.model").find(st.model, "app/handlers/notebooks.py", "head", 20)
    local m = vim.api.nvim_buf_get_extmarks(st.buf, vim.api.nvim_create_namespace("purr.comments"),
      { l - 1, 0 }, { l - 1, -1 }, { details = true })[1]
    assert.equal(1, #m[4].virt_lines)
    vim.cmd("normal q")
    vim.cmd("Purr collapse!")
    assert.truthy(#virt_at(0, 19) > 1, "expanded again")
  end)

  it(":Purr viewed shows in the diff tab's tree, and r there shows in the panel", function()
    vim.cmd("Purr viewed")
    assert.truthy(review().viewed["app/handlers/notebooks.py"])
    assert.equal("app/legacy_acl.py", vim.b.purr_file)
    vim.cmd("Purr diff")
    local tl = vim.tbl_filter(function(l) return l:find("notebooks.py 3", 1, true) end,
      vim.api.nvim_buf_get_lines(dv.state.tree.buf, 0, -1, false))
    assert.matches("✓ M notebooks.py", tl[1], vim.inspect(vim.api.nvim_buf_get_lines(dv.state.tree.buf, 0, -1, false)))
    vim.api.nvim_win_set_cursor(0, { 1, 0 }) -- app/authz.py's header
    vim.cmd("normal r")
    dv.close()
    assert.contains(panel_lines(), "  ✓ A authz.py")
  end)
end)

describe("the panel", function()
  it("is a fixed-width split on the right showing the files", function()
    local w = panel.win()
    assert.truthy(w)
    local wins = vim.api.nvim_tabpage_list_wins(0)
    assert.equal(w, wins[#wins], vim.inspect(vim.tbl_map(function(x) return { x, vim.fn.bufname(vim.api.nvim_win_get_buf(x)), vim.api.nvim_win_get_config(x).relative } end, wins)))
    assert.equal({ 50, true }, { vim.api.nvim_win_get_width(w), vim.wo[w].winfixwidth })
    assert.equal({ true, true }, { vim.wo[w].wrap, vim.wo[w].breakindent }, "long lines wrap")
    assert.equal("Overview", panel_lines()[1])
  end)

  it("switches views with :Purr panel and <Tab>", function()
    vim.cmd("Purr panel overview")
    assert.equal("branch feature/notebook-members vs main", panel_lines()[1])
    vim.api.nvim_set_current_win(panel.win())
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Tab>", true, false, true), "mx", false)
    assert.equal({ "chat", "Chat with Claude" }, { panel.state.view, panel_lines()[1] })
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Tab>", true, false, true), "mx", false)
    assert.equal("files", panel.state.view)
  end)

  it("<CR> on a file opens it in the code window, not the panel or the explorer", function()
    local w = panel.win()
    vim.api.nvim_set_current_win(w)
    local l = vim.fn.index(panel_lines(), "      M notebooks.py") + 1
    assert.truthy(l > 0)
    vim.api.nvim_win_set_cursor(w, { l, 0 })
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "mx", false)
    assert.equal({ code, dir .. "/app/repo/notebooks.py" }, { vim.api.nvim_get_current_win(), name() })
    assert.equal("explorer", vim.bo[vim.api.nvim_win_get_buf(explorer)].filetype)
    assert.equal(l, vim.api.nvim_win_get_cursor(w)[1])
  end)

  it("q hides it and :Purr panel shows it again", function()
    vim.api.nvim_set_current_win(panel.win())
    vim.api.nvim_feedkeys("q", "mx", false)
    assert.falsy(panel.win())
    vim.cmd("Purr panel")
    assert.truthy(panel.win())
  end)
end)

describe("with the demo guide", function()
  it("next / prev follow the guide's files[] order; findings show as boxes", function()
    -- files[] order; section order is in sections_spec.lua
    local g = vim.json.decode(table.concat(vim.fn.readfile(root .. "/fixtures/demo-guide.json"), "\n"))
    g.sections = nil
    vim.fn.writefile({ vim.json.encode(g) }, store.dir(dir, key) .. "/guide.json")
    vim.api.nvim_set_current_win(code)
    vim.fn.chdir(dir)
    vim.cmd("Purr close")
    vim.cmd("Purr")
    vim.fn.chdir(cwd)
    assert.equal(dir .. "/app/handlers/notebooks.py", name())
    local found = false
    for _, m in ipairs(marks()) do
      for _, l in ipairs(m[4].virt_lines or {}) do
        if table.concat(vim.tbl_map(function(c) return c[1] end, l)):find("AI F", 1, true) then found = true end
      end
    end
    assert.truthy(found, "a finding box")
    vim.cmd("Purr next")
    assert.equal(dir .. "/app/authz.py", name())
    vim.cmd("Purr next")
    assert.equal(dir .. "/app/repo/notebooks.py", name())
    vim.cmd("Purr prev")
    assert.equal(dir .. "/app/authz.py", name())
  end)

  it("the panel's overview wraps the summary to the panel, and rewraps on resize", function()
    vim.cmd("Purr panel overview")
    local w = panel.win()
    local function text_width() return vim.api.nvim_win_get_width(w) - vim.fn.getwininfo(w)[1].textoff end
    local function summary()
      local lines, out = panel_lines(), {}
      local i = 1
      while not lines[i]:find("^AI OVERVIEW") do i = i + 1 end
      for k = i + 1, #lines do
        if lines[k] == "" then break end
        table.insert(out, lines[k])
      end
      return out
    end
    local function fits()
      local s = summary()
      assert.truthy(#s > 1, vim.inspect(s))
      for _, l in ipairs(s) do assert.truthy(vim.fn.strdisplaywidth(l) <= text_width(), l) end
      return #s
    end
    local narrow = fits()
    vim.api.nvim_win_set_width(w, 70)
    require("purr.overview").resized({ w }) -- headless: no redraw fires WinResized
    local wide = fits()
    assert.truthy(wide < narrow, ("%d < %d"):format(wide, narrow))
    vim.api.nvim_win_set_width(w, 50)
  end)
end)

describe(":Purr close", function()
  it("removes overlays, keys and the panel", function()
    vim.api.nvim_set_current_win(code)
    local b = buf()
    vim.cmd("Purr close")
    assert.equal({ 0, false, nil, nil }, { #marks(b), has_key(b, "next"), panel.win(), purr.session })
  end)
end)

describe("from a start screen", function()
  it(":Purr replaces a dashboard with the code instead of splitting beside it", function()
    vim.cmd("silent! only")
    vim.cmd("enew")
    vim.bo.buftype, vim.bo.filetype = "nofile", "snacks_dashboard"
    local dash = vim.api.nvim_get_current_win()
    vim.fn.chdir(dir)
    vim.cmd("Purr")
    vim.fn.chdir(cwd)
    assert.equal(2, #vim.api.nvim_tabpage_list_wins(0), "the code and the panel")
    assert.equal({ dash, dir .. "/app/handlers/notebooks.py" }, { vim.api.nvim_get_current_win(), name() })
    vim.cmd("Purr close")
  end)
end)

vim.fn.delete(dir, "rf")
purr.notify = notify
