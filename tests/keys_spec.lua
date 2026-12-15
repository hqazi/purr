-- The key prefix: resolve_keys (pure), the mappings with another prefix, which-key, and the `g?` help.
local purr = require("purr")
local ov = require("purr.overlay")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

describe("resolve_keys", function()
  local function resolve(cfg) return purr.resolve_keys(vim.tbl_extend("force", { prefix = "<localleader>" }, cfg)) end
  it("defaults: bare letters after the prefix, <Tab> too, ]] and g? as they are", function()
    local k = purr.resolve_keys(purr.defaults)
    assert.equal({ "<localleader>v", "<localleader><Tab>", "]]", "[n", "g?", "<localleader>H" },
      { k.viewed, k.panel, k.next_hunk, k.prev_comment, k.help, k.collapse_all })
  end)
  it("a custom prefix moves the bare keys, not the full ones", function()
    local k = resolve({ prefix = ",", file_keys = { viewed = "v", panel = "<Tab>", next_hunk = "]]", comment = "<leader>c",
      ask = "gd", overlay = "x" } })
    assert.equal({ ",v", ",<Tab>", "]]", "<leader>c", "gd", ",x" }, { k.viewed, k.panel, k.next_hunk, k.comment, k.ask, k.overlay })
  end)
  it("existing configs keep working: a full key stays as written", function()
    local k = resolve({ prefix = ",", file_keys = { viewed = "<localleader>v", next_hunk = "]]", layout = "<C-s>" } })
    assert.equal({ "<localleader>v", "]]", "<C-s>" }, { k.viewed, k.next_hunk, k.layout })
  end)
  it('"" turns one off, whatever the prefix', function()
    local k = resolve({ prefix = ",", file_keys = { viewed = "", help = false } })
    assert.equal({ "", "" }, { k.viewed, k.help })
  end)
  it("an empty prefix leaves bare letters alone", function()
    assert.equal("v", resolve({ prefix = "", file_keys = { viewed = "v" } }).viewed)
  end)
end)

describe("help_lines", function()
  it("lists each key with what it does, leaves out the ones that are off", function()
    local keys = purr.resolve_keys(vim.tbl_deep_extend("force", purr.defaults, { prefix = ",", file_keys = { viewed = "v", comment = "" } }))
    local text = table.concat(ov.help_lines(keys, { cancel = "<C-c>", history = "H" }), "\n")
    assert.matches(",v%s+mark viewed", text)
    assert.matches("%]%]%s+next change", text)
    assert.matches("g%?%s+this list", text)
    assert.matches("<C%-c>%s+stop the answer", text)
    assert.matches("In the panel", text)
    assert.falsy(text:find("comment on the line", 1, true), "an off key is not listed")
  end)
  it("every file key has a line in the help", function()
    local seen = {}
    for _, d in ipairs(ov.key_desc) do seen[d[1]] = true end
    for action in pairs(purr.defaults.file_keys) do assert.truthy(seen[action], action) end
  end)
end)

-- The demo branch, reviewed with the prefix ",".
local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
assert(vim.system({ "git", "checkout", "-q", "feature/notebook-members" }, { cwd = dir }):wait().code == 0)
vim.cmd("runtime plugin/purr.lua")
local notify = vim.notify
vim.notify = function() end
local added = {}
package.loaded["which-key"] = { add = function(spec) table.insert(added, spec) end }
purr.setup({ prefix = ",", guide = false })
local cwd = vim.fn.getcwd()
vim.fn.chdir(dir)
vim.cmd("Purr")
vim.fn.chdir(cwd)

local function map(buf, lhs) return vim.api.nvim_buf_call(buf, function() return vim.fn.maparg(lhs, "n", false, true) end) end

describe("with prefix = ','", function()
  local code = vim.api.nvim_get_current_buf()
  it("the keys are on the prefix and not on <localleader>", function()
    assert.equal({ "purr: viewed", "purr: panel", "purr: comment" },
      { map(code, ",v").desc, map(code, ",<Tab>").desc, map(code, ",c").desc })
    assert.equal({ 0, 0 }, { map(code, "\\v").buffer or 0, map(code, "\\c").buffer or 0 })
    assert.equal("purr: next hunk", map(code, "]]").desc)
  end)

  it("a bare <Tab> is not mapped on code, and still cycles the panel and the chat", function()
    assert.equal(0, map(code, "<Tab>").buffer or 0)
    local panel = require("purr.panel")
    local pbuf = vim.api.nvim_win_get_buf(panel.win())
    assert.equal("purr: next panel view", map(pbuf, "<Tab>").desc)
    local ask = require("purr.ask")
    for _, b in ipairs({ ask.buf(), ask.input_buf() }) do
      assert.equal({ "purr: next panel view", "purr: the keys" }, { map(b, "<Tab>").desc, map(b, "g?").desc })
    end
  end)

  it("which-key gets the prefix as the group purr on the buffer", function()
    assert.contains(added, { { ",", group = "purr", buffer = code } })
  end)

  it("g? opens a float with every action, q closes it; the panel has g? too", function()
    local before = #vim.api.nvim_list_wins()
    vim.api.nvim_feedkeys("g?", "mx", false)
    local float = vim.api.nvim_get_current_win()
    assert.equal("editor", vim.api.nvim_win_get_config(float).relative)
    local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(float), 0, -1, false), "\n")
    for _, d in ipairs(ov.key_desc) do assert.truthy(text:find(d[2], 1, true), d[1]) end
    assert.matches(",v", text)
    assert.falsy(text:find("<localleader>", 1, true))
    vim.api.nvim_feedkeys("q", "mx", false)
    assert.equal(before, #vim.api.nvim_list_wins())
    local pbuf = vim.api.nvim_win_get_buf(require("purr.panel").win())
    assert.equal("purr: the keys", map(pbuf, "g?").desc)
  end)

  it(":Purr close takes the keys off again", function()
    vim.cmd("Purr close")
    assert.equal(0, map(code, ",v").buffer or 0)
  end)
end)

vim.notify = notify
package.loaded["which-key"] = nil
purr.setup({})
