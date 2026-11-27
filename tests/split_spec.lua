-- Side-by-side layout: pure pairing, then headless on the demo repo.
local model = require("purr.model")
local dv = require("purr.diffview")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local function hunk(lines, bs, bc, hs, hc)
  return { base = { start = bs, count = bc }, head = { start = hs, count = hc }, header = "", lines = lines }
end

describe("model.split", function()
  local f = { path = "a.lua", old_path = "a.lua", status = "modified", added = 3, removed = 2,
    hunks = { hunk({ " one", "-two", "-three", "+TWO", "+THREE", "+extra", " four" }, 1, 4, 1, 5) } }
  local m = model.build({ f })
  local L, R = model.split(m)

  it("keeps both sides the same length with headers on both", function()
    assert.equal(#L.lines, #R.lines)
    assert.equal(m.lines[1], L.lines[1])
    assert.equal(m.lines[1], R.lines[1])
    assert.equal(L.hunks, R.hunks)
  end)

  it("pairs removed with added lines and fills the shorter side", function()
    local function at(x, l) return { x.lines[l], x.rows[l].kind, x.rows[l].old, x.rows[l].new } end
    -- 1 header, 2 @@, 3 ctx, 4-6 pairs, 7 ctx, 8 blank
    assert.equal({ " one", "ctx", 1, 1 }, at(L, 3))
    assert.equal("base", L.rows[3].side)
    assert.equal("head", R.rows[3].side)
    assert.equal({ "-two", "del", 2 }, at(L, 4))
    assert.equal({ "+TWO", "add", nil, 2 }, at(R, 4))
    assert.equal({ "-three", "del", 3 }, at(L, 5))
    assert.equal({ "", "fill" }, at(L, 6))
    assert.equal({ "+extra", "add", nil, 4 }, at(R, 6))
    assert.equal({ " four", "ctx", 4, 5 }, at(L, 7))
    assert.equal(8, #L.lines)
    assert.equal({ start = 1, stop = 8 }, L.files[1].spans[1])
  end)

  it("finds lines on their side", function()
    assert.equal(5, model.find(L, "a.lua", "base", 3))
    assert.equal(6, model.find(R, "a.lua", "head", 4))
    assert.equal({ path = "a.lua", side = "base", line = 4 }, model.position(L, 7))
  end)
end)

describe("side by side in the diff tab", function()
  local dir = vim.fn.resolve(vim.fn.tempname())
  assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
  vim.cmd("runtime plugin/purr.lua")
  local purr = require("purr")
  purr.notify = function() end
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(dir)
  vim.cmd("Purr close")
  vim.cmd("Purr feature/notebook-members")
  vim.cmd("Purr diff")
  vim.fn.chdir(cwd)
  local st = dv.state
  local function keys(k) vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), "mx", false) end
  local unified = #vim.api.nvim_buf_get_lines(st.buf, 0, -1, false)

  -- a base-side comment on the first removed line
  local path, old
  for l, r in ipairs(st.model.rows) do
    if r.kind == "del" and st.model.files[r.file].file.status == "modified" and not st.generated[st.model.files[r.file].file.path] then
      path, old = st.model.files[r.file].file.path, r.old
      break
    end
  end
  table.insert(st.review.comments, { id = "c1", file = path, line = old, side = "base", type = "issue", body = "on the base side",
    status = "open" })
  keys("s")
  local sp = st.split

  it("opens two bound windows, base on the left", function()
    assert.truthy(sp)
    assert.equal(sp.head.buf, vim.api.nvim_win_get_buf(sp.head.win))
    assert.equal(sp.base.buf, vim.api.nvim_win_get_buf(sp.base.win))
    assert.truthy(vim.api.nvim_win_get_position(sp.base.win)[2] < vim.api.nvim_win_get_position(sp.head.win)[2])
    assert.truthy(vim.wo[sp.base.win].scrollbind and vim.wo[sp.head.win].cursorbind)
    local nl = #vim.api.nvim_buf_get_lines(sp.base.buf, 0, -1, false)
    assert.equal(nl, #vim.api.nvim_buf_get_lines(sp.head.buf, 0, -1, false))
    assert.truthy(nl < unified)
    local fills = 0
    for _, r in ipairs(sp.base.model.rows) do if r.kind == "fill" then fills = fills + 1 end end
    assert.truthy(fills > 0, "filler lines on the base side")
  end)

  it("shows a base comment on the left only, padded on the right", function()
    local l = model.find(sp.base.model, path, "base", old)
    local function virt(buf)
      local n, text = 0, {}
      for _, x in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, { l - 1, 0 }, { l - 1, -1 }, { details = true, type = "virt_lines" })) do
        n = n + #x[4].virt_lines
        for _, vl in ipairs(x[4].virt_lines) do for _, c in ipairs(vl) do table.insert(text, c[1]) end end
      end
      return n, table.concat(text)
    end
    local nb, tb = virt(sp.base.buf)
    local nh, th = virt(sp.head.buf)
    assert.truthy(tb:find("on the base side", 1, true))
    assert.falsy(th:find("on the base side", 1, true))
    assert.truthy(nb > 0)
    assert.equal(nb, nh)
  end)

  it("] moves both sides", function()
    vim.api.nvim_set_current_win(sp.head.win)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    keys("]")
    local l = vim.api.nvim_win_get_cursor(sp.head.win)[1]
    assert.equal(sp.head.model.hunks[1], l)
    assert.equal(l, vim.api.nvim_win_get_cursor(sp.base.win)[1])
    vim.api.nvim_set_current_win(sp.base.win)
    keys("]")
    assert.equal(st.model, sp.base.model)
    local l2 = vim.api.nvim_win_get_cursor(sp.base.win)[1]
    assert.truthy(l2 > l and vim.tbl_contains(sp.base.model.hunks, l2))
    keys("j")
    assert.equal(l2 + 1, vim.api.nvim_win_get_cursor(sp.head.win)[1])
  end)

  it("s goes back to one unified window", function()
    keys("s")
    assert.falsy(st.split)
    assert.falsy(vim.api.nvim_win_is_valid(sp.base.win) and vim.api.nvim_win_get_buf(sp.base.win) == sp.base.buf)
    assert.equal(unified, #vim.api.nvim_buf_get_lines(st.buf, 0, -1, false))
    assert.equal(sp.head.buf, st.buf)
    vim.cmd("Purr close")
  end)
end)
