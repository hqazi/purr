-- Chats: prompt, command line, stream parser, and the flow with a
-- stub `claude` in real files and the diff tab, headless on the demo branch.
local purr = require("purr")
local ask = require("purr.ask")
local store = require("purr.store")
local panel = require("purr.panel")
local dv = require("purr.diffview")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local FIXTURE = root .. "/fixtures/chat-stream.jsonl"
local SID = "0b9c5e2a-7d1f-4c3e-9a6b-000000000001"
local ANSWER = "Search no longer filters: `search_notebooks` returns every row of `repo.search` "
  .. "(app/handlers/notebooks.py:28).\n\nFilter with `authz.can_read` before building the list."

local function read(path) return table.concat(vim.fn.readfile(path), "\n") end
local function after(a, flag) return a[vim.fn.index(a, flag) + 2] end -- index() is 0-based

describe("ask (pure)", function()
  it("runs claude read-only, with user settings only, fresh or resumed", function()
    local a = ask.args({ model = "sonnet" })
    local s = table.concat(a, " ")
    assert.equal("claude", a[1])
    for _, flag in ipairs({ "-p", "--output-format stream-json", "--verbose", "--include-partial-messages",
      "--model sonnet", "--max-turns 8", "--tools Read,Grep,Glob", "--setting-sources user",
      "--strict-mcp-config", "--disable-slash-commands", "--append-system-prompt" }) do
      assert.truthy(s:find(flag, 1, true), flag)
    end
    assert.equal(ask.RULES, a[#a])
    assert.falsy(s:find("--resume", 1, true))
    a = ask.args({ model = "opus", resume = "abc", cmd = "/x/claude" })
    assert.equal({ "/x/claude", "--resume", "abc" }, { a[1], a[#a - 1], a[#a] })
    assert.equal("opus", after(a, "--model"))
  end)

  it("parses the stream: session, tool call, streamed text, result; however stdout is split", function()
    local data = read(FIXTURE) .. "\n"
    local function run(step)
      local p, events = ask.parser(), {}
      for i = 1, #data, step do vim.list_extend(events, p.feed(data:sub(i, i + step - 1))) end
      vim.list_extend(events, p.finish())
      return events
    end
    local events = run(#data)
    assert.equal({ kind = "session", id = SID }, events[1])
    assert.equal("Read app/authz.py", ask.tool_text(events[2], "/demo"))
    local text = {}
    for _, e in ipairs(events) do if e.kind == "text" then table.insert(text, e.text) end end
    assert.equal(ANSWER, table.concat(text))
    local res = events[#events]
    assert.equal({ "result", SID, 2 }, { res.kind, res.session_id, res.turns })
    assert.equal("tokens: 8,412 in (5,000 cached) · 96 out · $0.0123 · 2 turns", ask.usage_text(ask.usage(res)))
    assert.equal(events, run(7))
  end)

  it("separates text blocks, reports errors, prefers the per-run cost", function()
    local function j(v) return vim.json.encode(v) .. "\n" end
    local function delta(t) return j({ type = "stream_event", event = { type = "content_block_delta", delta = { type = "text_delta", text = t } } }) end
    local start = j({ type = "stream_event", event = { type = "content_block_start", content_block = { type = "text", text = "" } } })
    local ev = ask.parser().feed(start .. delta("one") .. "not json\n" .. start .. delta("two"))
    assert.equal({ "one", "\n\ntwo" }, vim.tbl_map(function(e) return e.text end, ev))
    ev = ask.parser().feed(j({ type = "result", is_error = true, errors = { "Reached maximum number of turns (8)" },
      num_turns = 9, usage = { input_tokens = 5, output_tokens = 1 } }))
    assert.equal("Reached maximum number of turns (8)", ev[1].error)
    ev = ask.parser().feed(j({ type = "result", total_cost_usd = 0.04,
      model_usage_since_last_result = { a = { costUSD = 0.004 }, b = { costUSD = 0.001 } } }))
    assert.equal(0.005, ev[1].cost)
  end)

  it("puts the open comments on the anchored lines in the prompt, nothing else", function()
    local a = { file = "x.lua", startLine = 3, endLine = 4, side = "head" }
    local _, cs = ask.on_anchor(nil, {
      { id = "c1", file = "x.lua", line = 4, side = "head", type = "issue", body = "on it", status = "open" },
      { id = "c2", file = "x.lua", line = 9, side = "head", body = "elsewhere", status = "open" },
      { id = "c3", file = "x.lua", line = 3, side = "base", body = "other side", status = "open" },
      { id = "c4", file = "x.lua", line = 3, side = "head", body = "done", status = "resolved" },
      { id = "c5", file = "x.lua", fileLevel = true, body = "file" } }, a)
    assert.equal({ "c1" }, vim.tbl_map(function(c) return c.id end, cs))
    local p = ask.prompt({ target = { kind = "pr", number = 7, title = "T" }, findings = {}, comments = cs,
      anchor = a, selection = { "x", "y" }, question = "q" })
    assert.equal(table.concat({ "Under review: Pull request #7: T", "", "The reviewer's comments on these lines:",
      "- c1 issue at x.lua:4: on it", "", "Selected code: x.lua:3-4", "```", "3  x", "4  y", "```", "", "Question: q" }, "\n"), p)
  end)

  it("renders a transcript and reads the question under the last You", function()
    local t = { messages = {
      { role = "user", text = "q1" },
      { role = "assistant", model = "sonnet", text = "a1\na2", usage = { input = 1, cached = 0, output = 2 } },
      { role = "user", text = "q2" },
      { role = "assistant", model = "opus", text = "", note = "cancelled" },
    } }
    assert.equal({ "## You", "q1", "", "## Claude · sonnet", "a1", "a2", "", "_tokens: 1 in (0 cached) · 2 out_", "",
      "## You", "q2", "", "## Claude · opus", "", "_(cancelled)_", "", "## You", "" }, ask.render(t))
    assert.equal({ "## You", "q", "", "## Claude · opus", "so far" },
      ask.render({ messages = { { role = "user", text = "q" } } }, "opus", "so far"))
    assert.equal("next\nquestion", ask.input({ "## You", "old", "## Claude", "x", "## You", "", "next", "question", "" }))
  end)
end)

-- The demo branch, checked out, with a stub claude that logs its arguments,
-- cwd and stdin and replays the stream (or hangs after the init line).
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
  "if [ -f \"$d/hang\" ]; then head -n 1 " .. vim.fn.shellescape(FIXTURE) .. "; exec sleep 30; fi",
  "cat " .. vim.fn.shellescape(FIXTURE),
}, stub)
vim.fn.setfperm(stub, "rwxr-xr-x")
local function calls() return tonumber(vim.trim(read(stub_dir .. "/n"))) end
local function args(n) return vim.fn.readfile(("%s/args.%d"):format(stub_dir, n)) end
local function stdin(n) return read(("%s/stdin.%d"):format(stub_dir, n)) end
local function idle() return vim.wait(5000, function() return next(ask.runs) == nil end, 10) end
local function chat() return vim.api.nvim_buf_get_lines(ask.buf(), 0, -1, false) end
local function golden(name, text)
  local path = root .. "/tests/golden/" .. name
  if os.getenv("PURR_GOLDEN") then vim.fn.writefile(vim.split(text, "\n"), path) end
  assert.equal(read(path), text, name)
end
local function marks(b)
  local out = {}
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(b, ask.ns, 0, -1, { details = true })) do
    table.insert(out, { m[2] + 1, m[4].sign_text and vim.trim(m[4].sign_text), m[4].virt_text[1][1] })
  end
  return out
end

local notes = {}
local notify = purr.notify
purr.notify = function(msg, level) table.insert(notes, { msg = msg, level = level }) end
vim.cmd("runtime plugin/purr.lua")
vim.cmd("Purr close")
purr.setup({ claude = stub })
vim.o.columns, vim.o.lines = 200, 50
vim.cmd("silent! only")
vim.cmd("enew")

local function start()
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(dir)
  vim.cmd("Purr")
  vim.fn.chdir(cwd)
end
local function edit(file, line)
  vim.cmd("edit " .. dir .. "/" .. file)
  vim.api.nvim_win_set_cursor(0, { line, 0 })
  return vim.api.nvim_get_current_buf()
end

describe("chat in real files", function()
  start()
  local code_win = vim.api.nvim_get_current_win()
  local code

  it("refuses buffers outside the review", function()
    notes = {}
    vim.cmd("edit " .. dir .. "/README.md")
    vim.cmd("Purr ask hi")
    assert.matches("not a file of this review", notes[1].msg)
  end)

  it(":[range]Purr ask streams a fresh session's answer into the panel's chat view", function()
    code = edit("app/handlers/notebooks.py", 1)
    vim.cmd("26,29Purr ask Why does search no longer filter?")
    assert.equal("chat", panel.state.view)
    assert.equal(panel.win(), vim.api.nvim_get_current_win())
    assert.truthy(vim.b.purr_chat)
    assert.truthy(idle(), "the run finished")
    assert.equal(1, calls())
    local a = args(1)
    assert.equal(-1, vim.fn.index(a, "--resume"))
    assert.equal(vim.list_slice(ask.args({ model = "sonnet" }), 2), a)
    assert.equal(dir, vim.fn.resolve(vim.trim(read(stub_dir .. "/cwd.1"))))
    golden("ask-prompt.txt", stdin(1))
    local l = chat()
    assert.equal({ "T1 · app/handlers/notebooks.py:26-29 · :w sends", "", "## You",
      "Why does search no longer filter?", "", "## Claude · sonnet" }, vim.list_slice(l, 1, 6))
    assert.equal(vim.split(ANSWER, "\n"), vim.list_slice(l, 7, 9))
    assert.equal({ "_tokens: 8,412 in (5,000 cached) · 96 out · $0.0123 · 2 turns_", "", "## You", "" },
      vim.list_slice(l, #l - 3))
    assert.matches("T1 answered", notes[#notes].msg)
    local t = store.read_threads(dir, key)[1]
    assert.equal({ "T1", SID, "sonnet", 2, ANSWER }, { t.id, t.sessionId, t.model, #t.messages, t.messages[2].text })
    assert.equal({ file = "app/handlers/notebooks.py", startLine = 26, endLine = 29, side = "head" }, t.anchor)
    assert.equal({ { 26, "?", " T1 chat: Why does search no longer filter?" } }, marks(code))
  end)

  it("a follow-up typed under ## You and :w resumes the thread's session", function()
    vim.api.nvim_buf_set_lines(0, -2, -1, false, { "And the fix?" })
    vim.cmd("write")
    assert.truthy(idle())
    assert.equal(2, calls())
    assert.equal(SID, after(args(2), "--resume"))
    assert.equal("And the fix?", stdin(2))
    assert.equal(4, #store.read_threads(dir, key)[1].messages)
  end)

  it("<leader>rA on a covered line reopens the thread with the strong model", function()
    vim.api.nvim_set_current_win(code_win)
    vim.api.nvim_win_set_cursor(0, { 28, 0 })
    vim.cmd("stopinsert")
    require("purr.overlay").key_actions.ask_strong()
    vim.cmd("stopinsert")
    vim.api.nvim_buf_set_lines(0, -2, -1, false, { "One word?" })
    vim.cmd("write")
    assert.truthy(idle())
    assert.equal({ "opus", SID }, { after(args(3), "--model"), after(args(3), "--resume") })
    assert.truthy(vim.tbl_contains(chat(), "## Claude · opus"))
  end)

  it("<C-c> cancels a running answer; the question and session are kept", function()
    vim.fn.writefile({}, stub_dir .. "/hang")
    vim.api.nvim_set_current_win(code_win)
    edit("app/authz.py", 8)
    vim.cmd("Purr ask Slow one?")
    vim.wait(2000, function() return ask.runs.T2 and purr.session.threads[2].sessionId ~= nil end, 10)
    assert.truthy(ask.runs.T2, "running")
    assert.falsy(vim.bo[ask.buf()].modifiable)
    assert.matches("<C%-c> stops", chat()[1])
    vim.api.nvim_feedkeys(vim.keycode("<C-c>"), "x", false)
    assert.truthy(idle(), "stopped")
    vim.fn.delete(stub_dir .. "/hang")
    local t = store.read_threads(dir, key)[2]
    assert.equal({ "T2", "Slow one?", "cancelled", SID }, { t.id, t.messages[1].text, t.messages[2].note, t.sessionId })
    assert.equal("_(cancelled)_", chat()[#chat() - 3])
  end)

  it(":Purr threads lists the chats; :Purr chat toggles the panel", function()
    vim.cmd("Purr threads")
    local qf = vim.fn.getqflist({ title = 0, items = 0 })
    assert.equal(ask.LIST_TITLE, qf.title)
    assert.equal({ "T1  Why does search no longer filter?", "T2  Slow one?" },
      vim.tbl_map(function(i) return i.text end, qf.items))
    vim.cmd("cclose")
    vim.cmd("Purr chat")
    assert.falsy(panel.win())
    vim.cmd("Purr chat")
    assert.equal("chat", panel.state.view)
    assert.equal("T2", ask.shown)
  end)

  it("reports a missing claude", function()
    purr.setup({ claude = stub_dir .. "/no-such-claude" })
    notes = {}
    vim.api.nvim_set_current_win(code_win)
    edit("app/authz.py", 2)
    vim.cmd("Purr ask hi")
    assert.matches("not found on PATH", notes[#notes].msg)
    purr.setup({ claude = stub })
  end)
end)

describe("chat in the diff tab, with a guide", function()
  vim.cmd("stopinsert")
  vim.cmd("Purr close")
  vim.fn.writefile(vim.fn.readfile(root .. "/fixtures/demo-guide.json"), store.dir(dir, key) .. "/guide.json")
  vim.cmd("silent! only")
  vim.cmd("enew")
  start()
  vim.cmd("Purr diff")
  local st = dv.state

  it("marks saved threads on their diff line", function()
    local l = require("purr.model").find(st.model, "app/handlers/notebooks.py", "head", 26)
    assert.equal({ l, "?", " T1 chat: Why does search no longer filter?" }, marks(st.buf)[1])
  end)

  it("a on a diff line opens a split right of the diff; the first prompt has the guide", function()
    local l = require("purr.model").find(st.model, "app/handlers/notebooks.py", "head", 27)
    vim.api.nvim_set_current_win(dv.center_win(st))
    vim.api.nvim_win_set_cursor(0, { l, 0 })
    vim.cmd("normal a")
    vim.cmd("stopinsert")
    assert.equal(ask.diff_win(), vim.api.nvim_get_current_win())
    assert.equal(st.tab, vim.api.nvim_get_current_tabpage())
    assert.equal("T1", ask.shown) -- the thread covering line 27
    -- a new anchor: line 28 only, typed question
    vim.api.nvim_set_current_win(dv.center_win(st))
    l = require("purr.model").find(st.model, "app/handlers/notebooks.py", "head", 28)
    vim.api.nvim_win_set_cursor(0, { l, 0 })
    vim.cmd(l .. "," .. l .. "Purr ask Is this filtered?")
    assert.truthy(idle())
    assert.equal("T3", ask.shown)
    golden("ask-prompt-guide.txt", stdin(calls()))
    assert.equal(-1, vim.fn.index(args(calls()), "--resume"))
  end)

  it("<Tab> in the diff hides and shows the chat split", function()
    vim.api.nvim_set_current_win(dv.center_win(st))
    vim.cmd("Purr chat")
    assert.falsy(ask.diff_win())
    vim.cmd("Purr chat")
    assert.truthy(ask.diff_win())
  end)

  it("a in the comment float asks about the finding", function()
    vim.api.nvim_set_current_win(dv.center_win(st))
    local l = require("purr.model").find(st.model, "app/handlers/notebooks.py", "head", 29)
    vim.api.nvim_win_set_cursor(0, { l, 0 })
    local w = require("purr.comments").show(l)
    assert.truthy(w, "float")
    vim.api.nvim_feedkeys("a", "x", false)
    vim.cmd("stopinsert")
    assert.equal("T4", ask.shown)
    assert.equal({ file = "app/handlers/notebooks.py", startLine = 27, endLine = 29, side = "head" },
      purr.session.threads[4].anchor)
  end)

  it(":Purr close stops the chat", function()
    vim.cmd("Purr close")
    assert.equal({ nil, nil }, { ask.shown, next(ask.runs) })
    purr.notify = notify
  end)
end)
