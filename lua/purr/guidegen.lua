-- :Purr guide: write guide.json for the open review with a background `claude -p` run, locked down like a
-- chat (read and search tools only). purr gives the agent the target, the files changed and the whole diff in
-- .purr/<key>/diff.patch, so it needs no shell, git or gh. The answer goes through the same validation as any
-- other guide producer's (guide.check) before it is written.
local store = require("purr.store")

local M = {}

-- A guide is one careful pass over the whole change: more turns than a chat.
M.MAX_TURNS = 40
M.MODELS = { "opus", "sonnet", "haiku" }
M.INSTRUCTIONS = "skills/purr-guide/guide.md" -- on the runtimepath; the skill reads the same file

M.RULES = table.concat({
  "You write a reading guide (guide.json) for purr, a code review tool, for one change under review.",
  "The change is checked out in the current directory; read files there when you need them.",
  "You cannot run git or gh: the prompt gives the target and the files changed,",
  "and names a file with the whole diff; read or grep it.",
  "You can only read and search files: you cannot edit, write files, run commands or use the network.",
  "Answer with the guide JSON only, in one ```json block, and nothing else.",
}, " ")

local function purr() return require("purr") end
local function ask() return require("purr.ask") end
local function notify(msg, level) purr().notify(msg, level) end

-- Pure parts ---------------------------------------------------------------------

--- The guide's `target` for target.json `t`.
function M.target_json(t)
  if t.kind == "pr" then return { kind = "pr", number = t.number } end
  if t.kind == "branch" then return { kind = "branch", branch = t.branch } end
  return { kind = "changes" }
end

