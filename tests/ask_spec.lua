-- Chats: prompt, command line, stream parser, and the flow with a
-- stub `claude` in real files and the diff tab, headless on the demo branch.
local purr = require("purr")
local ask = require("purr.ask")
local store = require("purr.store")
local panel = require("purr.panel")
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

  it("puts the files changed and the diff hunks on the anchored lines in the prompt", function()
    local f = { path = "x.lua", old_path = "x.lua", status = "modified", added = 1, removed = 1, hunks = {
      { base = { start = 1, count = 2 }, head = { start = 1, count = 2 }, header = "", lines = { " a", "-b", "+B" } },
      { base = { start = 20, count = 3 }, head = { start = 20, count = 1 }, header = "function f()",
        lines = { " c", "-d", "-e" } } } }
    local files = { f, { path = "y.lua", old_path = "old.lua", status = "renamed", added = 0, removed = 0, hunks = {} },
      { path = "z.png", old_path = "z.png", status = "added", binary = true, added = 0, removed = 0, hunks = {} } }
    local a = { file = "x.lua", startLine = 2, endLine = 3, side = "head" }
    assert.equal({ f.hunks[1] }, ask.hunks_on(f, a))
    assert.equal({ f.hunks[2] }, ask.hunks_on(f, { file = "x.lua", startLine = 22, endLine = 22, side = "base" }))
    assert.equal({}, ask.hunks_on(f, { file = "x.lua", startLine = 10, endLine = 12, side = "head" }))
    assert.equal({}, ask.hunks_on(nil, a))
    local p = ask.prompt({ target = { kind = "worktree" }, files = files, anchor = a, selection = { "B", "c" },
      hunks = ask.hunks_on(f, a), question = "q" })
    assert.equal(table.concat({ "Under review: Uncommitted changes", "", "Files changed:",
      "- x.lua (modified, +1 -1)", "- old.lua → y.lua (renamed, +0 -0)", "- z.png (added, binary)", "",
      "Selected code: x.lua:2-3", "```", "2  B", "3  c", "```", "", "The diff on these lines:", "```diff",
      "@@ -1,2 +1,2 @@", " a", "-b", "+B", "```", "", "Question: q" }, "\n"), p)
    p = ask.prompt({ target = { kind = "worktree" }, anchor = a, selection = { "B", "c" }, hunks = {}, question = "q" })
    assert.truthy(p:find("The change does not touch these lines.", 1, true))
    p = ask.prompt({ target = { kind = "worktree" }, files = files, diff_path = ".purr/changes/diff.patch", anchor = a,
      selection = {}, question = "q" })
    assert.truthy(p:find("\nFiles changed (whole diff: .purr/changes/diff.patch):\n", 1, true))
    local many = {}
    for i = 1, ask.MAX_FILES + 2 do many[i] = { path = "f" .. i, status = "added", added = 1, removed = 0 } end
    local l = ask.files_lines(many)
    assert.equal({ ask.MAX_FILES + 1, "- … and 2 more" }, { #l, l[#l] })
  end)

  it("formats usage for a header, the anchored code, and what to draw over a transcript", function()
    assert.equal("96 tokens", ask.usage_short({ input = 90, output = 6 }))
    assert.equal("8.5k tokens · $0.012", ask.usage_short({ input = 8412, output = 96, cost = 0.0123 }))
    assert.equal("12k tokens · <$0.001", ask.usage_short({ input = 12000, output = 0, cost = 0.0002 }))
    local rows, more = ask.snippet({ "    if x:", "\t  y()", "", "    z" }, 7, 3)
    assert.equal({ { { 7, "if x:" }, { 8, "  y()" }, { 9, "" } }, 1 }, { rows, more })
    local t = { messages = {
      { role = "user", text = "q1" },
      { role = "assistant", model = "sonnet", text = "a", usage = { input = 1, output = 2 } },
      { role = "user", text = "q2" },
    } }
    local lines = { "## You", "q1", "## Claude · sonnet", "_› read 3 files, grep 1_", "a", "", "_(no answer)_",
      "## You", "q2", "more", "## Claude · opus", "_› Read x_", "so far" }
    local u = t.messages[2].usage
    assert.equal({ { row = 0, kind = "you" }, { row = 1, kind = "you_text" },
      { row = 2, kind = "claude", model = "sonnet", usage = u }, { row = 3, kind = "tool" }, { row = 6, kind = "note" },
      { row = 7, kind = "you" }, { row = 8, kind = "you_text" }, { row = 9, kind = "you_text" },
      { row = 10, kind = "claude", model = "opus" }, { row = 11, kind = "tool" } }, ask.decorations(lines, t))
  end)

  it("sums up an answer's tools in one line", function()
    assert.equal("", ask.tools_summary(nil))
    assert.equal("read 1 file", ask.tools_summary({ "Read" }))
    assert.equal("read 3 files, grep 1", ask.tools_summary({ "Read", "Grep", "Read", "Read" }))
    assert.equal("grep 2, read 2 files, glob 1", ask.tools_summary({ "Grep", "Read", "Read", "Glob", "Grep" }))
  end)

  it("finds the file reference under the cursor", function()
    local l = "returns every row (app/handlers/notebooks.py:28)."
    local at = l:find("notebooks") - 1
    assert.equal({ "app/handlers/notebooks.py", 28 }, { ask.ref_at(l, at) })
    assert.equal({ "app/handlers/notebooks.py", 28 }, { ask.ref_at(l, l:find(":28") + 1) }, "on the line number")
    assert.equal(nil, ask.ref_at(l, 0), "on a word")
    assert.equal({ "a/b.lua", 3 }, { ask.ref_at("see `a/b.lua:3-9`", 6) })
    assert.equal({ "a/b.lua", 3 }, { ask.ref_at("a/b.lua:3:7", 0) })
    assert.equal({ "a/b.lua", 12 }, { ask.ref_at("./a/b.lua#L12-L14", 2) })
    assert.equal({ "/x/a.lua", 4 }, { ask.ref_at("/x/a.lua:4", 3) })
    assert.equal({ "README.md" }, { ask.ref_at("Read README.md.", 6) }, "a bare path, without the full stop")
    assert.equal(nil, ask.ref_at("version 1.2.3", 9))
    assert.equal(nil, ask.ref_at("a.lua:3 and more", 10), "past the reference")
  end)

  it("renders a transcript without an input in it; names the question's target", function()
    local t = { messages = {
      { role = "user", text = "q1" },
      { role = "assistant", model = "sonnet", text = "a1\na2", usage = { input = 1, cached = 0, output = 2 },
        tools = { "Read", "Grep", "Read" } },
      { role = "user", text = "q2" },
      { role = "assistant", model = "opus", text = "", note = "cancelled" },
      { role = "user", text = "q3" },
      { role = "assistant", model = "opus", text = "partly", note = "error" },
    } }
    assert.equal({ "## You", "q1", "## Claude · sonnet", "_› read 2 files, grep 1_", "a1", "a2",
      "## You", "q2", "## Claude · opus", "_(cancelled)_",
      "## You", "q3", "## Claude · opus", "partly", "", "_(error)_" }, ask.render(t))
    assert.equal({ "## You", "q", "## Claude · opus", "so far" },
      ask.render({ messages = { { role = "user", text = "q" } } }, "opus", "so far"))
    assert.equal({}, ask.render({ messages = {} }))
    assert.equal("Ask about a.lua:8-12 (base) · sonnet",
      ask.input_title({ anchor = { file = "a.lua", startLine = 8, endLine = 12, side = "base" } }, "sonnet"))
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
  "if [ -f \"$d/slow\" ]; then while IFS= read -r l; do printf '%s\\n' \"$l\"; sleep 0.05; done < "
    .. vim.fn.shellescape(FIXTURE) .. "; exit; fi",
  "cat " .. vim.fn.shellescape(FIXTURE),
}, stub)
vim.fn.setfperm(stub, "rwxr-xr-x")
local function calls() return tonumber(vim.trim(read(stub_dir .. "/n"))) end
local function args(n) return vim.fn.readfile(("%s/args.%d"):format(stub_dir, n)) end
local function stdin(n) return read(("%s/stdin.%d"):format(stub_dir, n)) end
local function idle() return vim.wait(5000, function() return next(ask.runs) == nil end, 10) end
local function chat() return vim.api.nvim_buf_get_lines(ask.buf(), 0, -1, false) end
local function input() return vim.api.nvim_buf_get_lines(ask.input_buf(), 0, -1, false) end
local function type_input(lines) vim.api.nvim_buf_set_lines(ask.input_buf(), 0, -1, false, lines) end
local function golden(name, text)
  local path = root .. "/tests/golden/" .. name
  if os.getenv("PURR_GOLDEN") then vim.fn.writefile(vim.split(text, "\n"), path) end
  assert.equal(read(path), text, name)
end
--- The chat's extmarks in namespace `name`: { row, virt_text, virt_lines, hl_group } (text joined).
local function chat_marks(name)
  local out = {}
  local function join(chunks) return table.concat(vim.tbl_map(function(c) return c[1] end, chunks or {})) end
  for _, m in ipairs(vim.api.nvim_buf_get_extmarks(ask.buf(), vim.api.nvim_get_namespaces()[name], 0, -1,
    { details = true })) do
    local d = m[4]
    table.insert(out, { row = m[2], virt_text = d.virt_text and join(d.virt_text), hl_group = d.hl_group,
      line_hl_group = d.line_hl_group, above = d.virt_lines_above,
      virt_lines = d.virt_lines and table.concat(vim.tbl_map(join, d.virt_lines), "\n") })
  end
  return out
end
local function live() return chat_marks("purr.chat.live") end
-- the panel's winbar as drawn: the views, then the thread's title; drawn
-- `width` wide (default 70, so the titles fit), the panel's width restored
local function winbar(w, width)
  local was = vim.api.nvim_win_get_width(w)
  vim.api.nvim_win_set_width(w, width or 70)
  local str = vim.api.nvim_eval_statusline(vim.wo[w].winbar, { winid = w, use_winbar = true }).str
  vim.api.nvim_win_set_width(w, was)
  return str
end
local TABS = " files   comments   chat "
--- The placeholder drawn on the input.
local function placeholder()
  local ms = vim.api.nvim_buf_get_extmarks(ask.input_buf(), vim.api.nvim_get_namespaces()["purr.chat.input"], 0, -1,
    { details = true })
  return ms[1] and table.concat(vim.tbl_map(function(c) return c[1] end, ms[1][4].virt_text))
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
    -- the cursor is in the input, a split under the panel
    local iw = panel.input()
    assert.truthy(iw, "the input window")
    assert.equal(iw, vim.api.nvim_get_current_win())
    assert.truthy(vim.b.purr_chat_input)
    local pp, ip = vim.api.nvim_win_get_position(panel.win()), vim.api.nvim_win_get_position(iw)
    assert.equal(pp[2], ip[2], "same column")
    assert.truthy(ip[1] > pp[1], "below the panel")
    assert.equal(panel.INPUT_MIN, vim.api.nvim_win_get_height(iw))
    assert.equal("%#PurrChatDim#Ask about app/handlers/notebooks.py:26-29 · sonnet", vim.wo[iw].winbar)
    -- the transcript is read-only and has nothing to write
    assert.equal({ false, "nofile" }, { vim.bo[ask.buf()].modifiable, vim.bo[ask.buf()].buftype })
    assert.truthy(idle(), "the run finished")
    assert.equal(1, calls())
    local a = args(1)
    assert.equal(-1, vim.fn.index(a, "--resume"))
    assert.equal(vim.list_slice(ask.args({ model = "sonnet" }), 2), a)
    assert.equal(dir, vim.fn.resolve(vim.trim(read(stub_dir .. "/cwd.1"))))
    golden("ask-prompt.txt", stdin(1))
    -- the whole diff, for the agent to read: what `git diff base head` prints
    local want = vim.system({ "git", "-c", "core.quotePath=false", "diff", "--no-color", "--no-ext-diff", "-M",
      "--diff-algorithm=myers", "--src-prefix=a/", "--dst-prefix=b/", "--unified=3",
      purr.session.target.base, purr.session.target.head, "--" }, { cwd = dir, text = true }):wait().stdout
    assert.equal(want, read(dir .. "/.purr/branch-feature-notebook-members/diff.patch") .. "\n")
    -- the transcript: the turns, no title, no blank lines between turns, the
    -- answer's tool calls folded into one line, no empty ## You at the end
    local l = chat()
    assert.equal({ "", "## You", "Why does search no longer filter?", "## Claude · sonnet", "_› read 1 file_" },
      vim.list_slice(l, 1, 5))
    assert.equal(vim.split(ANSWER, "\n"), vim.list_slice(l, 6))
    -- drawn over the text: the title on the winbar, the anchored code above the first turn, the headers
    -- with the usage and a blank line above each turn, the question tinted, the tool line dim
    assert.equal(TABS .. " · T1 · app/handlers/notebooks.py:26-29", winbar(panel.win()))
    assert.equal(TABS .. " · T1 · app/handlers/not…", winbar(panel.win(), 50), "the title cut to fit")
    assert.equal(TABS, winbar(panel.win(), 26), "no room for the title")
    local d = chat_marks("purr.chat")
    local function at(row, field)
      local v = {}
      for _, m in ipairs(d) do if m.row == row and m[field] then table.insert(v, m[field]) end end
      return v
    end
    assert.equal({ { "▍ You " }, { "▍ Claude · sonnet ", "8.5k tokens · $0.012" } },
      { at(1, "virt_text"), at(3, "virt_text") })
    assert.equal({ { "PurrChatYouBg" }, { "PurrChatYouBg" }, {} },
      { at(1, "line_hl_group"), at(2, "line_hl_group"), at(3, "line_hl_group") })
    assert.equal({ { table.concat({ "26 │ @route(\"GET\", \"/notebooks/search\")",
      "27 │ def search_notebooks(request, repo: NotebookRepo, q: str):",
      "28 │     notebooks = repo.search(team_id=request.team_id, text=q)",
      "29 │     return NotebookList(items=[NotebookOut.from_row(n) for n in notebooks])", " " }, "\n") }, { true } },
      { at(1, "virt_lines"), at(1, "above") })
    assert.equal({ {}, { " " }, { true }, { "PurrChatDim" } },
      { at(0, "virt_lines"), at(3, "virt_lines"), at(3, "above"), at(4, "hl_group") })
    assert.truthy(vim.api.nvim_get_hl(0, { name = "PurrChatYouBg" }).bg or vim.api.nvim_get_hl(0, { name = "PurrChatYouBg" }).link)
    assert.equal({}, live())
    assert.equal({ "" }, input())
    assert.equal("Ask a follow-up · <CR> sends", placeholder())
    type_input({ "x" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = ask.input_buf() })
    assert.equal(nil, placeholder(), "typing hides the placeholder")
    -- the input grows with its text, up to INPUT_MAX lines
    local many = {}
    for i = 1, 20 do many[i] = "line " .. i end
    type_input(many)
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = ask.input_buf() })
    assert.equal(panel.INPUT_MAX, vim.api.nvim_win_get_height(iw))
    type_input({ "" })
    vim.api.nvim_exec_autocmds("TextChanged", { buffer = ask.input_buf() })
    assert.equal({ panel.INPUT_MIN, "Ask a follow-up · <CR> sends" }, { vim.api.nvim_win_get_height(iw), placeholder() })
    local pw = panel.win()
    assert.equal({ 2, true, "list:-1" }, { vim.wo[pw].conceallevel, vim.wo[pw].concealcursor == "",
      vim.wo[pw].breakindentopt })
    assert.matches("T1 answered", notes[#notes].msg)
    local t = store.read_threads(dir, key)[1]
    assert.equal({ "T1", SID, "sonnet", 2, ANSWER }, { t.id, t.sessionId, t.model, #t.messages, t.messages[2].text })
    assert.equal({ file = "app/handlers/notebooks.py", startLine = 26, endLine = 29, side = "head" }, t.anchor)
    assert.equal({ { 26, "?", " T1 chat: Why does search no longer filter?" } }, marks(code))
    -- the line's diff tint stays behind the text
    assert.equal("combine", vim.api.nvim_buf_get_extmarks(code, ask.ns, 0, -1, { details = true })[1][4].hl_mode)
  end)

  it(":w in the transcript sends nothing", function()
    vim.api.nvim_set_current_win(panel.win())
    assert.falsy(pcall(vim.cmd, "write"))
    assert.equal(1, calls())
    vim.api.nvim_set_current_win(panel.input())
  end)

  it("a follow-up typed in the input and <CR> resumes the thread's session; the input clears", function()
    -- a thread from before purr wrote the diff is told where it is, once
    assert.equal(true, purr.session.threads[1].diff)
    purr.session.threads[1].diff = nil
    local iw = vim.api.nvim_get_current_win()
    type_input({ "And the fix?" })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    assert.equal({ { "" }, iw }, { input(), vim.api.nvim_get_current_win() })
    assert.equal({ "## You", "And the fix?" }, vim.list_slice(chat(), #vim.split(ANSWER, "\n") + 6, #vim.split(ANSWER, "\n") + 7))
    assert.truthy(idle())
    assert.equal(2, calls())
    assert.equal(SID, after(args(2), "--resume"))
    assert.equal(ask.diff_note(ask.diff_rel(key)) .. "\n\nAnd the fix?", stdin(2))
    assert.truthy(ask.diff_note(ask.diff_rel(key)):find(".purr/" .. key .. "/diff.patch", 1, true))
    assert.equal(true, store.read_threads(dir, key)[1].diff)
    assert.equal(4, #store.read_threads(dir, key)[1].messages)
  end)

  it("<localleader>A on a covered line reopens the thread with the strong model", function()
    vim.api.nvim_set_current_win(code_win)
    vim.api.nvim_win_set_cursor(0, { 28, 0 })
    vim.cmd("stopinsert")
    require("purr.overlay").key_actions.ask_strong()
    assert.equal(panel.input(), vim.api.nvim_get_current_win())
    assert.matches("· opus$", vim.wo[panel.input()].winbar)
    vim.cmd("stopinsert")
    type_input({ "One word?" })
    vim.api.nvim_feedkeys("A" .. vim.keycode("<C-s>"), "x", false)
    vim.cmd("stopinsert")
    assert.equal({ "" }, input())
    assert.matches("· sonnet$", vim.wo[panel.input()].winbar)
    assert.truthy(idle())
    assert.equal({ "opus", SID }, { after(args(3), "--model"), after(args(3), "--resume") })
    assert.equal("One word?", stdin(3))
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
    assert.equal(TABS .. " · T2 · app/authz.py:8", winbar(panel.win()))
    local st = live()
    assert.equal(#chat() - 1, st[1].row)
    local frame = st[1].virt_lines:match("^(%S+) thinking  <C%-c> stops$")
    assert.truthy(vim.tbl_contains(ask.SPINNER, frame), st[1].virt_lines)
    vim.api.nvim_feedkeys(vim.keycode("<C-c>"), "x", false)
    assert.truthy(idle(), "stopped")
    vim.fn.delete(stub_dir .. "/hang")
    local t = store.read_threads(dir, key)[2]
    assert.equal({ "T2", "Slow one?", "cancelled", SID }, { t.id, t.messages[1].text, t.messages[2].note, t.sessionId })
    assert.equal("_(cancelled)_", chat()[#chat()])
  end)

  it("a draft in the input survives switching threads", function()
    type_input({ "half a", "question" })
    vim.api.nvim_set_current_win(code_win)
    edit("app/handlers/notebooks.py", 27)
    vim.cmd("Purr ask")
    vim.cmd("stopinsert")
    assert.equal({ "T1", { "" } }, { ask.shown, input() })
    type_input({ "T1 draft" })
    vim.api.nvim_set_current_win(code_win)
    edit("app/authz.py", 8)
    vim.cmd("Purr ask")
    vim.cmd("stopinsert")
    assert.equal({ "T2", { "half a", "question" } }, { ask.shown, input() })
    assert.equal({ T1 = "T1 draft" }, ask.drafts)
    type_input({ "" })
  end)

  it("only a window on the transcript's last line follows the answer", function()
    vim.fn.writefile({}, stub_dir .. "/slow")
    local pw = panel.win()
    -- following: the window is at the end when the question goes out
    vim.cmd("Purr ask One more?")
    assert.truthy(idle())
    assert.equal(vim.api.nvim_buf_line_count(ask.buf()), vim.api.nvim_win_get_cursor(pw)[1])
    -- scrolled back: the cursor stays where it was while the answer streams
    vim.cmd("Purr ask And another?")
    assert.truthy(ask.runs.T2)
    vim.api.nvim_win_set_cursor(pw, { 3, 0 })
    assert.truthy(vim.wait(5000, function() return ask.runs.T2 and ask.runs.T2.view ~= "" end, 10), "streaming")
    assert.equal(3, vim.api.nvim_win_get_cursor(pw)[1])
    assert.truthy(idle())
    assert.equal(3, vim.api.nvim_win_get_cursor(pw)[1])
    -- G picks it up again
    vim.api.nvim_win_set_cursor(pw, { vim.api.nvim_buf_line_count(ask.buf()), 0 })
    vim.fn.delete(stub_dir .. "/slow")
  end)

  it("the code window is never the input window", function()
    vim.api.nvim_set_current_win(panel.input())
    local cw = require("purr.overlay").code_win()
    assert.truthy(cw ~= panel.input() and cw ~= panel.win())
  end)

  it(":Purr threads lists the chats; :Purr chat toggles the panel", function()
    vim.cmd("Purr threads")
    local qf = vim.fn.getqflist({ title = 0, items = 0 })
    assert.equal(ask.LIST_TITLE, qf.title)
    assert.equal({ "T1  Why does search no longer filter?", "T2  Slow one?" },
      vim.tbl_map(function(i) return i.text end, qf.items))
    vim.cmd("cclose")
    vim.cmd("Purr chat")
    assert.equal({ nil, nil }, { panel.win(), panel.input() })
    vim.cmd("Purr chat")
    assert.equal("chat", panel.state.view)
    assert.equal("T2", ask.shown)
    assert.truthy(panel.input())
  end)

  it("the input closes with the chat view: <Tab>, q, the panel closed by hand", function()
    vim.api.nvim_set_current_win(panel.input())
    vim.api.nvim_feedkeys(vim.keycode("<Tab>"), "x", false)
    assert.equal({ "files", nil, panel.win() }, { panel.state.view, panel.input(), vim.api.nvim_get_current_win() })
    assert.equal(TABS, winbar(panel.win()), "the chat's title goes with it")
    vim.cmd("Purr panel chat")
    vim.api.nvim_set_current_win(panel.input())
    vim.api.nvim_feedkeys("q", "x", false)
    assert.equal({ nil, nil }, { panel.win(), panel.input() })
    vim.cmd("Purr panel chat")
    local iw = panel.input()
    vim.api.nvim_win_close(panel.win(), true)
    vim.wait(100, function() return not vim.api.nvim_win_is_valid(iw) end, 10)
    assert.equal({ false, nil }, { vim.api.nvim_win_is_valid(iw), panel.input() })
    vim.cmd("Purr panel chat")
    assert.truthy(panel.input())
  end)

  it("H in the chat lists the chats; <CR> opens one's lines and chat", function()
    vim.api.nvim_set_current_win(panel.win())
    vim.cmd("stopinsert")
    vim.api.nvim_feedkeys("H", "x", false)
    local w = panel.win()
    assert.equal(w, vim.api.nvim_get_current_win())
    assert.equal(ask.hist.buf, vim.api.nvim_win_get_buf(w))
    assert.equal(nil, panel.input(), "no input under the history")
    assert.equal(TABS, winbar(w), "no title over the history")
    assert.equal("chat", panel.state.view)
    local l = vim.api.nvim_buf_get_lines(ask.hist.buf, 0, -1, false)
    assert.equal({ "Chats", "", "  T1   app/handlers/notebooks.py:26-29  Why does search no longer filter?",
      "▸ T2   app/authz.py:8  Slow one?" }, l)
    assert.equal(4, vim.api.nvim_win_get_cursor(w)[1], "on the chat shown")
    vim.api.nvim_win_set_cursor(w, { 3, 0 })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    vim.cmd("stopinsert")
    assert.equal(ask.buf(), vim.api.nvim_win_get_buf(w))
    assert.equal(panel.input(), vim.api.nvim_get_current_win())
    assert.equal({ "T1", TABS .. " · T1 · app/handlers/notebooks.py:26-29" }, { ask.shown, winbar(w) })
    local cw = require("purr.overlay").code_win()
    assert.equal(dir .. "/app/handlers/notebooks.py", vim.fn.resolve(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(cw))))
    assert.equal(26, vim.api.nvim_win_get_cursor(cw)[1])
    -- H twice (from the input): the history and back
    vim.api.nvim_feedkeys("H", "x", false)
    assert.truthy(ask.history_shown())
    vim.api.nvim_feedkeys("H", "x", false)
    assert.equal(ask.buf(), vim.api.nvim_win_get_buf(w))
    assert.truthy(panel.input())
  end)

  it("<CR> on a file:line in the chat opens it in the code window", function()
    local w = panel.win()
    vim.api.nvim_set_current_win(w)
    local b = ask.buf()
    local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
    local l
    for i, x in ipairs(lines) do if x:find("notebooks.py:28", 1, true) then l = i end end
    assert.truthy(l, "the answer cites a line")
    vim.api.nvim_win_set_cursor(w, { l, (lines[l]:find("notebooks.py:28", 1, true)) })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    local cw = require("purr.overlay").code_win()
    assert.equal(cw, vim.api.nvim_get_current_win())
    assert.equal(dir .. "/app/handlers/notebooks.py", vim.fn.resolve(vim.api.nvim_buf_get_name(0)))
    assert.equal(28, vim.api.nvim_win_get_cursor(cw)[1])
    -- a file outside the diff, then a line with no reference
    local n = vim.api.nvim_buf_line_count(b)
    vim.bo[b].modifiable = true
    vim.api.nvim_buf_set_lines(b, n, n, false, { "see README.md:2", "plain words", "" })
    vim.api.nvim_set_current_win(w)
    vim.api.nvim_win_set_cursor(w, { n + 1, 5 })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    assert.equal(dir .. "/README.md", vim.fn.resolve(vim.api.nvim_buf_get_name(0)))
    assert.equal(2, vim.api.nvim_win_get_cursor(0)[1])
    vim.api.nvim_set_current_win(w)
    vim.api.nvim_win_set_cursor(w, { n + 2, 0 })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    assert.equal({ w, n + 3 }, { vim.api.nvim_get_current_win(), vim.api.nvim_win_get_cursor(w)[1] })
    -- scroll back first: Neovim nightly (0.13.0-dev) segfaults in its extmark code when the
    -- window stays scrolled past lines removed under it and the next chat is drawn
    vim.api.nvim_win_call(w, function() vim.cmd("normal! gg") end)
    vim.api.nvim_buf_set_lines(b, n, -1, false, {})
    vim.bo[b].modifiable, vim.bo[b].modified = false, false
  end)

  it("history_lines: one row per asked chat, the shown one marked", function()
    local list = { { id = "T1", anchor = { file = "a.lua", startLine = 2, endLine = 2, side = "base" },
      messages = { { role = "user", text = "Why?\nmore" } } }, { id = "T2", anchor = {}, messages = {} } }
    local lines, rows = ask.history_lines(list, "T1")
    assert.equal({ "Chats", "", "▸ T1   a.lua:2 (base)  Why?" }, lines)
    assert.equal({ [3] = "T1" }, rows)
    assert.equal("  No chats yet: ask about a line first", ask.history_lines({}, nil)[3])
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

describe("chat with a guide", function()
  vim.cmd("stopinsert")
  vim.cmd("Purr close")
  vim.fn.writefile(vim.fn.readfile(root .. "/fixtures/demo-guide.json"), store.dir(dir, key) .. "/guide.json")
  vim.cmd("silent! only")
  vim.cmd("enew")
  start()
  local code_win = vim.api.nvim_get_current_win()
  local b

  it("marks saved threads on their lines", function()
    b = edit("app/handlers/notebooks.py", 27)
    assert.equal({ 26, "?", " T1 chat: Why does search no longer filter?" }, marks(b)[1])
  end)

  it("a new anchor gets a fresh session whose first prompt has the guide", function()
    vim.cmd("28,28Purr ask Is this filtered?")
    assert.truthy(idle())
    assert.equal("T3", ask.shown)
    golden("ask-prompt-guide.txt", stdin(calls()))
    assert.equal(-1, vim.fn.index(args(calls()), "--resume"))
  end)

  it("a in the comment float asks about the finding", function()
    vim.api.nvim_set_current_win(code_win)
    vim.api.nvim_win_set_cursor(0, { 29, 0 })
    assert.truthy(require("purr.overlay").enter(), "float")
    vim.api.nvim_feedkeys("a", "x", false)
    vim.cmd("stopinsert")
    assert.equal("T4", ask.shown)
    assert.equal({ file = "app/handlers/notebooks.py", startLine = 27, endLine = 29, side = "head" },
      purr.session.threads[4].anchor)
  end)

  it(":Purr close stops the chat", function()
    vim.cmd("Purr close")
    assert.equal({ nil, nil, nil }, { ask.shown, next(ask.runs), ask.inbuf })
    purr.notify = notify
  end)
end)

