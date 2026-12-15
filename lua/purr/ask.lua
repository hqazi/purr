-- Chats: a read-only `claude -p` session per anchor, streamed into the Purr panel's `chat` view, saved under
-- threads/, marked on their lines.
local store = require("purr.store")

local M = {}

M.ns = vim.api.nvim_create_namespace("purr.threads") -- extmarks: threads on their lines
M.LIST_TITLE = "purr: chat threads"
M.MAX_TURNS = 8
-- Read-only: these are the only tools the session gets (no shell, edits or web).
M.TOOLS = "Read,Grep,Glob"
M.YOU, M.CLAUDE = "## You", "## Claude"

M.RULES = table.concat({
  "You answer a code reviewer's questions about one part of a change under review.",
  "The change is checked out in the current directory; read files there when you need them.",
  "You cannot run git: the prompt gives the files changed and the diff of the selected lines,",
  "and names a file with the whole diff; read or grep it for the rest of the change.",
  "Answer about the selected code first. Cite file:line for what you rely on.",
  "Keep it short. Say plainly when something is a guess.",
  "When asked for a better way, give a short code sketch.",
  "You can only read and search files: you cannot edit, run commands or use the network.",
}, " ")

local function purr() return require("purr") end
local function notify(msg, level) purr().notify(msg, level) end

-- Pure parts ---------------------------------------------------------------------

--- "file:start-end" ("file:line" for one line), " (base)" for the base side.
function M.where(a)
  return ("%s:%d%s%s"):format(a.file, a.startLine, a.endLine > a.startLine and ("-" .. a.endLine) or "",
    a.side == "base" and " (base)" or "")
end

