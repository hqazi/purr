-- Skills, README and :help purr: what they name exists, keys and subcommands
-- do not drift from the code.
local purr = require("purr")
local guide = require("purr.guide")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

local function read(p) return table.concat(vim.fn.readfile(root .. "/" .. p), "\n") end
local cli = read("lua/purr/cli.lua")
local cli_cmds = {}
for c in cli:gmatch("function commands%.(%w+)") do cli_cmds[c] = true end
-- commands the bash wrapper handles itself (a `case` arm in bin/purr)
for c in read("bin/purr"):gmatch("\n  (%l+)%)\n") do cli_cmds[c] = true end
local subs = {}
for _, s in ipairs(purr.subcommands) do subs[s] = true end

local function key_values()
  local out = {}
  for _, t in ipairs({ purr.defaults.keys, purr.resolve_keys(purr.defaults) }) do
    for _, v in pairs(t) do table.insert(out, v) end
  end
  return out
end

describe("skills", function()
  for _, name in ipairs({ "purr-guide", "purr-address" }) do
    local text = read("skills/" .. name .. "/SKILL.md")
    it(name .. ": front matter names the skill", function()
      assert.equal(name, text:match("^%-%-%-\nname: ([%w-]+)\n"))
      assert.truthy(text:match("\ndescription: [^\n]+\n%-%-%-\n"))
    end)
    it(name .. ": every purr and :Purr command it names exists", function()
      for c in text:gmatch("`purr (%l+)") do assert.truthy(cli_cmds[c], "purr " .. c) end
      for c in text:gmatch(":Purr (%l+)") do
        assert.truthy(subs[c] or c == "refresh", ":Purr " .. c)
      end
      for p in text:gmatch("%.purr/<key>/([%w._]+)") do
        assert.truthy(vim.tbl_contains({ "guide.json", "review.json", "comments.md", "target.json" }, p), p)
      end
    end)
  end
  it("purr-guide: guide.md's example guide.json is valid, sections ordered by risk, numbered by flow", function()
    local text = read("skills/purr-guide/guide.md")
    local json = text:match("```json\n(.-)\n```")
    local g = vim.json.decode(json)
    -- it is in the shorthand purr guide expands: hunk ids, no version, target or head
    local files, seen = {}, {}
    for _, sc in ipairs(g.sections) do
      for _, h in ipairs(sc.hunks) do
        local path = h:gsub("#%d+$", "")
        if not seen[path] then
          seen[path] = true
          table.insert(files, { path = path, old_path = path, status = "modified", hunks = {
            { base = { start = 1, count = 3 }, head = { start = 1, count = 4 } },
            { base = { start = 20, count = 3 }, head = { start = 21, count = 4 } },
            { base = { start = 40, count = 3 }, head = { start = 42, count = 4 } } } })
        end
      end
    end
    local x, xerrs = guide.expand(g, { kind = "branch", branch = "feature/members" }, files)
    assert.equal({}, xerrs)
    assert.equal({ errors = {}, warnings = {} }, guide.validate(x))
    assert.equal({ 2, 1, 3, 4 }, vim.tbl_map(function(s) return s.n end, g.sections))
    assert.truthy(text:find("routes → handlers → logic → data", 1, true))
    -- :Purr guide sends guide.md to an agent without a shell: no commands in it
    assert.falsy(text:find("`purr %l") or text:find("`git ") or text:find("`gh "))
  end)
  it("purr-guide: SKILL.md runs the commands and points to guide.md", function()
    local text = read("skills/purr-guide/SKILL.md")
    assert.truthy(text:find("(guide.md)", 1, true))
    assert.falsy(text:find("```json", 1, true), "the JSON shape lives in guide.md only")
    for _, c in ipairs({ "purr context", "purr guide <target>", "--merge", "gh pr view", "git show" }) do
      assert.truthy(text:find(c, 1, true), c)
    end
  end)
  it("purr-address: comments, resolve, reply", function()
    local text = read("skills/purr-address/SKILL.md")
    assert.truthy(text:find("purr comments", 1, true) and text:find('purr resolve <id> "', 1, true)
      and text:find('purr reply <id> "', 1, true))
  end)
end)

describe("docs drift", function()
  local help, readme = read("doc/purr.txt"), read("README.md")
  local help_words, readme_ticks = {}, {}
  for w in help:gmatch("%S+") do help_words[w] = true end
  for w in readme:gsub("```.-```", ""):gmatch("`([^`]+)`") do
    readme_ticks[w] = true
    for part in w:gmatch("%S+") do readme_ticks[part] = true end
  end
  it("every default key is in :help purr and the README", function()
    for _, k in ipairs(key_values()) do
      assert.truthy(help_words[k], "help: " .. k)
      assert.truthy(readme_ticks[k], "README: " .. k)
    end
  end)
  it("every subcommand is in :help purr and the README", function()
    for _, s in ipairs(purr.subcommands) do
      assert.truthy(help:find(":Purr " .. s, 1, true) or help:find("Purr " .. s, 1, true), "help: " .. s)
      assert.truthy(readme:find("Purr " .. s, 1, true), "README: " .. s)
    end
  end)
  it("every bin/purr command is in :help purr and the README", function()
    for c in pairs(cli_cmds) do
      assert.truthy(help:find("purr " .. c, 1, true), "help: purr " .. c)
      assert.truthy(readme:find("purr " .. c, 1, true), "README: purr " .. c)
    end
  end)
  it(":help purr has tags and builds", function()
    local d = vim.fn.tempname()
    vim.fn.mkdir(d .. "/doc", "p")
    vim.fn.writefile(vim.fn.readfile(root .. "/doc/purr.txt"), d .. "/doc/purr.txt")
    vim.cmd("helptags " .. d .. "/doc")
    local tags = table.concat(vim.fn.readfile(d .. "/doc/tags"), "\n")
    for _, t in ipairs({ "purr", ":Purr", "purr-panel", "purr-real-files", "purr-layout", ":Purr-layout", "purr-file-keys" }) do
      assert.truthy(tags:find("^" .. vim.pesc(t) .. "\t") or tags:find("\n" .. vim.pesc(t) .. "\t"), t)
    end
    vim.fn.delete(d, "rf")
  end)
end)
