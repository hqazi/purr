-- hl.lua (every Purr* group, the tints) and util.lua (small shared helpers).
local hl = require("purr.hl")
local util = require("purr.util")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

describe("hl", function()
  it("tint_spec mixes the theme's own colours into Normal, stronger for words and numbers", function()
    local c = { normal = 0x000000, add = 0x00ff00, del = 0xff0000, change = 0xffff00, termguicolors = true }
    local t = hl.tint_spec(c)
    assert.equal(hl.blend(0x00ff00, 0, 0.18), t.PurrAdded)
    assert.truthy(t.PurrAddedText > t.PurrAdded and t.PurrAddedNr > t.PurrAdded, "words and numbers are stronger")
    assert.equal(hl.blend(0xff0000, 0, 0.18), t.PurrRemoved)
    assert.truthy(t.PurrChanged and t.PurrChangedNr and t.PurrRemovedNr)
    -- a faint DiffAdd-like colour still gives a tint from the same strength: it is the colour that matters
    assert.equal(hl.blend(0x1a2b1a, 0x0d1117, 0.18), hl.tint_spec({ normal = 0x0d1117, add = 0x1a2b1a, termguicolors = true }).PurrAdded)
    -- a theme without a change colour leaves those groups to link to DiffChange
    local p = hl.tint_spec({ normal = 0, add = 0x00ff00, del = 0xff0000, termguicolors = true })
    assert.equal({ nil, nil }, { p.PurrChanged, p.PurrChangedNr })
    assert.equal({}, hl.tint_spec({ normal = 0, add = 0x00ff00, termguicolors = false }))
  end)
  it("setup defines every group the README's colour table lists", function()
    local readme = table.concat(vim.fn.readfile(root .. "/README.md"), "\n")
    local tbl = readme:match("### Colours\n(.-)\n## ")
    local names = {}
    for row in tbl:gmatch("\n(| `Purr[^\n]*)") do
      for name in row:match("^|([^|]*)|"):gmatch("`(Purr[%w_*]+)`") do table.insert(names, name) end
    end
    assert.truthy(#names >= 10, "read the table")
    hl.setup()
    local defined = vim.api.nvim_get_hl(0, {})
    for _, name in ipairs(names) do
      if name:sub(-1) == "*" then
        local prefix, found = name:sub(1, -2), false
        for g in pairs(defined) do if g:sub(1, #prefix) == prefix then found = true end end
        assert.truthy(found, name)
      else
        assert.truthy(next(vim.api.nvim_get_hl(0, { name = name })), name)
      end
    end
  end)

  it("setup keeps a group the user defined (default) and comes back after :colorscheme", function()
    vim.api.nvim_set_hl(0, "PurrPanelNormal", { fg = 0x123456 })
    hl.setup()
    assert.equal(0x123456, vim.api.nvim_get_hl(0, { name = "PurrPanelNormal" }).fg)
    vim.cmd("colorscheme default")
    assert.equal("NormalFloat", vim.api.nvim_get_hl(0, { name = "PurrPanelNormal" }).link)
    assert.equal("TabLine", vim.api.nvim_get_hl(0, { name = "PurrPanelTab" }).link)
    assert.equal("TabLine", vim.api.nvim_get_hl(0, { name = "PurrDashTab" }).link)
  end)
end)

describe("util", function()
  it("plural", function()
    assert.equal({ "0 comments", "1 comment", "2 comments", "1 more line" },
      { util.plural(0, "comment"), util.plural(1, "comment"), util.plural(2, "comment"), util.plural(1, "more line") })
  end)

  it("now is a UTC timestamp", function()
    assert.truthy(util.now():match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"))
  end)

  it("apply_hls replaces the namespace's highlights", function()
    local b, ns = vim.api.nvim_create_buf(false, true), vim.api.nvim_create_namespace("purr.test.util")
    vim.api.nvim_buf_set_lines(b, 0, -1, false, { "hello", "world" })
    util.apply_hls(b, ns, { { 0, 0, 5, "Title" }, { 1, 1, 3, "Comment" } })
    util.apply_hls(b, ns, { { 1, 0, 2, "Comment" } })
    local m = vim.api.nvim_buf_get_extmarks(b, ns, 0, -1, { details = true })
    assert.equal({ { 1, 0, 2, "Comment" } }, vim.tbl_map(function(x)
      return { x[2], x[3], x[4].end_col, x[4].hl_group } end, m))
  end)
end)

describe(":Purr commands", function()
  local purr = require("purr")
  it("subcommands come from the table, each with a description and a run", function()
    assert.equal(vim.tbl_count(purr.commands), #purr.subcommands)
    for _, name in ipairs(purr.subcommands) do
      assert.truthy(purr.commands[name].desc and purr.commands[name].run, name)
    end
  end)

  it("a session command without a review warns instead of running", function()
    local msgs, notify = {}, vim.notify
    vim.notify = function(m) table.insert(msgs, m) end
    local ran = purr.commands.next.run
    purr.commands.next.run = function() error("ran") end
    local session = purr.session
    purr.session = nil
    purr.command({ "next" })
    purr.session, purr.commands.next.run, vim.notify = session, ran, notify
    assert.equal({ "purr: no review open: :Purr [target]" }, msgs)
  end)
end)
