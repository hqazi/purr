-- Submit to GitHub: the submit buffer (open comments, body, verdict), payload building, the head-moved check, one
-- `gh api` call, then the posted comments are marked resolved.
local git = require("purr.git")
local store = require("purr.store")

local M = {}

M.EVENTS = { approve = "APPROVE", comment = "COMMENT", ["request-changes"] = "REQUEST_CHANGES" }
M.VERDICTS = "approve | comment | request-changes"

local function purr() return require("purr") end
local function cm() return require("purr.comments") end
local function notify(msg, level) purr().notify(msg, level) end

-- Pure ---------------------------------------------------------------------------------

--- "approve" | "comment" | "request-changes" (also "request_changes", "changes",
--- any case) → the GitHub event, or nil.
function M.event(verdict)
  local v = vim.trim(verdict or ""):lower():gsub("_", "-")
  if v == "changes" then v = "request-changes" end
  return M.EVENTS[v]
end

--- The verdict after `verdict` in approve → comment → request-changes → approve.
function M.cycle(verdict)
  local order = { "approve", "comment", "request-changes" }
  local ev = M.event(verdict)
  for i, v in ipairs(order) do
    if M.EVENTS[v] == ev then return order[i % #order + 1] end
  end
  return "comment"
end

--- The comment text as posted: the type as a bold prefix, praise excepted.
function M.text(c)
  local body = c.body or ""
  if not c.type or c.type == "praise" then return body end
  return ("**%s:** %s"):format(c.type, body)
end

--- owner/repo from the PR url.
function M.repo(t)
  return t.repo or (t.url or ""):match("github%.com/([^/]+/[^/]+)/pull/")
end

--- Split open comments into inline review comments and the ones that go in
--- the body (file-level, review-level, or not inside a changed hunk on their
--- side). `files` is the diff with GitHub's context (3 lines).
--- Returns { inline = { { comment = c, payload = {...} } }, folded = { c } }.
function M.split(comments, files)
  local idx = git.index(files or {})
  local out = { inline = {}, folded = {} }
  for _, c in ipairs(cm().open_list(comments)) do
    local side = c.side == "base" and "base" or "head"
    local path = c.file
    -- anchors name the head path (the old path only for deleted files)
    local f = path and (idx.head[path] or idx.base[path])
    local last = c.endLine or c.line
    if f and not c.fileLevel and c.line and git.in_hunk(f, side, c.line, last) then
      local gh_side = side == "base" and "LEFT" or "RIGHT"
      local p = { path = f.path, line = last, side = gh_side, body = M.text(c) }
      if last > c.line then p.start_line, p.start_side = c.line, gh_side end
      table.insert(out.inline, { comment = c, payload = p })
    else
      table.insert(out.folded, c)
    end
  end
  return out
end

--- The review body: the user's text, then the folded comments as `file:line — text`.
function M.body(text, folded)
  local parts = {}
  text = vim.trim(text or "")
  if text ~= "" then table.insert(parts, text) end
  if #folded > 0 then
    local lines = { "Comments outside the diff:", "" }
    for _, c in ipairs(folded) do
      local body = vim.split(M.text(c), "\n", { plain = true })
      local head = c.file and ("- `%s` — %s"):format(cm().location(c), body[1]) or ("- " .. body[1])
      table.insert(lines, head)
      for i = 2, #body do table.insert(lines, body[i] == "" and "" or "  " .. body[i]) end
    end
    table.insert(parts, table.concat(lines, "\n"))
  end
  return table.concat(parts, "\n\n")
end

--- The request body for POST repos/:repo/pulls/:n/reviews, and the split, or
--- nil and an error. `t` is target.json.
function M.payload(t, comments, files, text, event)
  if not event then return nil, "unknown verdict; use one of " .. M.VERDICTS end
  local parts = M.split(comments, files)
  local body = M.body(text, parts.folded)
  if event == "REQUEST_CHANGES" and body == "" then return nil, "request-changes needs a review body" end
  if event == "COMMENT" and body == "" and #parts.inline == 0 then
    return nil, "nothing to post: write a body or add comments"
  end
  local p = { commit_id = t.headOid, event = event, body = body }
  if #parts.inline > 0 then p.comments = vim.tbl_map(function(x) return x.payload end, parts.inline) end
  return p, parts
end

--- Mark the posted comments in `review` (in place): resolved, with the review url.
function M.mark_posted(review, parts, url)
  local ids = {}
  for _, x in ipairs(parts.inline) do ids[x.comment.id] = true end
  for _, c in ipairs(parts.folded) do ids[c.id] = true end
  for _, c in ipairs(review.comments) do
    if ids[c.id] then c.status, c.posted = "resolved", url end
  end
end

local HEAD = "Verdict: "
local BODY = "Body (markdown, up to the COMMENTS line):"
local LIST = "COMMENTS"

--- The submit buffer's lines.
function M.render(t, text, verdict, parts)
  local lines = {
    ("Review PR #%d: %s"):format(t.number, t.title or ""),
    HEAD .. verdict,
    ("  (%s; <Tab> cycles)  ·  :w posts after a confirm  ·  :q cancels"):format(M.VERDICTS),
    "", BODY, "",
  }
  vim.list_extend(lines, vim.split(text or "", "\n", { plain = true }))
  table.insert(lines, "")
  table.insert(lines, ("%s  %d inline · %d in the body (file-level or outside a changed hunk)")
    :format(LIST, #parts.inline, #parts.folded))
  if #parts.inline + #parts.folded == 0 then table.insert(lines, "  (none: c on a diff line to add one)") end
  local function add(c, how)
    table.insert(lines, ("  %s  %s  %s · %s"):format(c.id, cm().location(c), c.type or "note", how))
    for _, l in ipairs(vim.split(c.body or "", "\n", { plain = true })) do
      table.insert(lines, l == "" and "" or "      " .. l)
    end
  end
  for _, x in ipairs(parts.inline) do add(x.comment, "inline") end
  for _, c in ipairs(parts.folded) do add(c, "in the body") end
  return lines
end

--- Read the verdict and body back from the buffer lines, or nil and an error.
function M.parse(lines)
  local verdict, b, d
  for i, l in ipairs(lines) do
    if not verdict and l:sub(1, #HEAD) == HEAD then verdict = vim.trim(l:sub(#HEAD + 1)) end
    if not b and l == BODY then b = i end
    if b and not d and l:sub(1, #LIST) == LIST then d = i end
  end
  if not (verdict and b and d) then
    return nil, ("the %q, %q and %q lines are needed; :Purr submit again to start over"):format(HEAD, BODY, LIST)
  end
  return { verdict = verdict, text = vim.trim(table.concat(lines, "\n", b + 1, d - 1)) }
end

-- gh -----------------------------------------------------------------------------------

M.TIMEOUT = 60000

--- Run `gh` with `args` (and `stdin`) in `cwd`. Returns stdout, or nil and an error.
function M.gh(what, args, stdin, cwd)
  local ok, res = pcall(function()
    return vim.system(vim.list_extend({ "gh" }, args), { text = true, stdin = stdin, cwd = cwd }):wait(M.TIMEOUT)
  end)
  if not ok then return nil, tostring(res) end
  if res.code ~= 0 then
    local msg = vim.trim((res.stderr or "") .. "\n" .. (res.stdout or ""))
    return nil, ("%s failed: %s"):format(what, msg ~= "" and msg or ("exit " .. res.code))
  end
  return res.stdout
end

--- Ask before posting; tests replace this.
function M.confirm(msg)
  return vim.fn.confirm(msg, "&Post\n&Cancel", 2) == 1
end

-- The submit buffer -----------------------------------------------------------------

M.buf = nil
M.kept = nil -- { text, verdict } from a cancelled buffer

local function review_of(s) return store.read_review(s.top, s.target.key) end

local function state()
  local s = purr().session
  local files = git.diff(s.top, s.target.base, s.target.headOid, 3)
  if not files then notify("could not diff the PR; every comment goes in the body", vim.log.levels.WARN) end
  return s, review_of(s), files or {}
end

local function signature(comments)
  return vim.json.encode(vim.tbl_map(function(c) return { c.id, c.file, c.line, c.endLine or 0, c.side, c.body } end,
    cm().open_list(comments)))
end

local function draw(b, text, verdict)
  local s, review, files = state()
  vim.api.nvim_buf_set_lines(b, 0, -1, false, M.render(s.target, text, verdict, M.split(review.comments, files)))
  vim.b[b].purr_sig = signature(review.comments)
  vim.bo[b].modified = false
end

local function close(b)
  for _, w in ipairs(vim.fn.win_findbuf(b)) do pcall(vim.api.nvim_win_close, w, true) end
  if vim.api.nvim_buf_is_valid(b) then pcall(vim.api.nvim_buf_delete, b, { force = true }) end
end

--- Post the review in buffer `b`. Returns the review URL, or nil and an error.
function M.post(b)
  local form, err = M.parse(vim.api.nvim_buf_get_lines(b, 0, -1, false))
  if not form then return nil, err end
  M.kept = form
  local s, review, files = state()
  local t = s.target
  if vim.b[b].purr_sig ~= signature(review.comments) then
    draw(b, form.text, form.verdict)
    return nil, "the comments changed since this buffer was opened; check the list again and :w"
  end
  local payload, parts = M.payload(t, review.comments, files, form.text, M.event(form.verdict))
  if not payload then return nil, parts end
  local repo = M.repo(t)
  if not repo then return nil, "cannot tell the repo from the PR url" end
  local what = ("%s PR #%d with %d inline comment(s)%s?"):format(payload.event:lower():gsub("_", " "), t.number,
    #parts.inline, #parts.folded > 0 and (" and %d in the body"):format(#parts.folded) or "")
  if not M.confirm("Post the review: " .. what) then return nil, "not posted" end

  local pr = ("repos/%s/pulls/%d"):format(repo, t.number)
  local head, gerr = M.gh("checking the PR head", { "api", pr, "--jq", ".head.sha" }, nil, s.top)
  if not head then return nil, gerr end
  head = vim.trim(head)
  if head ~= t.headOid then
    return nil, ("the PR head moved on GitHub (%s, this review is of %s): pull, :Purr refresh and check again; nothing posted")
      :format(head:sub(1, 7), t.headOid:sub(1, 7))
  end
  local out, perr = M.gh("posting the review", { "api", "--method", "POST", pr .. "/reviews", "--input", "-" },
    vim.json.encode(payload), s.top)
  if not out then return nil, perr end
  local ok, res = pcall(vim.json.decode, out)
  local url = ok and type(res) == "table" and res.html_url or t.url or ""

  review = review_of(s)
  M.mark_posted(review, parts, url)
  local sok, serr = cm().save(s.top, t, review)
  if not sok then notify(serr, vim.log.levels.ERROR) end
  local st = require("purr.diffview").state
  require("purr").review_changed(review) -- real files and the panel
  if st and st.review ~= review then
    st.review = review
    cm().render(st)
  end
  M.kept = nil
  return url
end

--- Replace the buffer's Verdict line with the next verdict.
function M.cycle_verdict(b)
  for i, l in ipairs(vim.api.nvim_buf_get_lines(b, 0, -1, false)) do
    if l:sub(1, #HEAD) == HEAD then
      vim.api.nvim_buf_set_lines(b, i - 1, i, false, { HEAD .. M.cycle(l:sub(#HEAD + 1)) })
      return
    end
  end
end

--- `S` / :Purr submit: open the submit buffer (one, reused). PR targets only.
function M.open()
  local s = purr().session
  if not s then return notify("no review open", vim.log.levels.WARN) end
  if s.target.kind ~= "pr" then
    return notify(("this is a %s review, not a PR: nothing to submit. Comments stay in comments.md")
      :format(s.target.kind), vim.log.levels.WARN)
  end
  local b = M.buf
  if b and vim.api.nvim_buf_is_valid(b) then
    local w = vim.fn.win_findbuf(b)[1]
    if w then vim.api.nvim_set_current_win(w) else vim.cmd("botright split | buffer " .. b) end
  else
    b = vim.api.nvim_create_buf(false, true)
    M.buf = b
    vim.api.nvim_buf_set_name(b, "purr: submit")
    vim.bo[b].buftype = "acwrite"
    vim.bo[b].bufhidden = "wipe"
    vim.bo[b].swapfile = false
    vim.bo[b].filetype = "markdown"
    vim.cmd("botright split")
    vim.api.nvim_win_set_buf(0, b)
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = b,
      callback = function()
        local url, err = M.post(b)
        if not url then
          vim.bo[b].modified = false
          return notify(err .. "; the comments are kept", vim.log.levels.ERROR)
        end
        vim.schedule(function() close(b) end)
        notify("review posted: " .. url)
      end,
    })
    -- :q cancels; the verdict and body are kept for the next submit.
    vim.api.nvim_create_autocmd("QuitPre", {
      buffer = b,
      callback = function()
        M.kept = M.parse(vim.api.nvim_buf_get_lines(b, 0, -1, false)) or M.kept
        vim.bo[b].modified = false
      end,
    })
    vim.api.nvim_create_autocmd("BufWipeout", { buffer = b, callback = function() M.buf = nil end })
    vim.keymap.set("n", "<Tab>", function() M.cycle_verdict(b) end, { buffer = b, nowait = true, desc = "purr: next verdict" })
  end
  local keep = M.kept or {}
  draw(b, keep.text or "", keep.verdict or "comment")
  vim.api.nvim_win_set_cursor(0, { 2, #HEAD })
  return b
end

return M