--- The file reference under byte `col` (0-based) of `line`: `path:line`,
--- `path:line-end`, `path:line:col`, `path#L<line>` or a bare path with a
--- `/` or a `.` in it. Returns path and line (nil for a bare path), or nil.
function M.ref_at(line, col)
  local init = 1
  while true do
    local s, e, path = line:find("([%w_%.%-/~]+)", init)
    if not s then return nil end
    init = e + 1
    path = path:gsub("^%./", "")
    local n, stop = line:match("^:(%d+)[%-:]?%d*()", e + 1)
    if not n then n, stop = line:match("^#L(%d+)%-?L?%d*()", e + 1) end
    if not n then
      -- a sentence's full stop is not part of the path
      local trimmed = path:gsub("%.+$", "")
      e = e - (#path - #trimmed)
      path = trimmed
    end
    local last = (stop or e + 1) - 1
    if col + 1 >= s and col + 1 <= last then
      if not path:find("[/.]") or path:find("^[%d.]+$") or not path:find("%w") then return nil end
      return path, n and tonumber(n)
    end
    if s > col + 1 then return nil end
  end
end

--- "T<n>" one past the highest id in `list`.
function M.next_id(list)
  local n = 0
  for _, t in ipairs(list) do n = math.max(n, tonumber(t.id:match("^T(%d+)$")) or 0) end
  return "T" .. (n + 1)
end

--- One line naming the target, for the first prompt without a guide.
function M.target_line(t)
  if t.kind == "pr" then return ("Pull request #%s: %s"):format(t.number, t.title or "") end
  if t.kind == "branch" then return ("Branch %s against %s"):format(t.branch, t.baseRef or t.base) end
  return "Uncommitted changes" .. (t.branch and (" on " .. t.branch) or "")
end

local function overlaps(x, side, a)
  if not x.file or x.fileLevel or x.file ~= a.file or (x.side or "head") ~= a.side then return false end
  return x.line <= a.endLine and (x.endLine or x.line) >= a.startLine
end

--- The guide findings and open comments on the anchored lines.
function M.on_anchor(guide, comments, a)
  local fs = vim.tbl_filter(function(f) return overlaps(f, f.side, a) end, guide and guide.findings or {})
  local cs = vim.tbl_filter(function(c) return c.status ~= "resolved" and overlaps(c, c.side, a) end, comments or {})
  return fs, cs
end

local function loc(x)
  return ("%s:%d%s%s"):format(x.file, x.line, x.endLine and ("-" .. x.endLine) or "", x.side == "base" and " (base)" or "")
end

--- The hunks of `file` (a parsed diff entry) that touch the anchored lines,
--- on the anchor's side.
function M.hunks_on(file, a)
  local out = {}
  for _, h in ipairs(file and file.hunks or {}) do
    local r = h[a.side == "base" and "base" or "head"]
    if r.start <= a.endLine and r.start + math.max(r.count, 1) - 1 >= a.startLine then table.insert(out, h) end
  end
  return out
end

M.MAX_FILES = 50

--- One line per changed file: "- path (status, +a -r)", at most MAX_FILES.
function M.files_lines(files)
  local out = {}
  for i, f in ipairs(files or {}) do
    if i > M.MAX_FILES then
      table.insert(out, ("- … and %d more"):format(#files - M.MAX_FILES))
      break
    end
    local name = f.status == "renamed" and (f.old_path .. " → " .. f.path) or f.path
    table.insert(out, ("- %s (%s%s)"):format(name, f.status,
      f.binary and ", binary" or (", +%d -%d"):format(f.added, f.removed)))
  end
  return out
end

--- The first prompt of a thread: the guide's summary and the file's
--- guide entry (else the target line), the findings and comments on the
--- anchored lines, the files changed (and where the whole diff is), the anchor with its selected lines, the
--- diff hunks on them, and the question. Nothing else. ctx = { target,
--- guide?, entry?, findings, comments, files?, diff_path?, anchor, selection (list),
--- hunks? (from hunks_on), question }.
function M.prompt(ctx)
  local out = {}
  local function add(s) table.insert(out, s) end
  local g, e, a = ctx.guide, ctx.entry, ctx.anchor
  if g then
    add("Summary of the change (from the review guide):")
    add(g.summary)
    if e and (e.summary or e.check) then
      add("")
      add(("About %s (%s):"):format(e.path, e.tier or "read"))
      if e.summary then add(e.summary) end
      if e.check then add("Check: " .. e.check) end
    end
  else
    add("Under review: " .. M.target_line(ctx.target))
  end
  add("")
  if #(ctx.findings or {}) > 0 then
    add("Findings of the review on these lines:")
    for _, f in ipairs(ctx.findings) do
      add(("- %s %s (%s%s) at %s: %s"):format(f.id, f.title, f.severity,
        f.confidence and (", " .. f.confidence) or "", loc(f), f.body))
      if f.suggestion and f.suggestion ~= "" then add("  Suggestion: " .. f.suggestion:gsub("\n", "\n    ")) end
    end
    add("")
  end
  if #(ctx.comments or {}) > 0 then
    add("The reviewer's comments on these lines:")
    for _, c in ipairs(ctx.comments) do
      add(("- %s %s at %s: %s"):format(c.id, c.type or "note", loc(c), (c.body or ""):gsub("\n", "\n  ")))
    end
    add("")
  end
  if ctx.files and #ctx.files > 0 then
    add("Files changed" .. (ctx.diff_path and (" (whole diff: " .. ctx.diff_path .. ")") or "") .. ":")
    for _, l in ipairs(M.files_lines(ctx.files)) do add(l) end
    add("")
  end
  local head = "Selected code: " .. M.where(a)
  if a.side == "base" then
    head = head .. (" (old code, at %s; it is not in the checkout)"):format((ctx.target.base or ""):sub(1, 12))
  end
  add(head)
  add("```")
  local width = #tostring(a.endLine)
  for i, l in ipairs(ctx.selection) do add(("%" .. width .. "d  %s"):format(a.startLine + i - 1, l)) end
  add("```")
  add("")
  if ctx.hunks then
    if #ctx.hunks == 0 then
      add("The change does not touch these lines.")
    else
      add("The diff on these lines:")
      add("```diff")
      for _, h in ipairs(ctx.hunks) do
        add(("@@ -%d,%d +%d,%d @@%s"):format(h.base.start, h.base.count, h.head.start, h.head.count,
          (h.header or "") ~= "" and (" " .. h.header) or ""))
        for _, l in ipairs(h.lines) do add(l) end
      end
      add("```")
    end
    add("")
  end
  add("Question: " .. ctx.question)
  return table.concat(out, "\n")
end

--- The `claude` command line. opts: { model, resume = session id | nil, cmd?,
--- add_dir? (a directory outside the working one the agent may read),
--- max_turns? (default MAX_TURNS), rules? (the system prompt addition, default
--- RULES) }. The prompt goes on stdin. guidegen.lua runs guides with it too.
function M.args(opts)
  local a = { opts.cmd or "claude", "-p",
    "--output-format", "stream-json", "--verbose", "--include-partial-messages",
    "--model", opts.model, "--max-turns", tostring(opts.max_turns or M.MAX_TURNS),
    -- read-only tools; user settings only (no hooks or MCP from the checkout's
    -- .claude/ or .mcp.json); no MCP servers at all; no skills or commands
    "--tools", M.TOOLS, "--setting-sources", "user", "--strict-mcp-config", "--disable-slash-commands",
    "--append-system-prompt", opts.rules or M.RULES }
  if opts.add_dir then vim.list_extend(a, { "--add-dir", opts.add_dir }) end
  if opts.resume then vim.list_extend(a, { "--resume", opts.resume }) end
  return a
end

--- A stream-json parser. `p.feed(data)` takes stdout as it arrives and
--- returns events; `p.finish()` flushes a last unterminated line. Events:
---   { kind = "session", id }                   (from the init message)
---   { kind = "text", text }                    (answer text, streamed)
---   { kind = "tool", name, input }             (a tool call, for progress)
---   { kind = "result", session_id, usage, cost, turns, error?, text? }
function M.parser()
  local p = { rest = "", deltas = false, had_text = false, sep = false }
  local function text(t, out)
    if t == "" then return end
    if p.sep then t, p.sep = "\n\n" .. t, false end
    p.had_text = true
    table.insert(out, { kind = "text", text = t })
  end
  function p.line(line, out)
    local ok, ev = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
    if not ok or type(ev) ~= "table" then return end
    if ev.type == "system" and ev.subtype == "init" then
      table.insert(out, { kind = "session", id = ev.session_id })
    elseif ev.type == "stream_event" and type(ev.event) == "table" then
      local e = ev.event
      if e.type == "content_block_start" and e.content_block and e.content_block.type == "text" then
        p.sep = p.had_text
      elseif e.type == "content_block_delta" and e.delta and e.delta.type == "text_delta" then
        p.deltas = true
        text(e.delta.text or "", out)
      end
    elseif ev.type == "assistant" and ev.message and not ev.parent_tool_use_id then
      for _, b in ipairs(ev.message.content or {}) do
        if b.type == "tool_use" then
          table.insert(out, { kind = "tool", name = b.name, input = b.input or {} })
        elseif b.type == "text" and not p.deltas then
          p.sep = p.had_text
          text(b.text or "", out)
        end
      end
    elseif ev.type == "result" then
      local err
      if ev.is_error then
        err = (ev.errors and #ev.errors > 0 and table.concat(ev.errors, "; ")) or ev.result or ev.subtype or "error"
      end
      -- total_cost_usd adds up the whole session when resumed; this run's
      -- cost is in model_usage_since_last_result when the CLI sends it.
      local cost
      for _, m in pairs(type(ev.model_usage_since_last_result) == "table" and ev.model_usage_since_last_result or {}) do
        if type(m) == "table" and type(m.costUSD) == "number" then cost = (cost or 0) + m.costUSD end
      end
      table.insert(out, { kind = "result", session_id = ev.session_id, usage = ev.usage or {},
        cost = cost or ev.total_cost_usd, turns = ev.num_turns, error = err,
        text = type(ev.result) == "string" and ev.result or nil })
    end
  end
  function p.feed(data)
    local out = {}
    p.rest = p.rest .. (data or "")
    while true do
      local nl = p.rest:find("\n", 1, true)
      if not nl then break end
      local line = p.rest:sub(1, nl - 1)
      p.rest = p.rest:sub(nl + 1)
      p.line(line, out)
    end
    return out
  end
  function p.finish()
    local out = {}
    if vim.trim(p.rest) ~= "" then p.line(p.rest, out) end
    p.rest = ""
    return out
  end
  return p
end

--- The token usage to keep from a result event. `input` counts every input
--- token (new, cache writes, cache reads); `cached` the cache reads alone.
function M.usage(res)
  local u = res.usage or {}
  local cached = u.cache_read_input_tokens or 0
  return { input = (u.input_tokens or 0) + cached + (u.cache_creation_input_tokens or 0), cached = cached,
    output = u.output_tokens or 0, cost = res.cost, turns = res.turns }
end

local function thousands(n)
  local s = tostring(math.floor(n))
  return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

--- "tokens: 12,345 in (9,000 cached) · 456 out · $0.0123 · 3 turns"
function M.usage_text(u)
  local parts = { ("tokens: %s in (%s cached) · %s out"):format(thousands(u.input), thousands(u.cached),
    thousands(u.output)) }
  if u.cost then table.insert(parts, ("$%.4f"):format(u.cost)) end
  if u.turns then table.insert(parts, ("%d turn%s"):format(u.turns, u.turns == 1 and "" or "s")) end
  return table.concat(parts, " · ")
end

local function short_count(n)
  if n < 1000 then return tostring(n) end
  return (("%.1f"):format(n / 1000):gsub("%.0$", "")) .. "k"
end

--- The usage on an answer's header: "8.5k tokens · $0.012".
function M.usage_short(u)
  local s = short_count((u.input or 0) + (u.output or 0)) .. " tokens"
  if u.cost then s = s .. " · " .. (u.cost < 0.001 and "<$0.001" or ("$%.3f"):format(u.cost)) end
  return s
end

--- The anchored code to show under the chat's title: at most `max` of
--- `lines` (numbered from `first`), the common indent removed, tabs as 4
--- spaces. Returns { { number, text } }, the count of lines left out.
function M.snippet(lines, first, max)
  local rows, indent = {}, math.huge
  for i = 1, math.min(#lines, max) do
    local l = lines[i]:gsub("\t", "    ")
    if l:find("%S") then indent = math.min(indent, #l:match("^ *")) end
    rows[i] = { first + i - 1, l }
  end
  for _, r in ipairs(rows) do r[2] = r[2]:sub((indent == math.huge and 0 or indent) + 1) end
  return rows, math.max(0, #lines - max)
end

--- What to draw over the transcript `lines` of thread `t` (as M.render
--- writes them): { row (0-based), kind, model?, usage? } for each "## You"
--- and "## Claude" header (kind you / claude, with the answer's usage), each
--- line of a question (you_text: tinted like its header), tool line or
--- folded tool summary (tool) and note (note).
function M.decorations(lines, t)
  local out, answers, n, in_you = {}, {}, 0, false
  for _, m in ipairs(t.messages) do
    if m.role ~= "user" then table.insert(answers, m) end
  end
  for i, l in ipairs(lines) do
    if l == M.YOU then
      in_you = true
      table.insert(out, { row = i - 1, kind = "you" })
    elseif l:sub(1, #M.CLAUDE) == M.CLAUDE then
      in_you = false
      n = n + 1
      table.insert(out, { row = i - 1, kind = "claude", model = l:match(" · (.+)$"),
        usage = answers[n] and answers[n].usage })
    elseif in_you then
      table.insert(out, { row = i - 1, kind = "you_text" })
    elseif l:match("^_› .+_$") then
      table.insert(out, { row = i - 1, kind = "tool" })
    elseif l:match("^_%(.+%)_$") then
      table.insert(out, { row = i - 1, kind = "note" })
    end
  end
  return out
end

--- A short line for a tool call: "Read app/authz.py", "Grep can_read".
function M.tool_text(ev, root)
  local i = ev.input or {}
  local arg = i.file_path or i.pattern or i.path or ""
  if root and arg:sub(1, #root + 1) == root .. "/" then arg = arg:sub(#root + 2) end
  return vim.trim(ev.name .. " " .. arg)
end

--- One line for the tools an answer used, in the order first used:
--- "read 3 files, grep 1". `names` are the tool names, one per call.
function M.tools_summary(names)
  local order, count = {}, {}
  for _, n in ipairs(names or {}) do
    if not count[n] then table.insert(order, n) end
    count[n] = (count[n] or 0) + 1
  end
  return table.concat(vim.tbl_map(function(n)
    local c = count[n]
    if n == "Read" then return ("read %d file%s"):format(c, c == 1 and "" or "s") end
    return n:lower() .. " " .. c
  end, order), ", ")
end

--- The transcript of `t` as buffer lines; when `running` names a model, it
--- ends with a "## Claude" header and the `partial` answer so far (its tool
--- lines one by one; a finished answer's fold into one summary line). Turns
--- follow each other without blank lines: the chat draws the gaps. Usage
--- isn't in the text: the chat draws it on the answer's header
--- (M.decorations). The question is typed in the input window, not here.
function M.render(t, running, partial)
  local lines = {}
  local function add_text(s) vim.list_extend(lines, vim.split(s, "\n", { plain = true })) end
  for _, m in ipairs(t.messages) do
    if m.role == "user" then
      table.insert(lines, M.YOU)
      add_text(m.text)
    else
      table.insert(lines, M.CLAUDE .. (m.model and (" · " .. m.model) or ""))
      if m.tools and #m.tools > 0 then table.insert(lines, ("_› %s_"):format(M.tools_summary(m.tools))) end
      if m.text ~= "" then add_text(m.text) end
      if m.note then
        if m.text ~= "" then table.insert(lines, "") end
        table.insert(lines, ("_(%s)_"):format(m.note))
      end
    end
  end
  if running then
    table.insert(lines, M.CLAUDE .. " · " .. running)
    add_text(partial or "")
  end
  return lines
end

--- The input window's winbar for thread `t`: what a question there is
--- about and the model it goes to ("Ask about app/authz.py:8-12 · sonnet").
function M.input_title(t, model)
  return ("Ask about %s · %s"):format(M.where(t.anchor), model)
end

--- Threads of `list` (with messages) on `file`/`side` that cover `line`.
function M.at(list, file, side, line)
  return vim.tbl_filter(function(t)
    local a = t.anchor
    return #t.messages > 0 and a.file == file and a.side == side and line >= a.startLine and line <= a.endLine
  end, list)
end

local function first_question(t)
  for _, m in ipairs(t.messages) do
    if m.role == "user" then return vim.split(m.text, "\n", { plain = true })[1] end
  end
  return ""
end

-- Session state -------------------------------------------------------------------

M.runs = {}    -- thread id -> { proc, model, answer, cancelled }
M.drafts = {}  -- thread id -> a half-typed question, kept while another thread is in the input
M.shown = nil  -- the thread shown in the chat buffer

local function session() return purr().session end

--- Load the session's saved threads (called when a session starts).
function M.load(s)
  s.threads = store.read_threads(s.home, s.target.key)
end

local function threads()
  local s = session()
  if s and not s.threads then M.load(s) end
  return s and s.threads or {}
end

local function by_id(id)
  for _, t in ipairs(threads()) do if t.id == id then return t end end
end

local function file_rec(path)
  for _, f in ipairs(session().files) do
    if f.path == path then return f end
  end
end

local function now() return os.date("!%Y-%m-%dT%H:%M:%SZ") end

local function list_open() return vim.fn.getqflist({ title = 0 }).title == M.LIST_TITLE end

--- Re-mark threads.
local function remark()
  pcall(function() require("purr.overlay").refresh() end)
end

local function save(t)
  local s = session()
  store.write_thread(s.home, s.target.key, t)
  remark()
  if list_open() then M.list(false) end
  if M.history_shown() then M.render_history() end
end

local function sign(t)
  -- combine: keep the line's diff tint behind the text
  return { sign_text = "?", sign_hl_group = "PurrThread", hl_mode = "combine",
    virt_text = { { (" %s chat: %s"):format(t.id, first_question(t)), "PurrThread" } } }
end

--- Put the threads of `buf`'s file on its lines (called from overlay.mark).
function M.mark(buf, file, side)
  vim.api.nvim_set_hl(0, "PurrThread", { link = "DiagnosticHint", default = true })
  vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
  local last = vim.api.nvim_buf_line_count(buf)
  for _, t in ipairs(threads()) do
    local a = t.anchor
    if #t.messages > 0 and a.file == file and a.side == side and a.startLine <= last then
      local o = sign(t)
      o.end_row = math.min(a.endLine, last) - 1
      vim.api.nvim_buf_set_extmark(buf, M.ns, a.startLine - 1, 0, o)
    end
  end
end

-- The chat buffer -----------------------------------------------------------------

local hl_ns = vim.api.nvim_create_namespace("purr.chat")

--- Hide the chat (the panel).
local function hide() require("purr.panel").hide() end

--- Keys of both chat windows, the transcript and the input: stop the
--- answer, hide the panel, the next view, the history.
local function common_keys(b)
  local k = purr().config.keys
  local o = { buffer = b, nowait = true }
  vim.keymap.set({ "n", "i" }, k.cancel, function()
    if not (M.shown and M.cancel(M.shown)) then notify("nothing running") end
  end, vim.tbl_extend("force", o, { desc = "purr: stop the answer" }))
  vim.keymap.set("n", "q", hide, vim.tbl_extend("force", o, { desc = "purr: hide the chat" }))
  vim.keymap.set("n", "<Tab>", function() require("purr.panel").cycle() end,
    vim.tbl_extend("force", o, { desc = "purr: next panel view" }))
  vim.keymap.set("n", k.history, function() M.history() end, vim.tbl_extend("force", o, { desc = "purr: the chat history" }))
  require("purr.panel").map_help(b)
end

M.own = nil -- a chat buffer when there is no panel

--- The chat buffer: the panel's `chat` view buffer, set up once for chats.
function M.buf()
  local p = require("purr.panel").state
  local b = p and p.pst.chat.buf
  if not (b and vim.api.nvim_buf_is_valid(b)) then
    if not (M.own and vim.api.nvim_buf_is_valid(M.own)) then M.own = vim.api.nvim_create_buf(false, true) end
    b = M.own
  end
  if vim.b[b].purr_chat then return b end
  vim.b[b].purr_chat = true
  vim.api.nvim_buf_clear_namespace(b, -1, 0, -1) -- the panel's empty-state highlights
  -- the transcript is read-only: nothing to write, the question goes in the input window
  vim.bo[b].buftype, vim.bo[b].bufhidden, vim.bo[b].swapfile, vim.bo[b].modifiable = "nofile", "hide", false, false
  if vim.api.nvim_buf_get_name(b) == "" then
    pcall(vim.api.nvim_buf_set_name, b, ("purr: %s chat"):format(session().target.key))
  end
  vim.bo[b].filetype = "markdown"
  -- treesitter (bundled since 0.10) conceals `code` and highlights code sketches in their language
  pcall(vim.treesitter.start, b, "markdown")
  common_keys(b)
  vim.keymap.set("n", "<CR>", M.follow_ref, { buffer = b, nowait = true, desc = "purr: open the file:line under the cursor" })
  return b
end

-- The input: a scratch buffer in a window under the panel (panel.input_win) -------

M.inbuf = nil
local input_ns = vim.api.nvim_create_namespace("purr.chat.input") -- the placeholder

--- The question typed in the input.
function M.input_text()
  local b = M.inbuf
  if not (b and vim.api.nvim_buf_is_valid(b)) then return "" end
  return vim.trim(table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), "\n"))
end

--- The placeholder on an empty input: what to type and how to send it.
local function draw_placeholder()
  local b = M.inbuf
  if not (b and vim.api.nvim_buf_is_valid(b)) then return end
  vim.api.nvim_buf_clear_namespace(b, input_ns, 0, -1)
  local t = M.shown and by_id(M.shown)
  local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
  if not t or #lines > 1 or lines[1] ~= "" then return end
  vim.api.nvim_buf_set_extmark(b, input_ns, 0, 0, { virt_text_pos = "overlay", virt_text = {
    { #t.messages == 0 and "Ask about these lines" or "Ask a follow-up", "PurrChatDim" },
    { " · ", "PurrChatDim" }, { "<CR>", "PurrChatKey" }, { " sends", "PurrChatDim" } } })
end

--- Put `text` in the input (a draft, or nothing once sent).
local function set_input(text)
  local b = M.input_buf()
  vim.api.nvim_buf_set_lines(b, 0, -1, false, vim.split(text or "", "\n", { plain = true }))
  vim.bo[b].modified = false
  draw_placeholder()
  require("purr.panel").fit_input()
end

--- Send what the input holds as the shown thread's next question, then clear it.
function M.send_input(strong)
  local t = M.shown and by_id(M.shown)
  if not t then return notify("no chat here: ask about a line first") end
  if M.send(t, M.input_text(), strong) then set_input("") end
end

--- The input buffer, created once per session.
function M.input_buf()
  if M.inbuf and vim.api.nvim_buf_is_valid(M.inbuf) then return M.inbuf end
  local b = vim.api.nvim_create_buf(false, true)
  M.inbuf = b
  pcall(vim.api.nvim_buf_set_name, b, ("purr: %s question"):format(session().target.key))
  vim.bo[b].bufhidden, vim.bo[b].swapfile, vim.bo[b].filetype = "hide", false, "markdown"
  vim.b[b].purr_chat_input = true
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, { buffer = b, callback = function()
    draw_placeholder()
    require("purr.panel").fit_input()
  end })
  common_keys(b)
  local o = { buffer = b, nowait = true }
  vim.keymap.set("n", "<CR>", function() M.send_input() end, vim.tbl_extend("force", o, { desc = "purr: send" }))
  vim.keymap.set({ "n", "i" }, "<C-s>", function() M.send_input() end, vim.tbl_extend("force", o, { desc = "purr: send" }))
  return b
end

--- Redraw the input window's winbar and placeholder for the shown thread.
function M.update_input()
  local t = M.shown and by_id(M.shown)
  local w = require("purr.panel").input()
  if w and t then
    local cfg = purr().config
    local bar = M.input_title(t, t.strong and cfg.strong_model or cfg.model):gsub("%%", "%%%%")
    M.set_hl()
    vim.api.nvim_set_option_value("winbar", "%#PurrChatDim#" .. bar, { scope = "local", win = w })
  end
  draw_placeholder()
end

--- Open `path` (relative to the review's code, or absolute in it) at `line`
--- in the code window: a changed file as the review shows it, any other
--- from the checkout or the head commit. False when there's no such file.
function M.open_ref(path, line)
  local s, ov = session(), require("purr.overlay")
  if not s then return false end
  if path:sub(1, #s.top + 1) == s.top .. "/" then path = path:sub(#s.top + 2) end
  for i, f in ipairs(s.files) do
    if f.path == path and f.status ~= "deleted" then
      ov.open_file(i, line, true)
      return true
    end
  end
  local buf
  if s.from_disk then
    if vim.fn.filereadable(s.top .. "/" .. path) == 0 then return false end
  else
    local rev = s.target.headOid or s.target.head
    if not require("purr.git").show(s.top, rev, path) then return false end
    buf = ov.show_buf(s, rev, path, "head")
  end
  local w = ov.code_win()
  vim.api.nvim_set_current_win(w)
  vim.cmd("normal! m'")
  if buf then vim.api.nvim_win_set_buf(w, buf) else vim.cmd("hide edit " .. vim.fn.fnameescape(s.top .. "/" .. path)) end
  if line then pcall(vim.api.nvim_win_set_cursor, w, { math.max(1, math.min(line, vim.api.nvim_buf_line_count(0))), 0 }) end
  return true
end

--- <CR> in the chat: open the file:line under the cursor; elsewhere <CR>
--- does what it did.
function M.follow_ref()
  local l, c = unpack(vim.api.nvim_win_get_cursor(0))
  local path, line = M.ref_at(vim.api.nvim_buf_get_lines(0, l - 1, l, false)[1] or "", c)
  if path and M.open_ref(path, line) then return end
  -- a word like `authz.can_read` is no file: <CR> moves on as usual
  if path and line then return notify("no file " .. path .. " in the review's code") end
  vim.cmd("normal! \r")
end

--- Window options of a window showing the chat: soft-wrapped prose without
--- the panel's hanging indent (list items wrap under their text), markdown
--- markup (`code`, _emphasis_, fences) concealed except on the cursor line.
M.win_opts = { wrap = true, linebreak = true, breakindent = true, breakindentopt = "list:-1",
  conceallevel = 2, concealcursor = "" }

M.SNIPPET_LINES = 6
M.SPINNER = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local live_ns = vim.api.nvim_create_namespace("purr.chat.live") -- the running status

local function set_hl()
  local function set(name, link) vim.api.nvim_set_hl(0, name, { link = link, default = true }) end
  set("PurrChatTitle", "Title")
  set("PurrChatYou", "DiagnosticInfo")
  -- a question's rows: the "you" colour mixed into the background
  local bg = require("purr.hl").tint(require("purr.hl").first("fg", { "PurrChatYou" }), 0.12)
  vim.api.nvim_set_hl(0, "PurrChatYouBg", bg and { bg = bg, default = true } or { link = "CursorLine", default = true })
  set("PurrChatClaude", "DiagnosticHint") -- the colour of the thread signs
  set("PurrChatDim", "Comment")
  set("PurrChatCode", "Normal")
  set("PurrChatNote", "DiagnosticWarn")
  set("PurrChatKey", "Special")
end
M.set_hl = set_hl
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("purr.ask.hl", {}),
  callback = set_hl,
})

local function title(t) return t.id .. " · " .. M.where(t.anchor) end

--- The windows showing `b` that follow its end: their cursor is on the last
--- line. A window scrolled back to read stays where it is.
local function following(b)
  local n = vim.api.nvim_buf_line_count(b)
  return vim.tbl_filter(function(w) return vim.api.nvim_win_get_cursor(w)[1] >= n end, vim.fn.win_findbuf(b))
end

local function cursor_end(b, wins)
  for _, w in ipairs(wins) do
    if vim.api.nvim_win_is_valid(w) and vim.api.nvim_win_get_buf(w) == b then
      vim.api.nvim_win_set_cursor(w, { vim.api.nvim_buf_line_count(b), 0 })
    end
  end
end

M.snippets = {} -- thread id -> the anchored lines, read once

--- The anchored code as virtual lines under the title (the winbar).
local function snippet_lines(t)
  if not M.snippets[t.id] then
    local ok, sel = pcall(M.selection, t.anchor)
    M.snippets[t.id] = ok and sel or {}
  end
  local rows, more = M.snippet(M.snippets[t.id], t.anchor.startLine, M.SNIPPET_LINES)
  if #rows == 0 then return nil end
  local width = #tostring(rows[#rows][1])
  local out = {}
  for _, r in ipairs(rows) do
    table.insert(out, { { ("%" .. width .. "d │ "):format(r[1]), "PurrChatDim" }, { r[2], "PurrChatCode" } })
  end
  if more > 0 then
    table.insert(out, { { (" "):rep(width) .. " │ ", "PurrChatDim" },
      { ("… %d more line%s"):format(more, more == 1 and "" or "s"), "PurrChatDim" } })
  end
  return out
end

--- A header line drawn over its "## …" text: a coloured bar and label. The
--- padding has no group of its own, so a question's tint shows through.
local function header_chunks(d, line)
  local chunks = d.kind == "you" and { { "▍ You", "PurrChatYou" } }
    or { { "▍ Claude", "PurrChatClaude" }, d.model and { " · " .. d.model, "PurrChatDim" } or nil }
  local w = 0
  for _, c in ipairs(chunks) do w = w + vim.fn.strdisplaywidth(c[1]) end
  local pad = vim.fn.strdisplaywidth(line) - w
  if pad > 0 then table.insert(chunks, { (" "):rep(pad) }) end
  return chunks
end

--- The title of the thread on the winbar of every window showing the chat.
local function title_bar(b, t)
  local bar = "%#PurrChatTitle#" .. title(t):gsub("%%", "%%%%")
  for _, w in ipairs(vim.fn.win_findbuf(b)) do
    vim.api.nvim_set_option_value("winbar", bar, { scope = "local", win = w })
  end
end

--- While thread `t` answers, a status line under the last line (spinner,
--- last tool, how to stop).
local function draw_live(b, t)
  vim.api.nvim_buf_clear_namespace(b, live_ns, 0, -1)
  local run = M.runs[t.id]
  if not run then return end
  local k = purr().config.keys
  vim.api.nvim_buf_set_extmark(b, live_ns, vim.api.nvim_buf_line_count(b) - 1, 0, { virt_lines = { {
    { M.SPINNER[(run.frame or 0) % #M.SPINNER + 1] .. " ", "PurrChatClaude" },
    { run.status or "thinking", "PurrChatDim" },
    { "  " .. k.cancel, "PurrChatKey" }, { " stops", "PurrChatDim" } } } })
end

local GAP = { { { " " } } } -- a blank virtual line between turns

--- Draw the title, the anchored code, the headers, the gaps between turns,
--- the questions' tint, tool lines and notes of thread `t` over the chat
--- buffer's text.
local function decorate(b, t)
  set_hl()
  vim.api.nvim_buf_clear_namespace(b, hl_ns, 0, -1)
  title_bar(b, t)
  local lines = vim.api.nvim_buf_get_lines(b, 0, -1, false)
  -- The anchored code goes above the first turn, which follows an empty first
  -- line: virtual lines above a buffer's first line only show once scrolled
  -- past it. Hanging it below that empty line instead made Neovim 0.13
  -- segfault in decor_virt_lines when a chat window's cursor moved (with the
  -- turns' gaps drawn too), so every block of virtual lines here sits above a header.
  local snippet = snippet_lines(t) or {}
  table.insert(snippet, GAP[1])
  for _, d in ipairs(M.decorations(lines, t)) do
    local line = lines[d.row + 1]
    if d.kind == "you" or d.kind == "claude" then
      local o = { virt_text_pos = "overlay", virt_text = header_chunks(d, line), hl_mode = "combine",
        line_hl_group = d.kind == "you" and "PurrChatYouBg" or nil }
      vim.api.nvim_buf_set_extmark(b, hl_ns, d.row, 0, o)
      -- a blank line above each turn; above the first one, the anchored code too
      vim.api.nvim_buf_set_extmark(b, hl_ns, d.row, 0, { virt_lines = d.row == 1 and snippet or GAP,
        virt_lines_above = true })
      if d.usage then
        vim.api.nvim_buf_set_extmark(b, hl_ns, d.row, 0, { virt_text_pos = "eol",
          virt_text = { { M.usage_short(d.usage), "PurrChatDim" } } })
      end
    elseif d.kind == "you_text" then
      vim.api.nvim_buf_set_extmark(b, hl_ns, d.row, 0, { line_hl_group = "PurrChatYouBg" })
    elseif d.kind == "tool" or d.kind == "note" then
      vim.api.nvim_buf_set_extmark(b, hl_ns, d.row, 0, { end_col = #line, priority = 200,
        hl_group = d.kind == "tool" and "PurrChatDim" or "PurrChatNote" })
    end
  end
  draw_live(b, t)
end

--- Draw thread `t` into the chat buffer (when it is the one shown). Windows
--- on its last line follow; `jump` moves every window showing it to the end.
function M.draw(t, jump)
  if M.shown ~= t.id then return end
  local b = M.buf()
  local run = M.runs[t.id]
  local lines = M.render(t, run and run.model, run and run.view)
  table.insert(lines, 1, "") -- the anchored code is drawn under it (decorate)
  local wins = jump and vim.fn.win_findbuf(b) or following(b)
  vim.bo[b].modifiable = true
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.bo[b].modifiable = false
  vim.bo[b].modified = false
  decorate(b, t)
  cursor_end(b, wins)
end

--- The spinner of running answers: one timer while any answer runs.
local spinner
local function spin()
  if spinner then return end
  spinner = vim.uv.new_timer()
  spinner:start(100, 100, vim.schedule_wrap(function()
    if not next(M.runs) then
      if spinner then spinner:stop(); spinner:close(); spinner = nil end
      return
    end
    local run = M.shown and M.runs[M.shown]
    local t = run and by_id(M.shown)
    if t then
      run.frame = (run.frame or 0) + 1
      draw_live(M.buf(), t)
    end
  end))
end

--- Append `text` at the end of the chat buffer (while thread `t` streams in).
local function append(t, text)
  if M.shown ~= t.id then return end
  local b = M.buf()
  local wins = following(b)
  local last = vim.api.nvim_buf_line_count(b) - 1
  local col = #vim.api.nvim_buf_get_lines(b, last, last + 1, false)[1]
  vim.bo[b].modifiable = true
  vim.api.nvim_buf_set_text(b, last, col, last, col, vim.split(text, "\n", { plain = true }))
  vim.bo[b].modifiable = false
  vim.bo[b].modified = false
  decorate(b, t)
  cursor_end(b, wins)
end

--- The window showing the chat: the Purr panel on its `chat` view. Opens it if needed.
local function chat_win()
  local b = M.buf()
  local panel = require("purr.panel")
  if not panel.state then return nil end
  local w = panel.win()
  if not (w and panel.state.view == "chat" and vim.api.nvim_win_get_buf(w) == b) then panel.show("chat") end
  return panel.win()
end

--- Make `id` the shown thread: the input's text becomes the draft of the
--- thread shown before, and the new thread's draft (if any) the input's.
local function switch_to(id)
  if M.shown == id then return end
  if M.shown then
    local q = M.input_text()
    M.drafts[M.shown] = q ~= "" and q or nil
  end
  M.shown = id
  local draft = M.drafts[id]
  M.drafts[id] = nil
  if draft or M.input_text() ~= "" then set_input(draft or "") end
end

--- Show thread `t` in the chat (keeping a half-typed question of the one shown
--- before); `focus` moves the cursor to the input. Returns buffer, window.
function M.show(t, focus)
  local b = M.buf()
  local changed = M.shown ~= t.id
  switch_to(t.id)
  local w = chat_win()
  if changed or vim.api.nvim_buf_line_count(b) < 2 then M.draw(t, true) end
  local panel = require("purr.panel")
  local iw = w and panel.input_win(true)
  if focus and (iw or w) then vim.api.nvim_set_current_win(iw or w) end
  return b, w
end

--- The last thread asked, for an empty chat view.
function M.last_thread()
  local list = threads()
  for i = #list, 1, -1 do if #list[i].messages > 0 then return list[i] end end
end

--- The panel switched to `chat`: draw the shown (or last) thread. Returns
--- true when the chat buffer holds a thread.
function M.on_show()
  local t = (M.shown and by_id(M.shown)) or M.last_thread()
  if not t then return false end
  if M.shown ~= t.id then
    switch_to(t.id)
    M.draw(t, true)
  else
    title_bar(M.buf(), t)
  end
  return true
end

--- Stop the running answer of thread `id`, if any.
function M.cancel(id)
  local run = M.runs[id]
  if not run then return false end
  run.cancelled = true
  pcall(function() run.proc:kill("sigterm") end)
  return true
end

-- Asking --------------------------------------------------------------------------

--- The selected lines of `a`, from the working tree (or a buffer of it), else git.
function M.selection(a)
  local s = session()
  local f = file_rec(a.file) or { path = a.file }
  local lines
  if a.side == "base" then
    lines = require("purr.git").show(s.top, s.target.base, f.old_path or f.path)
  elseif s.from_disk then
    local path = s.top .. "/" .. a.file
    local b = vim.fn.bufnr(path)
    lines = b > 0 and vim.api.nvim_buf_is_loaded(b) and vim.api.nvim_buf_get_lines(b, 0, -1, false)
      or (vim.uv.fs_stat(path) and vim.fn.readfile(path))
  else
    lines = require("purr.git").show(s.top, s.target.headOid or s.target.head, a.file)
  end
  return vim.list_slice(lines or {}, a.startLine, a.endLine)
end

--- Where the whole diff goes for the agent, relative to the checkout's top.
function M.diff_rel(key) return ".purr/" .. key .. "/diff.patch" end

--- The diff's path as the agent sees it: relative when the agent runs in the
--- checkout that holds `.purr/`, absolute when it runs in a review worktree.
function M.diff_path(s)
  if s.top == s.home then return M.diff_rel(s.target.key) end
  return s.home .. "/" .. M.diff_rel(s.target.key)
end

--- Write the whole diff of the session's target to diff.patch, so the agent
--- can read it (it has no shell). Rewritten on every question: the working
--- tree may have changed. Returns true, or nil and an error.
function M.write_diff(s)
  local text, err = require("purr.git").diff_text(s.top, s.target.base, s.target.head)
  if not text then return nil, err end
  local path = s.home .. "/" .. M.diff_rel(s.target.key)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  if vim.fn.writefile(vim.split(text, "\n", { plain = true }), path, "b") ~= 0 then
    return nil, "cannot write " .. path
  end
  return true
end

--- The note before a follow-up in a thread whose first prompt did not name the diff.
function M.diff_note(path)
  return ("(The whole diff of the change is in %s; read or grep it for anything outside the selection.)")
    :format(path)
end

--- The first prompt for thread `t` with `question`.
function M.first_prompt(t, question, with_diff)
  local s = session()
  local g = s.guide
  local f = file_rec(t.anchor.file)
  local findings, comments = M.on_anchor(g, s.review and s.review.comments, t.anchor)
  return M.prompt({ target = s.target, guide = g, entry = g and f and require("purr.guide").entry(g, f),
    findings = findings, comments = comments, files = s.files,
    diff_path = with_diff and M.diff_path(s) or nil, anchor = t.anchor,
    selection = M.selection(t.anchor), hunks = M.hunks_on(f, t.anchor), question = question })
end

--- Ask `question` in thread `t`: a fresh session for the first question, a
--- resumed one for follow-ups. `strong` picks the stronger model. Returns
--- true when the question was taken (even if claude then failed to start).
function M.send(t, question, strong)
  local s = session()
  local cfg = purr().config
  question = vim.trim(question or "")
  if question == "" then return notify("type a question in the input under the chat, then <CR>") end
  if M.runs[t.id] then return notify(t.id .. " is still answering; " .. cfg.keys.cancel .. " stops it") end
  if vim.fn.executable(cfg.claude) ~= 1 then
    return notify(("`%s` not found on PATH; the chat needs the Claude Code CLI"):format(cfg.claude), vim.log.levels.ERROR)
  end
  if t.strong then strong, t.strong = true, nil end
  local model = strong and cfg.strong_model or cfg.model
  local fresh = not t.sessionId
  local dok, derr = M.write_diff(s)
  if not dok then notify("chat: the whole diff is not available: " .. tostring(derr), vim.log.levels.WARN) end
  local input = fresh and M.first_prompt(t, question, dok) or question
  -- a thread started before purr wrote the diff learns where it is now
  if not fresh and dok and not t.diff then input = M.diff_note(M.diff_path(s)) .. "\n\n" .. question end
  if dok then t.diff = true end
  M.last_input = input
  table.insert(t.messages, { role = "user", text = question, at = now() })
  t.model = model
  local answer = { role = "assistant", model = model, text = "", tools = {} }
  -- view: the text and tool lines shown; status: what the status line says
  local run = { model = model, answer = answer, view = "", status = "thinking" }
  M.runs[t.id] = run
  spin()
  save(t)
  M.draw(t, true)
  M.update_input()
  local parser, stderr = M.parser(), {}
  local root = vim.fn.resolve(s.top)

  local function handle(events)
    for _, ev in ipairs(events) do
      if ev.kind == "session" and ev.id then
        if fresh and not t.sessionId then t.sessionId = ev.id end
      elseif ev.kind == "text" then
        answer.text = answer.text .. ev.text
        run.view = run.view .. ev.text
        run.status = "answering"
        append(t, ev.text)
      elseif ev.kind == "tool" then
        table.insert(answer.tools, ev.name)
        run.status = M.tool_text(ev, root)
        local note = "_› " .. run.status .. "_\n"
        local sep = (run.view ~= "" and not run.view:match("\n$")) and "\n" or ""
        run.view = run.view .. sep .. note
        append(t, sep .. note)
      elseif ev.kind == "result" then
        run.result = ev
      end
    end
  end

  local function finish(code)
    handle(parser.finish())
    M.runs[t.id] = nil
    local res = run.result
    if res then
      t.sessionId = res.session_id or t.sessionId
      answer.usage = M.usage(res)
      if answer.text == "" and res.text then answer.text = res.text end
      if res.error then answer.note = res.error end
    end
    if run.cancelled then
      answer.note = "cancelled"
    elseif not res then
      local err = vim.trim(table.concat(stderr))
      answer.note = ("claude exited with code %s%s"):format(code, err ~= "" and (": " .. err) or "")
    end
    answer.text = vim.trim(answer.text)
    if #answer.tools == 0 then answer.tools = nil end
    if answer.text == "" and not answer.note then answer.note = "no answer" end
    answer.at = now()
    table.insert(t.messages, answer)
    save(t)
    M.draw(t)
    if answer.usage and not run.cancelled then notify(("%s answered · %s"):format(t.id, M.usage_text(answer.usage))) end
  end

  local ok, proc = pcall(vim.system, M.args({ model = model, resume = not fresh and t.sessionId or nil, cmd = cfg.claude,
    -- in a worktree review, the diff is in .purr/<key>/ of the other checkout
    add_dir = s.top ~= s.home and store.dir(s.home, s.target.key) or nil }), {
    cwd = s.top, stdin = input, text = true,
    stdout = function(_, data) if data then vim.schedule(function() handle(parser.feed(data)) end) end end,
    stderr = function(_, data) if data then table.insert(stderr, data) end end,
  }, function(obj) vim.schedule(function() finish(obj.code) end) end)
  if not ok then
    M.runs[t.id] = nil
    answer.tools = nil
    answer.note = "could not start claude: " .. tostring(proc)
    answer.at = now()
    table.insert(t.messages, answer)
    save(t)
    M.draw(t)
    return true
  end
  run.proc = proc
  return true
end

--- Open the thread for `anchor` ({ file, startLine, endLine, side }): the one
--- with this anchor, else (`covering`) one covering its first line, else a
--- new one. Asks `question` if given, else focuses the input.
function M.start(anchor, question, strong, covering)
  local list = threads()
  local t
  for _, x in ipairs(list) do
    if #x.messages > 0 and vim.deep_equal(x.anchor, anchor) then t = x end
  end
  if not t and covering then t = M.at(list, anchor.file, anchor.side, anchor.startLine)[1] end
  if not t then
    for i = #list, 1, -1 do -- drop threads opened but never asked
      if #list[i].messages == 0 and not M.runs[list[i].id] then table.remove(list, i) end
    end
    t = { id = M.next_id(list), anchor = anchor, messages = {} }
    table.insert(list, t)
  end
  if strong then t.strong = true end
  local b, w = M.show(t, true)
  if question and question ~= "" then
    M.send(t, question, strong)
  elseif w then
    M.update_input() -- the winbar names the strong model
    vim.cmd.startinsert({ bang = true })
  end
  return t, b
end

--- The anchor at lines l1..l2 of the current buffer, or nil, err.
function M.anchor_here(l1, l2)
  if l2 < l1 then l1, l2 = l2, l1 end
  local ov = require("purr.overlay")
  local i, side = ov.file_of(vim.api.nvim_get_current_buf())
  if not i then return nil, "not a file of this review" end
  return { file = session().files[i].path, startLine = l1, endLine = l2, side = side }
end

--- :[range]Purr ask[!] [question] (and a / A, <localleader>a / <localleader>A). In the
--- chat or its input: send the question (else the input's) as a follow-up.
function M.ask(o, question)
  o = o or {}
  question = vim.trim(question or "")
  if vim.b.purr_chat or vim.b.purr_chat_input then
    if question == "" then return M.send_input(o.bang) end
    local t = M.shown and by_id(M.shown)
    if not t then return notify("no chat here: ask about a line first") end
    return M.send(t, question, o.bang)
  end
  local ranged = (o.range or 0) > 0
  local l = vim.api.nvim_win_get_cursor(0)[1]
  local a, err = M.anchor_here(ranged and o.line1 or l, ranged and o.line2 or l)
  if not a then return notify(err, vim.log.levels.WARN) end
  return M.start(a, question, o.bang, not ranged)
end

--- `a` in the comment float: ask about comment/finding `x`.
function M.ask_about(x)
  if not x.file or x.fileLevel or not x.line then return notify("ask about a line comment, not a file one") end
  return M.start({ file = x.file, startLine = x.line, endLine = x.endLine or x.line, side = x.side or "head" })
end

-- The chat history: the chats in the panel's chat view, <CR> opens one -----------

M.hist = nil -- { buf, rows = { line -> thread id } }
local hist_ns = vim.api.nvim_create_namespace("purr.chat.history")

--- The history's lines: a title, one row per chat (id, place, first
--- question), the shown one marked. Returns lines, rows (line -> id), hls.
function M.history_lines(list, shown)
  local lines, rows = { "Chats", "" }, {}
  local hls = { { 0, 0, 5, "PurrChatTitle" } }
  for _, t in ipairs(list) do
    if #t.messages > 0 then
      local mark = t.id == shown and "▸ " or "  "
      local head = ("%s%-4s %s"):format(mark, t.id, M.where(t.anchor))
      table.insert(lines, head .. "  " .. first_question(t))
      rows[#lines] = t.id
      table.insert(hls, { #lines - 1, 2, 2 + #t.id, "PurrChatClaude" })
      table.insert(hls, { #lines - 1, #head + 2, #lines[#lines], "PurrChatDim" })
    end
  end
  if #lines == 2 then
    table.insert(lines, "  No chats yet: ask about a line first")
    table.insert(hls, { 2, 0, #lines[3], "PurrChatDim" })
  end
  return lines, rows, hls
end

local function hist_buf()
  if M.hist and vim.api.nvim_buf_is_valid(M.hist.buf) then return M.hist.buf end
  local b = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, b, ("purr: %s chats"):format(session().target.key))
  vim.bo[b].bufhidden, vim.bo[b].modifiable, vim.bo[b].filetype = "hide", false, "purr-history"
  M.hist = { buf = b, rows = {} }
  local function map(lhs, fn, desc) vim.keymap.set("n", lhs, fn, { buffer = b, nowait = true, desc = "purr: " .. desc }) end
  map("<CR>", function() M.open_row(vim.api.nvim_win_get_cursor(0)[1]) end, "open the chat")
  map(purr().config.keys.history, M.history, "back to the chat")
  map("q", hide, "hide the panel")
  map("<Tab>", function() require("purr.panel").cycle() end, "next panel view")
  return b
end

--- Whether the panel shows the history.
function M.history_shown()
  local w = require("purr.panel").win()
  return w ~= nil and M.hist ~= nil and vim.api.nvim_win_get_buf(w) == M.hist.buf
end

--- Draw the history into its buffer.
function M.render_history()
  local b = hist_buf()
  local lines, rows, hls = M.history_lines(threads(), M.shown)
  M.hist.rows = rows
  vim.bo[b].modifiable = true
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  vim.bo[b].modifiable = false
  set_hl()
  vim.api.nvim_buf_clear_namespace(b, hist_ns, 0, -1)
  for _, h in ipairs(hls) do vim.api.nvim_buf_set_extmark(b, hist_ns, h[1], h[2], { end_col = h[3], hl_group = h[4] }) end
end

--- H in the chat: the history in the panel, or back to the chat.
function M.history()
  local panel = require("purr.panel")
  if not panel.state then return notify("no review open") end
  if M.history_shown() then return panel.show("chat") end
  if not (panel.win() and panel.state.view == "chat") then panel.show("chat") end
  M.render_history()
  local w = panel.win()
  vim.api.nvim_win_set_buf(w, M.hist.buf)
  vim.api.nvim_set_option_value("winbar", "", { scope = "local", win = w })
  panel.input_win(false)
  vim.api.nvim_set_current_win(w)
  local first = 3
  for l, id in pairs(M.hist.rows) do if id == M.shown then first = l end end
  pcall(vim.api.nvim_win_set_cursor, w, { first, 0 })
end

--- <CR> in the history: the chat's lines in the code window, the chat in the panel.
function M.open_row(l)
  local t = M.hist and M.hist.rows[l] and by_id(M.hist.rows[l])
  if not t then return end
  local s, ov, a = session(), require("purr.overlay"), t.anchor
  for i, f in ipairs(s.files) do
    if f.path == a.file then
      local line = a.startLine
      if a.side == "base" and f.status ~= "deleted" then line = ov.map_line(f, "base", line) end
      ov.open_file(i, line, true)
      break
    end
  end
  M.show(t, true)
end

--- :Purr chat: show / hide the chat.
function M.toggle()
  require("purr.panel").toggle("chat")
end

--- :Purr threads: the threads in the quickfix list (and open it).
function M.list(open)
  local s = session()
  local items = {}
  for _, t in ipairs(threads()) do
    if #t.messages > 0 then
      local a = t.anchor
      local item = { lnum = a.startLine, end_lnum = a.endLine, col = 1, user_data = t.id,
        text = ("%s%s  %s"):format(t.id, a.side == "base" and " (base)" or "", first_question(t)) }
      local f = file_rec(a.file)
      if a.side == "head" and s.from_disk then
        item.filename = s.top .. "/" .. a.file
      elseif f then
        local rev = a.side == "base" and s.target.base or (s.target.headOid or s.target.head)
        item.bufnr = require("purr.overlay").show_buf(s, rev,
          a.side == "base" and (f.old_path or f.path) or f.path, a.side)
      end
      table.insert(items, item)
    end
  end
  vim.fn.setqflist({}, list_open() and "r" or " ", { title = M.LIST_TITLE, items = items })
  if open ~= false then
    if #items == 0 then return notify("no chat threads yet: ask about a line first") end
    vim.cmd("botright copen")
  end
  return items
end

--- End of the session: stop every answer, forget the chat state.
function M.stop()
  for id in pairs(M.runs) do M.cancel(id) end
  M.shown, M.drafts, M.snippets = nil, {}, {}
  for _, b in pairs({ own = M.own, input = M.inbuf }) do
    if vim.api.nvim_buf_is_valid(b) then pcall(vim.api.nvim_buf_delete, b, { force = true }) end
  end
  M.own, M.inbuf = nil, nil
end

vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("purr.ask", {}),
  callback = function() for id in pairs(M.runs) do M.cancel(id) end end,
})

return M
