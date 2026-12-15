-- :Purr guide: the prompt, extracting the JSON, and the run with a stub `claude` that replays a stream whose
-- answer is fixtures/demo-guide.json (or a broken one), headless on the demo branch.
local purr = require("purr")
local gen = require("purr.guidegen")
local ask = require("purr.ask")
local store = require("purr.store")
local panel = require("purr.panel")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local SID = "5d2c7a1e-3b4f-4e6a-8c9d-000000000002"

local function read(path) return table.concat(vim.fn.readfile(path), "\n") end
local DEMO = read(root .. "/fixtures/demo-guide.json")
local demo = vim.json.decode(DEMO)

describe("guidegen (pure)", function()
  it("extracts the last ```json block, or bare JSON", function()
    assert.equal('{"a":1}', gen.extract('{"a":1}'))
    assert.equal('{"a":1}', gen.extract('\n  {"a":1}\n'))
    assert.equal('{\n  "a": 1\n}', gen.extract('```json\n{\n  "a": 1\n}\n```'))
    assert.equal('{"b":2}', gen.extract('First try:\n```json\n{"a":1}\n```\nBetter:\n\n```json\n{"b":2}\n```\nDone.'))
    assert.equal(nil, gen.extract("I could not read the diff."))
    assert.equal(nil, gen.extract("```\nnot json\n```"))
    assert.equal(nil, gen.extract(nil))
  end)

  it("names the guide's target, counts sections and required findings, adds usage", function()
    assert.equal({ kind = "pr", number = 7 }, gen.target_json({ kind = "pr", number = 7, branch = "x" }))
    assert.equal({ kind = "branch", branch = "x" }, gen.target_json({ kind = "branch", branch = "x" }))
    assert.equal({ kind = "changes" }, gen.target_json({ kind = "changes", branch = "x" }))
    assert.equal("2 sections, 1 required finding", gen.counts({ sections = { {}, {} },
      findings = { { severity = "required" }, { severity = "nit" } } }))
    assert.equal("0 sections, 0 required findings", gen.counts({}))
    assert.equal("One.", gen.first_sentence("One. Two."))
    assert.equal("One line", gen.first_sentence("One line\nnext"))
    assert.equal("e.g. this", gen.first_sentence("e.g. this"))
    assert.equal({ input = 3, cached = 1, output = 5, cost = 0.5, turns = 4 },
      gen.add_usage({ input = 1, cached = 1, output = 2, cost = 0.5, turns = 1 }, { input = 2, cached = 0, output = 3, turns = 3 }))
  end)

  it("asks for a fix with the error list", function()
    assert.equal("purr could not use that guide:\n- a: x\n- b: y\n\n"
      .. "Fix every error and answer again with the whole guide JSON only, in one ```json block.",
      gen.retry_prompt({ "a: x", "b: y" }))
  end)

  it("a PR prompt has the title, description, base and head", function()
    local p = gen.prompt({ target = { kind = "pr", number = 7, title = "Members", body = "Adds members.\n",
      author = "dev", url = "https://example.com/pr/7", base = "aaaaaaaaaaaaaaaa", baseRef = "origin/main",
      branch = "feature/m", headOid = "bbbbbbbbbbbbbbbb" }, files = {}, diff_path = "/x/diff.patch",
      instructions = "GUIDE", model = "opus" })
    for _, s in ipairs({ "Under review: Pull request #7: Members\n", "\nAuthor: dev\n",
      "\nBase: origin/main (aaaaaaaaaaaa) → head: feature/m (bbbbbbbbbbbb)\n",
      "\n<description>\nAdds members.\n</description>\n", "(whole diff: /x/diff.patch)",
      '"target": {"kind": "pr", "number": 7}, "head": "bbbbbbbbbbbbbbbb", "by": "claude opus / :Purr guide"',
      "<instructions>\nGUIDE\n</instructions>" }) do
      assert.truthy(p:find(s, 1, true), s)
    end
  end)

  it("runs claude read-only like a chat, with more turns and its own rules", function()
    local a = gen.RULES and ask.args({ model = "opus", max_turns = gen.MAX_TURNS, rules = gen.RULES })
    local s = table.concat(a, " ")
    for _, flag in ipairs({ "--model opus", "--max-turns 40", "--tools Read,Grep,Glob", "--setting-sources user",
      "--strict-mcp-config", "--disable-slash-commands" }) do
      assert.truthy(s:find(flag, 1, true), flag)
    end
    assert.equal(gen.RULES, a[#a])
  end)

  it("reads the instructions from the runtimepath: the skill's guide.md", function()
    assert.equal(read(root .. "/skills/purr-guide/guide.md"), gen.instructions())
  end)
end)

-- The demo branch, checked out, with a stub claude that logs its arguments, cwd and stdin and replays
-- stream.<n> (else stream), or hangs after two lines.
local dir = vim.fn.tempname()
assert(vim.system({ root .. "/fixtures/make-demo-repo.sh", dir }):wait().code == 0)
dir = vim.fn.resolve(dir)
assert(vim.system({ "git", "checkout", "-q", "feature/notebook-members" }, { cwd = dir }):wait().code == 0)
local key = "branch-feature-notebook-members"
local stub_dir = vim.fn.tempname()
vim.fn.mkdir(stub_dir, "p")
local stub = stub_dir .. "/claude"
vim.fn.writefile({
  "#!/bin/bash",
  "d=" .. vim.fn.shellescape(stub_dir),
  "n=$(( $(cat \"$d/n\" 2>/dev/null || echo 0) + 1 )); echo $n > \"$d/n\"",
  "printf '%s\\n' \"$@\" > \"$d/args.$n\"; pwd > \"$d/cwd.$n\"; cat > \"$d/stdin.$n\"",
  "f=\"$d/stream.$n\"; [ -f \"$f\" ] || f=\"$d/stream\"",
  "if [ -f \"$d/hang\" ]; then head -n 2 \"$f\"; exec sleep 30; fi",
  "cat \"$f\"",
}, stub)
vim.fn.setfperm(stub, "rwxr-xr-x")
local function calls() return tonumber(vim.trim(read(stub_dir .. "/n"))) end
local function args(n) return vim.fn.readfile(("%s/args.%d"):format(stub_dir, n)) end
local function stdin(n) return read(("%s/stdin.%d"):format(stub_dir, n)) end
local function idle() return vim.wait(5000, function() return gen.run == nil end, 10) end
local function golden(name, text)
  local path = root .. "/tests/golden/" .. name
  if os.getenv("PURR_GOLDEN") then vim.fn.writefile(vim.split(text, "\n"), path) end
  assert.equal(read(path), text, name)
end

--- A recorded-style stream: init, one Read, the answer, the result.
local function stream(answer)
  local function j(v) return vim.json.encode(v) end
  return {
    j({ type = "system", subtype = "init", cwd = dir, session_id = SID, tools = { "Glob", "Grep", "Read" } }),
    j({ type = "assistant", session_id = SID, message = { content = {
      { type = "tool_use", id = "t1", name = "Read", input = { file_path = dir .. "/app/authz.py" } } } } }),
    j({ type = "assistant", session_id = SID, message = { content = { { type = "text", text = answer } } } }),
    j({ type = "result", subtype = "success", is_error = false, result = answer, session_id = SID, num_turns = 6,
      usage = { input_tokens = 1000, cache_read_input_tokens = 500, output_tokens = 800 }, total_cost_usd = 0.25 }),
  }
end
local function fenced(text) return "Here is the guide.\n\n```json\n" .. text .. "\n```" end
local function with(change)
  local g = vim.deepcopy(demo)
  change(g)
  return vim.json.encode(g)
end
local GOOD = fenced(DEMO)
local BAD = fenced(with(function(g) g.findings[1].file = "app/nope.py" end))
--- Next calls replay these answers, in order.
local function answers(list)
  local n = calls and vim.fn.filereadable(stub_dir .. "/n") == 1 and calls() or 0
  for i, a in ipairs(list) do vim.fn.writefile(stream(a), ("%s/stream.%d"):format(stub_dir, n + i)) end
end

local notes = {}
local notify = purr.notify
purr.notify = function(msg, level) table.insert(notes, { msg = msg, level = level }) end
local confirm = vim.fn.confirm
local confirmed = {}
local confirm_answer = 2
vim.fn.confirm = function(msg) table.insert(confirmed, msg); return confirm_answer end

vim.cmd("runtime plugin/purr.lua")
vim.cmd("Purr close")
purr.setup({ claude = stub })
vim.o.columns, vim.o.lines = 200, 50
vim.cmd("silent! tabonly")
vim.cmd("silent! only")
vim.cmd("enew")
vim.fn.chdir(dir)
vim.cmd("Purr")
local gpath = store.dir(dir, key) .. "/guide.json"
local rejected = store.dir(dir, key) .. "/guide.rejected.json"

describe(":Purr guide", function()
  it("needs no guide and completes models", function()
    assert.falsy(purr.session.guide)
    assert.equal({ "sonnet" }, purr.complete("s", "Purr guide s"))
    assert.contains(purr.complete("gu", "Purr gu"), "guide")
  end)

  it("writes guide.json in the background, refreshes the review in place and says so", function()
    answers({ GOOD })
    local code_win = vim.api.nvim_get_current_win()
    vim.cmd("edit " .. dir .. "/app/authz.py")
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    local buf = vim.api.nvim_get_current_buf()
    notes = {}
    vim.cmd("Purr guide")
    assert.truthy(gen.run, "running")
    assert.matches("guide · ", panel.statusline())
    assert.truthy(idle(), "the run finished")
    assert.equal({}, confirmed)
    assert.equal(1, calls())
    local a = args(1)
    assert.equal(vim.list_slice(ask.args({ model = "opus", max_turns = 40, rules = gen.RULES }), 2), a)
    assert.equal(dir, vim.fn.resolve(vim.trim(read(stub_dir .. "/cwd.1"))))
    -- guide.md is sent whole; the golden file stands it in by name, so editing guide.md needs no new golden
    local instructions = vim.trim(read(root .. "/skills/purr-guide/guide.md"))
    local sent = stdin(1)
    assert.truthy(vim.endswith(sent, "\n<instructions>\n" .. instructions .. "\n</instructions>"), "guide.md at the end")
    golden("guide-prompt.txt", (sent:gsub(vim.pesc(instructions), "[skills/purr-guide/guide.md]")))
    assert.truthy(vim.uv.fs_stat(store.dir(dir, key) .. "/diff.patch"), "diff.patch written")
    assert.equal(demo, vim.json.decode(read(gpath)))
    assert.truthy(purr.session.guide and purr.session.sections, "the session has the sections")
    -- the reader stays where they were
    assert.equal({ code_win, buf, { 3, 0 } }, { vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf(),
      vim.api.nvim_win_get_cursor(0) })
    panel.show("files")
    local tree = table.concat(vim.api.nvim_buf_get_lines(panel.state.pst.tree.buf, 0, -1, false), "\n")
    assert.truthy(tree:find(demo.sections[1].title:sub(1, 20), 1, true), "the panel shows the sections")
    vim.api.nvim_set_current_win(code_win)
    local msg = notes[#notes].msg
    assert.matches("^guide ready: " .. #demo.sections .. " sections, 2 required findings · tokens: 1,500 in", msg)
    assert.truthy(msg:find("\nNotebook reads move from the old owner-plus-shared_with rule to explicit membership: "
      .. "a new notebook_members table, a can_read policy (members and team admins), and handlers that call it.", 1, true)
      and not msg:find("legacy", 1, true), msg)
    assert.matches("not found on PATH", (function()
      purr.setup({ claude = stub_dir .. "/no-such-claude" })
      vim.cmd("Purr guide")
      purr.setup({ claude = stub })
      return notes[#notes].msg
    end)())
    assert.equal(1, calls())
  end)

  it("logs each step in a progress window under the panel; q hides it, show_progress brings it back", function()
    local w = gen.progress_win()
    assert.truthy(w, "opened when the guide started")
    assert.equal(vim.fn.win_screenpos(panel.win())[2], vim.fn.win_screenpos(w)[2], "under the panel")
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false)
    assert.matches("^guide ready · opus · %d+:%d%d$", lines[1])
    local log = vim.tbl_map(function(l) return (l:gsub("^%d%d:%d%d:%d%d  ", "")) end, vim.list_slice(lines, 3))
    assert.equal({ "started with opus", "Read app/authz.py", "› Here is the guide.", "writing the guide JSON" },
      vim.list_slice(log, 1, 4))
    assert.matches("^guide ready: %d+ sections, 2 required findings · tokens: 1,500 in", log[5])
    assert.equal(5, #log, "the guide JSON is not in the log")
    vim.api.nvim_win_call(w, function() vim.cmd("normal q") end)
    assert.falsy(gen.progress_win())
    assert.falsy(vim.api.nvim_win_is_valid(w))
    gen.show_progress()
    assert.truthy(gen.progress_win())
    gen.hide_progress()
  end)

  it("keeps an existing guide when the confirm says no", function()
    confirmed, confirm_answer = {}, 2
    vim.cmd("Purr guide")
    assert.equal(1, #confirmed)
    assert.matches("guide.json exists", confirmed[1])
    assert.equal({ nil, 1 }, { gen.run, calls() })
    assert.equal(demo, vim.json.decode(read(gpath)))
  end)

  it("an invalid answer is sent back once, with its errors, and the fix lands", function()
    confirmed, confirm_answer = {}, 1
    local second = fenced(with(function(g) g.summary = "The second guide." end))
    answers({ BAD, second })
    vim.cmd("Purr guide sonnet")
    assert.truthy(idle())
    assert.equal(3, calls())
    assert.equal("sonnet", args(2)[vim.fn.index(args(2), "--model") + 2])
    assert.equal(-1, vim.fn.index(args(2), "--resume"))
    assert.equal(SID, args(3)[vim.fn.index(args(3), "--resume") + 2])
    assert.matches("^purr could not use that guide:\n%- findings%[0%]%.file: app/nope%.py is not in the diff", stdin(3))
    assert.equal("The second guide.", vim.json.decode(read(gpath)).summary)
    assert.equal("The second guide.", purr.session.guide.summary)
    assert.falsy(vim.uv.fs_stat(rejected))
  end)

  it("two invalid answers keep the last in guide.rejected.json and write no guide", function()
    vim.fn.delete(gpath)
    confirmed = {}
    answers({ BAD, "I could not finish the guide." })
    notes = {}
    vim.cmd("Purr guide")
    assert.truthy(idle())
    assert.equal({ 5, {} }, { calls(), confirmed })
    assert.falsy(vim.uv.fs_stat(gpath))
    assert.equal("I could not finish the guide.", read(rejected))
    assert.equal(vim.log.levels.ERROR, notes[#notes].level)
    assert.matches("guide rejected .*no guide JSON in the answer", notes[#notes].msg)
  end)

  it("shows progress in the panel; :Purr guide again offers to stop it", function()
    answers({ GOOD })
    vim.fn.writefile({}, stub_dir .. "/hang")
    vim.cmd("Purr guide")
    assert.truthy(vim.wait(5000, function() return (gen.status() or ""):find("Read app/authz.py", 1, true) ~= nil end, 10),
      gen.status())
    assert.matches("guide · Read app/authz%.py", panel.statusline())
    -- the progress window is open: hidden, :Purr guide shows it again without asking
    assert.truthy(gen.progress_win())
    gen.hide_progress()
    confirmed = {}
    vim.cmd("Purr guide")
    assert.equal({}, confirmed)
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(gen.progress_win()), 0, -1, false)
    assert.matches("guide · Read app/authz%.py · %w+ · %d+:%d%d$", lines[1])
    assert.matches("  Read app/authz%.py$", lines[#lines])
    -- shown: :Purr guide offers to stop it
    confirmed, confirm_answer = {}, 2
    vim.cmd("Purr guide")
    assert.matches("being written with %w+ %(Read app/authz%.py, under a minute%)%. Stop it%?", confirmed[1])
    assert.truthy(gen.run, "still running")
    confirm_answer = 1
    vim.cmd("Purr guide")
    assert.equal(nil, gen.run)
    assert.falsy(panel.statusline():find("guide", 1, true))
    assert.equal("guide stopped", notes[#notes].msg)
    lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(gen.progress_win()), 0, -1, false)
    assert.matches("^guide stopped · ", lines[1])
    assert.matches("  stopped$", lines[#lines])
  end)

  it(":Purr close stops it", function()
    answers({ GOOD })
    vim.cmd("Purr guide")
    assert.truthy(gen.run)
    local proc = gen.run.proc
    vim.cmd("Purr close")
    assert.equal({ nil, nil, nil }, { gen.run, gen.last, gen.progress_win() })
    assert.truthy(vim.wait(5000, function() return proc:is_closing() end, 10), "the process ended")
    vim.fn.delete(stub_dir .. "/hang")
    assert.falsy(vim.uv.fs_stat(gpath), "nothing written")
  end)

  it("needs a review", function()
    notes = {}
    gen.start()
    assert.matches("no review open", notes[#notes].msg)
    purr.notify, vim.fn.confirm = notify, confirm
  end)
end)