--- target_json as JSON text, keys in a fixed order (vim.json.encode's order is not).
function M.target_text(t)
  local j = M.target_json(t)
  if j.kind == "pr" then return ('{"kind": "pr", "number": %d}'):format(j.number) end
  if j.kind == "branch" then return ('{"kind": "branch", "branch": %s}'):format((vim.json.encode(j.branch):gsub("\\/", "/"))) end
  return '{"kind": "changes"}'
end

local function short(oid) return oid and oid:sub(1, 12) end

--- The prompt for a guide run. ctx = { target (target.json), files (parsed diff),
--- diff_path, instructions (guide.md's text), model }.
function M.prompt(ctx)
  local t = ctx.target
  local out = {}
  local function add(s) table.insert(out, s) end
  add("Write a reading guide for purr for this change.")
  add("")
  add("Under review: " .. ask().target_line(t))
  if t.url then add("URL: " .. t.url) end
  if t.author then add("Author: " .. t.author) end
  local head = t.headOid and (("%s (%s)"):format(t.branch or "head", short(t.headOid)))
    or ("the working tree" .. (t.branch and (" of " .. t.branch) or ""))
  add(("Base: %s (%s) → head: %s"):format(t.baseRef or "base", short(t.base) or "?", head))
  if t.kind == "pr" and t.body and vim.trim(t.body) ~= "" then
    add("")
    add("Description of the pull request:")
    add("<description>")
    add(vim.trim(t.body))
    add("</description>")
  end
  add("")
  add(("Files changed (whole diff: %s):"):format(ctx.diff_path))
  for _, l in ipairs(ask().files_lines(ctx.files)) do add(l) end
  add("")
  add("How to work:")
  add("- Read the whole diff (" .. ctx.diff_path .. ") first; grep it when it is big.")
  add("- Then read the changed files in the current directory around the hunks, and the callers, callees and")
  add("  tests outside the diff where it matters. They are the head version; line numbers are those of the")
  add("  head files. The base version is not on disk: the diff's removed lines are all you have of it, and")
  add("  base line numbers come from its hunk headers.")
  add("")
  add("Answer with the guide JSON and nothing else, in one ```json block. purr validates it and shows you")
  add("the errors, if any. Use exactly:")
  local fields = { ('"version": 2'), ('"target": ' .. M.target_text(t)) }
  if t.headOid then table.insert(fields, ('"head": "%s"'):format(t.headOid)) end
  table.insert(fields, ('"by": "claude %s / :Purr guide"'):format(ctx.model))
  add("  " .. table.concat(fields, ", "))
  add("")
  add("<instructions>")
  add(vim.trim(ctx.instructions))
  add("</instructions>")
  return table.concat(out, "\n")
end

--- The guide JSON in an answer: the last ```json block, else the whole answer
--- when it is bare JSON (an object). Returns the JSON text or nil.
function M.extract(answer)
  if type(answer) ~= "string" then return nil end
  local last
  for block in answer:gmatch("```json[ \t]*\r?\n(.-)\r?\n[ \t]*```") do last = block end
  if last then return vim.trim(last) end
  local bare = vim.trim(answer)
  if bare:sub(1, 1) == "{" and bare:sub(-1) == "}" then return bare end
  return nil
end

--- The follow-up that asks for a corrected guide.
function M.retry_prompt(errors)
  local out = { "purr could not use that guide:" }
  for _, e in ipairs(errors) do table.insert(out, "- " .. e) end
  table.insert(out, "")
  table.insert(out, "Fix every error and answer again with the whole guide JSON only, in one ```json block.")
  return table.concat(out, "\n")
end

--- "6 sections, 1 required finding"
function M.counts(g)
  local required = 0
  for _, f in ipairs(g.findings or {}) do if f.severity == "required" then required = required + 1 end end
  local n = #(g.sections or {})
  return ("%d section%s, %d required finding%s"):format(n, n == 1 and "" or "s", required, required == 1 and "" or "s")
end

--- The first sentence (at most the first line) of a guide summary, for a notification.
function M.first_sentence(text)
  local line = vim.split(vim.trim(text or ""), "\n", { plain = true })[1]
  return line:match("^(.-[.!?])%s+%u") or line
end

--- Two usages (ask.usage) added up.
function M.add_usage(a, b)
  if not a then return b end
  if not b then return a end
  local function sum(x, y) return (x or y) and ((x or 0) + (y or 0)) or nil end
  return { input = a.input + b.input, cached = a.cached + b.cached, output = a.output + b.output,
    cost = sum(a.cost, b.cost), turns = sum(a.turns, b.turns) }
end

-- The run ---------------------------------------------------------------------------

--- The running guide, or nil: { session, model, proc, status, frame, usage, cancelled }.
M.run = nil

function M.path(s, name) return store.dir(s.home, s.target.key) .. "/" .. (name or "guide.json") end

--- The guide-writing instructions (guide.md, from the runtimepath), or nil.
function M.instructions()
  local path = vim.api.nvim_get_runtime_file(M.INSTRUCTIONS, false)[1]
  if not path then return nil end
  return table.concat(vim.fn.readfile(path), "\n")
end

--- What the panel's statusline shows while a guide is written: "⠋ guide · Read app/authz.py".
function M.status()
  local r = M.run
  if not r then return nil end
  local sp = ask().SPINNER
  return ("%s guide · %s"):format(sp[(r.frame or 0) % #sp + 1], r.status or "starting")
end

local function redraw()
  pcall(vim.cmd, "redrawstatus!")
end

local timer
local function spin()
  if timer then return end
  timer = vim.uv.new_timer()
  timer:start(100, 100, vim.schedule_wrap(function()
    if not M.run then
      if timer then timer:stop(); timer:close(); timer = nil end
      return
    end
    M.run.frame = (M.run.frame or 0) + 1
    redraw()
  end))
end

--- Stop the running guide, if any. Returns true when one was running.
function M.stop()
  local r = M.run
  if not r then return false end
  r.cancelled = true
  M.run = nil
  pcall(function() r.proc:kill("sigterm") end)
  redraw()
  return true
end

local function write(path, text)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  return vim.fn.writefile(vim.split(text, "\n", { plain = true }), path) == 0
end

--- The guide landed: write it, refresh the review where it stands, say so.
local function land(r, text, g)
  local s = r.session
  if not write(M.path(s), text) then return notify("cannot write " .. M.path(s), vim.log.levels.ERROR) end
  vim.fn.delete(M.path(s, "guide.rejected.json"))
  -- refresh() keeps every window on its buffer and line: only the panel and the boxes change
  purr().refresh()
  notify(("guide ready: %s%s\n%s"):format(M.counts(g), r.usage and (" · " .. ask().usage_text(r.usage)) or "",
    M.first_sentence(g.summary)))
end

--- The answer of attempt `r.attempt` is in: check it, then land it, ask
--- again once, or give up.
local function judge(r, answer)
  local s = r.session
  local text = M.extract(answer)
  local g, res
  if text then
    g, res = require("purr.guide").check_text(s.home, s.target, s.files, text)
  else
    res = { errors = { "no guide JSON in the answer (expected one ```json block)" } }
  end
  if g then return land(r, text, g) end
  if r.attempt == 1 and r.session_id then
    notify(("guide: the answer has %d error%s, asking for a fix: %s"):format(#res.errors,
      #res.errors == 1 and "" or "s", res.errors[1]), vim.log.levels.WARN)
    return M.attempt(r, M.retry_prompt(res.errors))
  end
  write(M.path(s, "guide.rejected.json"), text or answer or "")
  notify(("guide rejected (kept in %s): %s"):format(M.path(s, "guide.rejected.json"), res.errors[1]),
    vim.log.levels.ERROR)
end

--- Run `claude` once for `r` with `input` (a fresh session, or resumed after the first attempt).
function M.attempt(r, input)
  local s, cfg = r.session, purr().config
  r.attempt = (r.attempt or 0) + 1
  r.status = r.attempt == 1 and "starting" or "fixing"
  local parser, stderr, text = ask().parser(), {}, {}
  local result
  local root = vim.fn.resolve(s.top)
  local function handle(events)
    for _, ev in ipairs(events) do
      if ev.kind == "session" and ev.id then
        r.session_id = r.session_id or ev.id
      elseif ev.kind == "text" then
        table.insert(text, ev.text)
        r.status = "writing"
      elseif ev.kind == "tool" then
        r.status = ask().tool_text(ev, root)
      elseif ev.kind == "result" then
        result = ev
      end
    end
  end
  local function finish(code)
    if r.cancelled or M.run ~= r then return end
    handle(parser.finish())
    if result then
      r.session_id = result.session_id or r.session_id
      r.usage = M.add_usage(r.usage, ask().usage(result))
    end
    -- the result holds the final message; the streamed text is the fallback
    local answer = (result and result.text and result.text ~= "") and result.text or table.concat(text)
    M.run = nil -- judge may start the next attempt
    redraw()
    if not result or (result.error and vim.trim(answer) == "") then
      local err = result and result.error or vim.trim(table.concat(stderr))
      return notify(("guide: claude %s%s"):format(result and "failed" or ("exited with code " .. tostring(code)),
        err ~= "" and (": " .. err) or ""), vim.log.levels.ERROR)
    end
    if purr().session ~= s then return end
    judge(r, answer)
  end
  local ok, proc = pcall(vim.system, ask().args({ model = r.model, cmd = cfg.claude, max_turns = M.MAX_TURNS,
    rules = M.RULES, resume = r.attempt > 1 and r.session_id or nil,
    add_dir = s.top ~= s.home and store.dir(s.home, s.target.key) or nil }), {
    cwd = s.top, stdin = input, text = true,
    stdout = function(_, data) if data then vim.schedule(function() if M.run == r then handle(parser.feed(data)) end end) end end,
    stderr = function(_, data) if data then table.insert(stderr, data) end end,
  }, function(obj) vim.schedule(function() finish(obj.code) end) end)
  if not ok then
    M.run = nil
    return notify("guide: could not start claude: " .. tostring(proc), vim.log.levels.ERROR)
  end
  r.proc = proc
  M.run = r
  spin()
  return proc
end

--- :Purr guide [model]: write the guide for the open review in the background.
function M.start(model)
  local s, cfg = purr().session, purr().config
  if not s then return notify("no review open: :Purr [target]", vim.log.levels.WARN) end
  if M.run then
    local r = M.run
    local mins = math.floor((vim.uv.now() - (r.started or vim.uv.now())) / 60000)
    local msg = ("A guide is being written with %s (%s, %s). Stop it?"):format(r.model, r.status or "starting",
      mins < 1 and "under a minute" or (mins .. " min"))
    if vim.fn.confirm(msg, "&Stop\n&Keep going", 2) == 1 then
      M.stop()
      notify("guide stopped")
    end
    return
  end
  if vim.fn.executable(cfg.claude) ~= 1 then
    return notify(("`%s` not found on PATH; :Purr guide needs the Claude Code CLI"):format(cfg.claude),
      vim.log.levels.ERROR)
  end
  if vim.fn.filereadable(M.path(s)) == 1
    and vim.fn.confirm(M.path(s) .. " exists. Replace it with a new guide?", "&Replace\n&Keep it", 2) ~= 1 then
    return
  end
  local instructions = M.instructions()
  if not instructions then return notify(M.INSTRUCTIONS .. " is not on the runtimepath", vim.log.levels.ERROR) end
  local dok, derr = ask().write_diff(s)
  if not dok then return notify("guide: cannot write the diff: " .. tostring(derr), vim.log.levels.ERROR) end
  model = (model and model ~= "") and model or cfg.guide_model
  local input = M.prompt({ target = s.target, files = s.files, diff_path = ask().diff_path(s),
    instructions = instructions, model = model })
  M.last_input = input
  local r = { session = s, model = model, started = vim.uv.now() }
  if M.attempt(r, input) then notify(("writing the guide with %s in the background"):format(model)) end
  return r
end

--- Completion for :Purr guide.
function M.complete(lead)
  return vim.tbl_filter(function(m) return m:find(lead, 1, true) == 1 end, M.MODELS)
end

vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("purr.guidegen", {}),
  callback = function() M.stop() end,
})

return M
