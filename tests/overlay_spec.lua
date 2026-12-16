-- Real files and the Purr panel, headless on the demo branch checked out.
local purr = require("purr")
local ov = require("purr.overlay")
local panel = require("purr.panel")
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
  it("changes: runs of removed and added lines; change_lines and change_marks from them", function()
    assert.equal({ { base = 2, head = 2, removed = 1, added = 1 }, { base = 4, head = 4, removed = 2, added = 0 },
      { base = 7, head = 5, removed = 0, added = 1 } }, ov.changes(f))
    assert.equal({ { 2, 4, 5 }, { 2, 4, 7 } }, { ov.change_lines(f, "head"), ov.change_lines(f, "base") })
    -- B replaces b (changed), g is new (added), d and e are gone: a sign on c
    assert.equal({ tint = { [1] = "PurrChanged", [4] = "PurrAdded" }, deleted = { [2] = true } }, ov.change_marks(f, "head", 5))
    assert.equal(ov.marks(f, "base", 6).tint, ov.change_marks(f, "base", 6).tint)
    local top = { hunks = { { base = { start = 1, count = 1 }, head = { start = 0, count = 0 }, lines = { "-a" } } } }
    assert.equal({ { 1 }, { [0] = true } }, { ov.change_lines(top, "head"), ov.change_marks(top, "head", 3).deleted })
  end)
  it("base_to_head maps through the hunks", function()
    assert.equal(3, ov.base_to_head(f, 3))
    assert.equal(4, ov.base_to_head(f, 6))
    assert.equal(9, ov.base_to_head(f, 10))
  end)
  it("map_line maps either way; a line on one side only maps to the last line before it on the other", function()
    assert.equal({ 1, 3, 2, 6 }, { ov.map_line(f, "head", 1), ov.map_line(f, "head", 3), ov.map_line(f, "head", 2),
      ov.map_line(f, "head", 4) })
    assert.equal(11, ov.map_line(f, "head", 10))
    -- pure deletion and insertion: a range with no lines starts after its line
    local del = { hunks = { { base = { start = 5, count = 2 }, head = { start = 4, count = 0 }, lines = { "-x", "-y" } } } }
    assert.equal({ 4, 5, 3 }, { ov.map_line(del, "base", 5), ov.map_line(del, "base", 7), ov.map_line(del, "base", 3) })
    local ins = { hunks = { { base = { start = 4, count = 0 }, head = { start = 5, count = 2 }, lines = { "+x", "+y" } } } }
    assert.equal({ 4, 5, 4 }, { ov.map_line(ins, "head", 5), ov.map_line(ins, "head", 7), ov.map_line(ins, "head", 4) })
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
-- the next / previous file in review order (s.files is in review order)
local function step_file(d) ov.open_file(ov.current() + d) end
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
    local nr = 0
    for _, m in ipairs(marks(0)) do
      if m[4].line_hl_group == "PurrAdded" and m[4].number_hl_group == "PurrAddedNr" then nr = nr + 1 end
    end
    assert.equal(11, nr, "tinted lines tint their number too")
    assert.equal("purr 1/8 · app/authz.py · A +11 −0", ov.last_echo)
    assert.truthy(has_key(buf(), "next hunk"))
  end)

  it("files in file order; removed lines are virtual lines", function()
    step_file(1)
    step_file(1)
    assert.equal(dir .. "/app/handlers/notebooks.py", name())
    assert.equal({ 2, 4, 11, 18, 20, 21, 28 }, tinted(0, "PurrAdded"))
    assert.equal({ "from app import legacy_acl" }, virt_at(0, 2))
    assert.equal(3, vim.api.nvim_win_get_cursor(0)[1]) -- the first changed line
    step_file(1)
    assert.equal({ "app/legacy_acl.py", "base", true }, { vim.b.purr_file, vim.b.purr_side, vim.bo.readonly })
    assert.equal({ 0, 1, 2, 3, 4, 5, 6, 7 }, tinted(0, "PurrRemoved"))
    step_file(-1)
    assert.equal(dir .. "/app/handlers/notebooks.py", name())
    assert.equal(code, vim.api.nvim_get_current_win())
  end)

  it("a changed file opened with :e gets the overlay, an unchanged one does not", function()
    local nb = buf()
    vim.cmd("edit " .. dir .. "/README.md")
    assert.equal({ 0, false }, { #marks(), has_key(buf(), "next hunk") })
    vim.cmd("edit " .. dir .. "/app/repo/notebooks.py")
    assert.truthy(#tinted(0, "PurrAdded") > 0)
    vim.api.nvim_set_current_buf(nb)
  end)

  it(":Purr overlay off keeps only where lines changed; on again restores the rest; keys stay", function()
    vim.cmd("Purr overlay")
    assert.equal({}, virt_at(0, 2), "no removed lines")
    assert.equal({ 20, 21 }, tinted(0, "PurrAdded"))
    assert.equal({ 2, 4, 11, 18, 28 }, tinted(0, "PurrChanged"))
    assert.equal(true, has_key(buf(), "next hunk"))
    vim.cmd("Purr overlay")
    assert.equal(7, #tinted(0, "PurrAdded"))
    assert.equal({}, tinted(0, "PurrChanged"))
  end)

  it("]] / [[ step through the changes, then on to the next / previous file", function()
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    local seen = {}
    for _ = 1, 5 do
      ov.key_actions.next_hunk()
      table.insert(seen, vim.api.nvim_win_get_cursor(0)[1])
    end
    assert.equal({ 3, 5, 12, 19, 21 }, seen)
    ov.key_actions.prev_hunk()
    assert.equal(19, vim.api.nvim_win_get_cursor(0)[1])
    vim.api.nvim_win_set_cursor(0, { 29, 0 })
    ov.key_actions.next_hunk()
    assert.equal({ "app/legacy_acl.py", 1 }, { vim.b.purr_file, vim.api.nvim_win_get_cursor(0)[1] })
    ov.key_actions.prev_hunk()
    assert.equal({ dir .. "/app/handlers/notebooks.py", 29 }, { name(), vim.api.nvim_win_get_cursor(0)[1] })
  end)

  it("comments: head side on a real line, base side on a removed line", function()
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
    vim.api.nvim_win_set_cursor(0, { 12, 0 })
    vim.ui.select = function(items, _, cb) cb(items[1], 1) end -- line 12 replaces a removed line too
    vim.cmd("Purr comment")
    vim.ui.select = select
    type_and_save("A third one.")
    assert.matches("A third one", virt_at(0, 11)[2])
  end)

  it(":Purr collapse folds the box nearest the cursor, ! all of them", function()
    vim.api.nvim_win_set_cursor(0, { 20, 0 })
    vim.cmd("Purr collapse")
    local v = virt_at(0, 19)
    assert.equal(1, #v)
    assert.matches("^▎ ▸ c1 · note  Check", v[1])
    -- on the line under the box: still that box
    vim.api.nvim_win_set_cursor(0, { 21, 0 })
    vim.cmd("Purr collapse")
    assert.truthy(#virt_at(0, 19) > 1, "expanded again")
    vim.cmd("Purr collapse")
    assert.equal(1, #virt_at(0, 19))
    -- a removed block's box above the line
    vim.api.nvim_win_set_cursor(0, { 19, 0 })
    assert.equal("c2", ov.box_near(0, 19).item.id)
    local function box_at(row)
      for _, t in ipairs(virt_at(0, row)) do
        if t:find("c3", 1, true) then return t end
      end
    end
    assert.matches("^▎ you · note", box_at(11), "the others stay open")
    vim.cmd("Purr collapse!")
    assert.matches("^▎ ▸ c3 · note  A third", box_at(11))
    vim.cmd("Purr collapse!")
    assert.truthy(#virt_at(0, 19) > 1, "expanded again")
  end)

  it(":Purr viewed marks the file in the panel and opens the next one", function()
    vim.cmd("Purr viewed")
    assert.truthy(review().viewed["app/handlers/notebooks.py"])
    assert.equal("app/legacy_acl.py", vim.b.purr_file)
    assert.contains(panel_lines(), "    ✓ M notebooks.py ●3")
  end)
end)

describe("the panel", function()
  it("is a fixed-width split on the right showing the files", function()
    local w = panel.win()
    assert.truthy(w)
    local wins = vim.api.nvim_tabpage_list_wins(0)
    assert.equal(w, wins[#wins], vim.inspect(vim.tbl_map(function(x) return { x, vim.fn.bufname(vim.api.nvim_win_get_buf(x)), vim.api.nvim_win_get_config(x).relative } end, wins)))
    assert.equal({ purr.config.panel_width, true }, { vim.api.nvim_win_get_width(w), vim.wo[w].winfixwidth })
    assert.equal({ true, true }, { vim.wo[w].wrap, vim.wo[w].breakindent }, "long lines wrap")
    assert.equal("Overview", panel_lines()[5])
  end)

  it("switches views with :Purr panel and <Tab>", function()
    vim.cmd("Purr panel comments")
    assert.equal(purr.session.files[ov.current()].path, panel_lines()[1])
    vim.api.nvim_set_current_win(panel.win())
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Tab>", true, false, true), "mx", false)
    assert.equal({ "chat", "Chat with Claude" }, { panel.state.view, panel_lines()[1] })
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Tab>", true, false, true), "mx", false)
    assert.equal("files", panel.state.view)
  end)

  it("names the views on its winbar, the shown one highlighted; the statusline is blank without a guide", function()
    local function bar()
      local w = panel.win()
      local r = vim.api.nvim_eval_statusline(vim.wo[w].winbar, { winid = w, use_winbar = true, highlights = true })
      local active = {}
      for k, h in ipairs(r.highlights) do
        if h.group == "PurrPanelTabActive" then
          local stop = r.highlights[k + 1] and r.highlights[k + 1].start or #r.str
          table.insert(active, vim.trim(r.str:sub(h.start + 1, stop)))
        end
      end
      return { r.str, active[1] }
    end
    for _, v in ipairs({ "files", "comments", "chat" }) do
      panel.show(v)
      assert.equal({ " files   comments   chat ", v }, bar(), v)
    end
    panel.show("files")
    assert.equal("", panel.statusline())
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

  it("the comments view follows the file in the code window", function()
    vim.cmd("Purr panel comments")
    vim.api.nvim_set_current_win(code)
    step_file(1)
    assert.equal(purr.session.files[ov.current()].path, panel_lines()[1])
    step_file(-1)
    assert.equal(purr.session.files[ov.current()].path, panel_lines()[1])
    vim.cmd("Purr panel files")
  end)

  it("<localleader>o shows the overview in a float over the review and closes it", function()
    local overview = require("purr.overview")
    local tab, buf = vim.api.nvim_get_current_tabpage(), vim.api.nvim_get_current_buf()
    vim.api.nvim_set_current_win(code)
    vim.api.nvim_feedkeys(vim.keycode("<localleader>o"), "mx", false)
    assert.truthy(overview.is_open())
    local w = vim.api.nvim_get_current_win()
    local cfg = vim.api.nvim_win_get_config(w)
    assert.equal({ "editor", tab, panel.state.pst.overview.buf }, { cfg.relative, vim.api.nvim_get_current_tabpage(), vim.api.nvim_get_current_buf() })
    assert.equal({ 1, true }, { #vim.api.nvim_list_tabpages(), cfg.width <= overview.max_width + 2 })
    assert.truthy(cfg.width <= math.floor(vim.o.columns * 0.8) and cfg.height <= math.floor(vim.o.lines * 0.8))
    assert.equal("branch feature/notebook-members vs main", vim.api.nvim_get_current_line())
    -- its highlight groups are defined, so headings and the diagram have colour
    for _, g in ipairs({ "PurrOverviewTitle", "PurrOverviewSection", "PurrOverviewDiagram" }) do
      assert.truthy(next(vim.api.nvim_get_hl(0, { name = g })), g)
    end
    vim.api.nvim_feedkeys(vim.keycode("<localleader>o"), "mx", false)
    assert.equal({ false, code }, { overview.is_open(), vim.api.nvim_get_current_win() })
    vim.cmd("Purr overview")
    vim.api.nvim_feedkeys("q", "mx", false)
    assert.equal({ false, code }, { overview.is_open(), vim.api.nvim_get_current_win() })
    -- the editor resized: the float stays centred and within it
    vim.cmd("Purr overview")
    w = vim.api.nvim_get_current_win()
    local cols = vim.o.columns
    vim.o.columns = 60
    vim.api.nvim_exec_autocmds("VimResized", {})
    assert.equal(48, vim.api.nvim_win_get_width(w))
    vim.o.columns = cols
    vim.api.nvim_exec_autocmds("VimResized", {})
    -- :Purr panel from the overview closes it and leaves the panel shown
    vim.cmd("Purr panel")
    assert.equal({ false, true }, { overview.is_open(), panel.win() ~= nil })
    vim.cmd("Purr overview")
    w = vim.api.nvim_get_current_win()
    -- from the overview, :Purr next opens the code in the review, and the float goes when the cursor leaves it
    vim.cmd("Purr next")
    assert.truthy(vim.wait(500, function() return not overview.is_open() end), "the float closed")
    assert.equal(tab, vim.api.nvim_get_current_tabpage())
    assert.falsy(vim.api.nvim_win_is_valid(w))
    vim.cmd("Purr prev")
    assert.equal(1, #vim.api.nvim_list_tabpages())
    assert.truthy(buf)
  end)

  it("q hides it and :Purr panel shows it again", function()
    vim.api.nvim_set_current_win(panel.win())
    vim.api.nvim_feedkeys("q", "mx", false)
    assert.falsy(panel.win())
    vim.cmd("Purr panel")
    assert.truthy(panel.win())
  end)
end)

describe("side by side", function()
  local function open(path)
    vim.api.nvim_set_current_win(code)
    for i, f in ipairs(purr.session.files) do
      if f.path == path then ov.open_file(i, nil, true) end
    end
  end
  local function base_win() return ov.state.split and ov.state.split.base end
  --- Virtual lines on each row of `b` (every namespace: boxes, removed lines, padding).
  local function virt_total(b)
    local n = 0
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(b, -1, 0, -1, { details = true, type = "virt_lines" })) do
      n = n + #m[4].virt_lines
    end
    return n
  end

  it(":Purr layout puts the base version left of the code, both in diff mode", function()
    open("app/handlers/notebooks.py")
    local head = buf()
    vim.cmd("Purr layout")
    local bw = base_win()
    assert.truthy(bw)
    assert.equal({ code, bw }, { vim.api.nvim_get_current_win(), vim.fn.win_getid(vim.fn.winnr("h")) })
    local bb = vim.api.nvim_win_get_buf(bw)
    assert.equal({ "app/handlers/notebooks.py", "base" }, { vim.b[bb].purr_file, vim.b[bb].purr_side })
    assert.equal({ true, true, true, true }, { vim.wo[bw].diff, vim.wo[code].diff, vim.wo[code].scrollbind, vim.wo[bw].cursorbind })
    assert.matches("DiffAdd:PurrAdded", vim.wo[code].winhighlight)
    assert.matches("DiffAdd:PurrRemoved", vim.wo[bw].winhighlight)
    -- diff mode shows the changes: no tints, no removed lines as virtual lines
    assert.equal({ {}, {} }, { tinted(head, "PurrAdded"), tinted(bb, "PurrRemoved") })
    assert.equal(nil, virt_at(head, 2)[1])
    -- the base window is never the code window, and has the file keys
    vim.api.nvim_set_current_win(bw)
    assert.equal(code, ov.code_win())
    assert.truthy(has_key(bb, "next hunk"))
  end)

  it("each side shows its own boxes, padded to stay aligned", function()
    local bb, head = vim.api.nvim_win_get_buf(base_win()), vim.api.nvim_win_get_buf(code)
    -- c2 is on base line 19, c1 on head line 20
    assert.matches("The old check", table.concat(virt_at(bb, 18), " "))
    assert.matches("Check the order", table.concat(virt_at(head, 19), " "))
    assert.falsy(table.concat(virt_at(head, 18), " "):find("The old check"))
    assert.truthy(virt_total(head) > 0)
    assert.equal(virt_total(head), virt_total(bb))
    -- a comment made in the base window is on the base side
    vim.api.nvim_set_current_win(base_win())
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    vim.cmd("Purr comment")
    type_and_save("The old import.")
    local cs = review().comments
    assert.equal({ 3, "base" }, { cs[#cs].line, cs[#cs].side })
    assert.equal(virt_total(head), virt_total(bb))
    vim.api.nvim_set_current_win(code)
  end)

  it("a file with one side, or one outside the review, closes the base window", function()
    open("app/authz.py") -- added
    assert.equal({ nil, false }, { base_win(), vim.wo[code].diff })
    assert.truthy(#tinted(0, "PurrAdded") > 0, "inline for an added file")
    open("app/handlers/notebooks.py")
    assert.truthy(base_win())
    vim.cmd("edit " .. dir .. "/README.md")
    assert.equal({ nil, false }, { base_win(), vim.wo[code].diff })
    open("app/repo/notebooks.py")
    assert.truthy(base_win())
  end)

  it("closing the base window by hand leaves diff mode", function()
    local wins = #vim.api.nvim_tabpage_list_wins(0)
    vim.api.nvim_win_close(base_win(), true)
    vim.wait(100, function() return ov.state.split == nil end)
    assert.equal({ nil, false, wins - 1 }, { ov.state.split, vim.wo[code].diff, #vim.api.nvim_tabpage_list_wins(0) })
    open("app/handlers/notebooks.py")
    assert.truthy(base_win(), "the next file splits again")
  end)

  it(":Purr layout back to inline; layout = \"side_by_side\" starts that way", function()
    vim.cmd("Purr layout")
    assert.equal({ nil, false }, { base_win(), vim.wo[code].diff })
    assert.equal(7, #tinted(0, "PurrAdded"))
    purr.setup({ layout = "side_by_side" })
    vim.fn.chdir(dir)
    vim.cmd("Purr close")
    vim.cmd("Purr")
    vim.fn.chdir(cwd)
    assert.equal("side_by_side", ov.state.layout)
    open("app/handlers/notebooks.py")
    assert.truthy(base_win())
    local bw = base_win()
    vim.cmd("Purr close")
    assert.equal({ false, false }, { vim.api.nvim_win_is_valid(bw), vim.wo[code].diff })
    purr.setup({})
    vim.fn.chdir(dir)
    vim.cmd("Purr")
    vim.fn.chdir(cwd)
  end)
end)

describe("with the demo guide", function()
  it("]] / [[ follow the guide's files[] order; findings show as boxes", function()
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
    -- ]] / [[ (:Purr next / prev) cross files in the guide's order
    vim.cmd("normal! G")
    vim.cmd("Purr next")
    assert.equal(dir .. "/app/authz.py", name())
    vim.cmd("normal! G")
    vim.cmd("Purr next")
    assert.equal(dir .. "/app/repo/notebooks.py", name())
    vim.cmd("normal! gg")
    vim.cmd("Purr prev")
    assert.equal(dir .. "/app/authz.py", name())
  end)

  it("the overview wraps the summary to its window, and rewraps on resize", function()
    vim.cmd("Purr overview")
    local w = vim.api.nvim_get_current_win()
    local function width(n)
      local cfg = vim.api.nvim_win_get_config(w)
      cfg.width = n
      vim.api.nvim_win_set_config(w, cfg)
    end
    width(40) -- headless windows are 80 columns: narrow the overview's by hand
    require("purr.overview").resized({ w })
    local function text_width() return vim.api.nvim_win_get_width(w) - vim.fn.getwininfo(w)[1].textoff end
    local function summary()
      local lines, out = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), {}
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
    width(70)
    require("purr.overview").resized({ w }) -- headless: no redraw fires WinResized
    local wide = fits()
    assert.truthy(wide < narrow, ("%d < %d"):format(wide, narrow))
    vim.cmd("Purr overview")
    assert.falsy(require("purr.overview").is_open())
  end)
end)

describe(":Purr close", function()
  it("removes overlays, keys and the panel; a buffer's own mappings come back", function()
    -- a filetype's ]] on a changed file, there before purr's keys
    local t = vim.fn.bufadd(dir .. "/tests/test_notebooks_authz.py")
    vim.api.nvim_buf_set_keymap(t, "n", "]]", "", { desc = "next class" })
    vim.fn.bufload(t)
    local function rhs() return vim.api.nvim_buf_call(t, function() return vim.fn.maparg("]]", "n", false, true) end).desc end
    assert.equal("purr: next hunk", rhs())
    -- a filetype plugin that runs after purr (`:e`, `:set ft`) maps its own ]]: purr's comes back
    local ft = vim.api.nvim_create_autocmd("FileType", { pattern = "python", callback = function(ev)
      vim.api.nvim_buf_set_keymap(ev.buf, "n", "]]", "", { desc = "next def" })
    end })
    vim.bo[t].filetype = "python"
    vim.api.nvim_del_autocmd(ft)
    vim.wait(20, function() return rhs() == "purr: next hunk" end)
    assert.equal("purr: next hunk", rhs())
    vim.api.nvim_set_current_win(code)
    local b = buf()
    vim.cmd("Purr close")
    assert.equal({ 0, false, nil, nil }, { #marks(b), has_key(b, "next hunk"), panel.win(), purr.session })
    assert.equal(1, #vim.api.nvim_list_tabpages(), "no tab page left behind")
    assert.equal("next def", rhs(), "the mapping purr covered last")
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
