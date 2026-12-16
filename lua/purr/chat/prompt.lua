-- Chats, the pure parts: the prompt, the `claude` command line, the stream-json
-- parser, usage, the transcript and its decorations, the history's lines.
local util = require("purr.util")

local M = {}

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
  if u.turns then table.insert(parts, util.plural(u.turns, "turn")) end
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
    if n == "Read" then return "read " .. util.plural(c, "file") end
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


--- The first line of the first question of thread `t`.
function M.first_question(t)
  for _, m in ipairs(t.messages) do
    if m.role == "user" then return vim.split(m.text, "\n", { plain = true })[1] end
  end
  return ""
end

--- Where the whole diff goes for the agent, relative to the checkout's top.
function M.diff_rel(key) return ".purr/" .. key .. "/diff.patch" end

--- The note before a follow-up in a thread whose first prompt did not name the diff.
function M.diff_note(path)
  return ("(The whole diff of the change is in %s; read or grep it for anything outside the selection.)")
    :format(path)
end

--- The history's lines: a title, one row per chat (id, place, first
--- question), the shown one marked. Returns lines, rows (line -> id), hls.
function M.history_lines(list, shown)
  local lines, rows = { "Chats", "" }, {}
  local hls = { { 0, 0, 5, "PurrChatTitle" } }
  for _, t in ipairs(list) do
    if #t.messages > 0 then
      local mark = t.id == shown and "▸ " or "  "
      local head = ("%s%-4s %s"):format(mark, t.id, M.where(t.anchor))
      table.insert(lines, head .. "  " .. M.first_question(t))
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

return M
