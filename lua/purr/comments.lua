-- Comments: the pure part (ids, locations, comments.md, open/resolve) used by the plugin and `purr`, then the UI: the
-- write float with its type picker, the GitHub-style boxes overlay.lua draws
-- under the anchored line, the list float and the quickfix list.
local store = require("purr.store")

local M = {}

M.types = { "issue", "suggestion", "question", "note", "praise" }

-- Pure ---------------------------------------------------------------------------------

--- The next free id: c<max+1>.
function M.next_id(comments)
  local n = 0
  for _, c in ipairs(comments) do n = math.max(n, tonumber((c.id or ""):match("^c(%d+)$")) or 0) end
  return "c" .. (n + 1)
end

function M.open_list(comments)
  return vim.tbl_filter(function(c) return c.status ~= "resolved" end, comments)
end

--- `file:14-16`, `file:14 (base)`, `file (file)`, or `(review)`.
function M.location(c)
  if not c.file then return "(review)" end
  if c.fileLevel then return c.file .. " (file)" end
  local s = c.file .. ":" .. c.line
  if c.endLine and c.endLine ~= c.line then s = s .. "-" .. c.endLine end
  return c.side == "base" and (s .. " (base)") or s
end

--- The title of target `t` for comments.md.
function M.title(t)
  if t.kind == "pr" then return ("PR #%d %s"):format(t.number, t.title or "") end
  if t.kind == "branch" then return ("branch %s vs %s"):format(t.branch, t.baseRef or "?") end
  return "uncommitted changes"
end

--- comments.md (§8) for target `t` and review.json's `comments`, as lines.
function M.markdown(t, comments)
  local out = {
    ("# Review: %s (base %s)"):format(M.title(t), (t.base or "?"):sub(1, 7)), "",
    'Comments from the reviewer. Address each, then run `purr resolve <id> "<what you did>"`.', "",
  }
  local open = M.open_list(comments)
  if #open == 0 then table.insert(out, "No open comments.") end
  for i, c in ipairs(open) do
    local loc = c.fileLevel and (("`%s` (file)"):format(c.file))
      or c.file and ("`" .. M.location(c):gsub(" %(base%)$", "") .. "`" .. (c.side == "base" and " (base)" or ""))
      or "(review)"
    table.insert(out, ("%d. [%s] **%s** %s"):format(i, c.id, c.type, loc))
    for _, l in ipairs(vim.split(c.body or "", "\n", { plain = true })) do
      table.insert(out, l == "" and "" or ("   " .. l))
    end
    for k, l in ipairs(c.reply and vim.split(c.reply, "\n", { plain = true }) or {}) do
      table.insert(out, (k == 1 and "   ↳ your reply: " or "     ") .. l)
    end
  end
  return out
end

--- Write review.json and comments.md for `t` in `top`. Returns true or nil, err.
function M.save(top, t, review)
  local ok, err = store.write_review(top, t.key, review)
  if not ok then return nil, err end
  if vim.fn.writefile(M.markdown(t, review.comments), store.dir(top, t.key) .. "/comments.md") ~= 0 then
    return nil, "cannot write comments.md"
  end
  return true
end

--- Resolve comment `id` with `note` in `review` (in place). Returns the comment or nil, err.
function M.resolve(review, id, note)
  for _, c in ipairs(review.comments) do
    if c.id == id then
      c.status = "resolved"
      if note and note ~= "" then c.reply = note end
      return c
    end
  end
  return nil, "no comment " .. id
end

--- Answer comment `id` with `note` in `review` (in place), leaving it open: for a question, or a comment the
--- reviewer should decide on. Returns the comment or nil, err.
function M.reply(review, id, note)
  if not note or vim.trim(note) == "" then return nil, "the reply is empty" end
  for _, c in ipairs(review.comments) do
    if c.id == id then
      c.reply = note
      return c
    end
  end
  return nil, "no comment " .. id
end

--- Word-wrap `text` (may hold newlines) to `width` display columns.
function M.wrap(text, width)
  local out = {}
  for _, para in ipairs(vim.split(text or "", "\n", { plain = true })) do
    local line = ""
    for word in para:gmatch("%S+") do
      if line == "" then
        line = word
      elseif vim.fn.strdisplaywidth(line .. " " .. word) <= width then
        line = line .. " " .. word
      else
        table.insert(out, line)
        line = word
      end
      while vim.fn.strdisplaywidth(line) > width do
        table.insert(out, vim.fn.strcharpart(line, 0, width))
        line = vim.fn.strcharpart(line, width)
      end
    end
    table.insert(out, line)
  end
  while #out > 1 and out[#out] == "" do table.remove(out) end
  return out
end

--- The panel's comments view for file `path`: your comments on it, the
--- guide's findings (`findings`, a list) and the GitHub `threads` on it, in line order, file-level
--- first; promoted findings show as their comment. Body wrapped to `width`.
--- Returns { lines, hls = { { line, s, e, group } }, rows, open }:
---   rows[l] = { line, side, id, finding = true? } for every line of an item.
function M.file_list(review, findings, path, width, threads)
  width = math.max(20, width or 60)
  local items = {}
  for _, c in ipairs(review.comments or {}) do
    if c.file == path then table.insert(items, { c = c, at = c.fileLevel and 0 or (c.line or 0) }) end
  end
  for _, f in ipairs(findings or {}) do
    local state = f.file == path and M.finding_state(review, f)
    if state == "open" or state == "dismissed" then table.insert(items, { f = f, state = state, at = f.line or 0 }) end
  end
  for _, x in ipairs(threads or {}) do
    if x.file == path then table.insert(items, { g = x, at = x.fileLevel and 0 or (x.line or 0) }) end
  end
  table.sort(items, function(a, b)
    if a.at ~= b.at then return a.at < b.at end
    return (a.c and 0 or a.f and 1 or 2) < (b.c and 0 or b.f and 1 or 2)
  end)
  local o = { lines = {}, hls = {}, rows = {}, open = 0 }
  local function add(text, row, group, s, e)
    table.insert(o.lines, text)
    o.rows[#o.lines] = row
    if group then table.insert(o.hls, { #o.lines - 1, s or 0, e or #text, group }) end
  end
  local function loc(x)
    if x.fileLevel then return "file" end
    local s = "L" .. x.line .. ((x.endLine and x.endLine ~= x.line) and ("-" .. x.endLine) or "")
    return x.side == "base" and (s .. " base") or s
  end
  for k, it in ipairs(items) do
    if k > 1 then add("") end
    if it.g then
      local x = it.g
      local row = { line = not (x.fileLevel or x.outdated) and (x.endLine or x.line) or nil, side = x.side, id = x.id }
      local where = x.fileLevel and "file" or ("L" .. x.line .. (x.endLine and ("-" .. x.endLine) or ""))
      local tail = (x.resolved and "  resolved" or "") .. (x.outdated and "  outdated" or "")
      local head = ("github  %s  @%s%s"):format(where, x.comments[1].author, tail)
      add(head, row, (x.resolved or x.outdated) and "PurrCommentDim" or "PurrGithub", 0, 6)
      table.insert(o.hls, { #o.lines - 1, 6, #head, "PurrCommentDim" })
      if not x.resolved then o.open = o.open + 1 end
      local body = M.wrap(vim.trim(x.comments[1].body), width - 2)
      if #body > 4 then body = { unpack(body, 1, 4) }; body[4] = vim.fn.strcharpart(body[4], 0, width - 3) .. "…" end
      for _, l in ipairs(body) do add("  " .. l, row, x.resolved and "PurrCommentDim" or nil) end
      if #x.comments > 1 then
        add(("  ↳ %d repl%s"):format(#x.comments - 1, #x.comments == 2 and "y" or "ies"), row, "PurrCommentReply")
      end
    else
      local x = it.c or it.f
      local row = { line = (not x.fileLevel) and (x.endLine or x.line) or nil, side = x.side or "head", id = x.id,
        finding = it.f ~= nil }
      local done = (it.c and it.c.status == "resolved") or it.state == "dismissed"
      if not done then o.open = o.open + 1 end
      local kind = it.c and it.c.type or it.f.severity
      local where = loc(x)
      local head = ("%s  %s  %s"):format(kind, where, x.id)
      local tail = it.c and (done and "  resolved" or "") or ("  " .. (done and "dismissed" or "AI"))
      add(head .. tail, row, done and "PurrCommentDim" or (it.c and "PurrCommentType_" .. kind or "PurrFinding_" .. kind), 0, #kind)
      table.insert(o.hls, { #o.lines - 1, #kind, #o.lines[#o.lines], "PurrCommentDim" })
      if it.f then
        for _, l in ipairs(M.wrap(it.f.title, width - 2)) do add("  " .. l, row, done and "PurrCommentDim" or "PurrFindingTitle") end
      end
      local body = M.wrap(x.body, width - 2)
      if #body > 4 then body = { unpack(body, 1, 4) }; body[4] = vim.fn.strcharpart(body[4], 0, width - 3) .. "…" end
      for _, l in ipairs(body) do add("  " .. l, row, done and "PurrCommentDim" or nil) end
      if it.c and it.c.reply then
        for _, l in ipairs(M.wrap("↳ " .. it.c.reply, width - 2)) do add("  " .. l, row, "PurrCommentReply") end
      end
    end
  end
  return o
end

--- One collapsed box line: "▎ ▸ <head>  <text>", the bar in the box's colour, cut to `width`.
local function folded(head, head_hl, text, width)
  local h = "▸ " .. head
  local room = width - vim.fn.strdisplaywidth(h) - 4
  local first = vim.split(text or "", "\n", { plain = true })[1] or ""
  if room < 2 then first = ""
  elseif vim.fn.strdisplaywidth(first) > room then first = vim.fn.strcharpart(first, 0, room - 1):gsub("%s+$", "") .. "…" end
  return { { { " ", "Normal" }, { "▎", head_hl }, { " " .. h, head_hl }, { "  " .. first, "PurrCommentDim" } } }
end

--- A box drawn as a coloured bar `▎` on the left and a tinted background,
--- `width` columns wide: returns the (virtual) lines table and `head(label,
--- label_hl, right)` / `row(text, hl)` to append the head row and body rows.
--- `bar` is the box's colour group, `bg` its background group.
local function bar_box(width, bar, bg)
  local indent = { " ", "Normal" }
  local inner = width - 4
  local out = {}
  local function groups(g) return g and { g, bg } or bg end
  local function row(text, group)
    local pad = (" "):rep(math.max(0, inner - vim.fn.strdisplaywidth(text)))
    table.insert(out, { indent, { "▎", bar }, { " " .. text .. pad .. " ", groups(group) } })
  end
  local function head(label, label_hl, right)
    local fill = (" "):rep(math.max(1, inner - vim.fn.strdisplaywidth(label) - vim.fn.strdisplaywidth(right or "")))
    local line = { indent, { "▎", bar }, { " " .. label, groups(label_hl) }, { fill, bg } }
    if right then table.insert(line, { right, groups("PurrCommentDim") }) end
    table.insert(line, { " ", bg })
    table.insert(out, line)
  end
  return out, head, row
end

--- The virtual lines of a comment box `width` columns wide:
--- { { { text, hl }, ... }, ... }. Resolved: one dim line (and the reply).
--- `collapsed`: one line, "▸ id · type  first line of the body".
function M.box(c, width, collapsed)
  local indent = { " ", "Normal" }
  local loc = c.fileLevel and " · file" or ""
  if collapsed and c.status ~= "resolved" then
    return folded(("%s · %s%s"):format(c.id, c.type, loc), "PurrCommentType_" .. c.type, c.body, width)
  end
  if c.status == "resolved" then
    local first = (vim.split(c.body or "", "\n", { plain = true })[1] or "")
    local function cut(t)
      if vim.fn.strdisplaywidth(t) <= width then return t end
      return vim.fn.strcharpart(t, 0, width - 1) .. "…"
    end
    local out = { { indent, { cut(("✓ %s · %s%s · resolved  %s"):format(c.id, c.type, loc, first)), "PurrCommentDim" } } }
    if c.reply and not collapsed then table.insert(out, { indent, { cut("  ↳ " .. c.reply), "PurrCommentReply" } }) end
    return out
  end
  local inner = width - 4
  local out, head, row = bar_box(width, "PurrCommentType_" .. c.type, "PurrCommentBg_" .. c.type)
  head(("you · %s%s"):format(c.type, loc), "PurrCommentType_" .. c.type, c.id)
  local body = M.wrap(c.body, inner)
  if #body > 6 then body = { unpack(body, 1, 6) }; body[6] = vim.fn.strcharpart(body[6], 0, inner - 1) .. "…" end
  for _, l in ipairs(body) do row(l, "PurrCommentBody") end
  if c.reply then
    for _, l in ipairs(M.wrap("↳ " .. c.reply, inner)) do row(l, "PurrCommentReply") end
  end
  return out
end

--- The virtual lines of an AI finding (guide.json) box. `state`: "open",
--- "dismissed", or the id of the comment it was promoted to (one dim line).
--- `collapsed`: one line, "▸ AI id · severity  title".
function M.finding_box(f, width, state, collapsed)
  local indent = { " ", "Normal" }
  if collapsed and state == "open" then
    return folded(("AI %s · %s"):format(f.id, f.severity), "PurrFinding_" .. f.severity, f.title, width)
  end
  if state ~= "open" then
    local what = state == "dismissed" and "dismissed" or ("→ " .. state)
    local t = ("✗ AI %s · %s · %s  %s"):format(f.id, f.severity, what, f.title)
    if vim.fn.strdisplaywidth(t) > width then t = vim.fn.strcharpart(t, 0, width - 1) .. "…" end
    return { { indent, { t, "PurrFindingDim" } } }
  end
  local inner = width - 4
  local out, head, row = bar_box(width, "PurrFinding_" .. f.severity, "PurrFindingBg_" .. f.severity)
  head(("AI %s · %s%s"):format(f.id, f.severity, f.confidence == "suspected" and " · suspected" or ""),
    "PurrFinding_" .. f.severity)
  for _, l in ipairs(M.wrap(f.title, inner)) do row(l, "PurrFindingTitle") end
  local body = M.wrap(f.body, inner)
  if #body > 6 then body = { unpack(body, 1, 6) }; body[6] = vim.fn.strcharpart(body[6], 0, inner - 1) .. "…" end
  for _, l in ipairs(body) do row(l, "PurrCommentBody") end
  if f.suggestion then
    local sug = vim.split(f.suggestion, "\n", { plain = true })
    for k = 1, math.min(#sug, 4) do
      local l = (k == 1 and "→ " or "  ") .. sug[k]
      if vim.fn.strdisplaywidth(l) > inner then l = vim.fn.strcharpart(l, 0, inner - 1) .. "…" end
      row(l, "PurrFindingSuggestion")
    end
  end
  return out
end

--- The virtual lines of a GitHub review thread's box: "GitHub · @author · n replies", the first comment and
--- the replies' first lines. Resolved: one dim line. `collapsed`: one line, "▸ GitHub @author  first line".
function M.github_box(x, width, collapsed)
  local indent = { " ", "Normal" }
  local first = x.comments[1]
  local function cut(t)
    if vim.fn.strdisplaywidth(t) <= width then return t end
    return vim.fn.strcharpart(t, 0, width - 1) .. "…"
  end
  if x.resolved then
    local line = vim.split(vim.trim(first.body), "\n", { plain = true })[1] or ""
    return { { indent, { cut(("✓ GitHub @%s · resolved  %s"):format(first.author, line)), "PurrCommentDim" } } }
  end
  if collapsed then return folded(("GitHub @%s"):format(first.author), "PurrGithub", vim.trim(first.body), width) end
  local inner = width - 4
  local n = #x.comments - 1
  local out, head, row = bar_box(width, "PurrGithub", "PurrGithubBg")
  head(("GitHub · @%s%s"):format(first.author, n > 0 and (" · %d repl%s"):format(n, n == 1 and "y" or "ies") or ""),
    "PurrGithub", x.id)
  local body = M.wrap(vim.trim(first.body), inner)
  if #body > 6 then body = { unpack(body, 1, 6) }; body[6] = vim.fn.strcharpart(body[6], 0, inner - 1) .. "…" end
  for _, l in ipairs(body) do row(l, "PurrCommentBody") end
  for k = 2, #x.comments do
    local c = x.comments[k]
    local l = ("↳ @%s: %s"):format(c.author, vim.split(vim.trim(c.body), "\n", { plain = true })[1] or "")
    if vim.fn.strdisplaywidth(l) > inner then l = vim.fn.strcharpart(l, 0, inner - 1) .. "…" end
    row(l, "PurrCommentReply")
  end
  return out
end

--- The virtual lines of a file's guide summary (and check) under its header.
function M.summary_lines(e, width)
  local out = {}
  for _, l in ipairs(M.wrap(e.summary or "", width - 4)) do
    if l ~= "" then table.insert(out, { { "  ▏ ", "PurrGuideBar" }, { l, "PurrGuideSummary" } }) end
  end
  if e.check then
    for k, l in ipairs(M.wrap(e.check, width - 6)) do
      table.insert(out, { { "  ▏ ", "PurrGuideBar" }, { k == 1 and "? " or "  ", "PurrGuideCheck" }, { l, "PurrGuideCheck" } })
    end
  end
  return out
end

--- The virtual lines of guide section `sec`'s box (above its hunk in a real
--- file), shaped like a finding box: "§ n · tier · tags" as its head row,
--- then the title, the why bullets and the check. `collapsed`: one line,
--- "▸ § n · tier  title".
function M.section_box(sec, width, collapsed)
  local head_text = table.concat(vim.list_extend({ "§ " .. (sec.n or sec.id), sec.tier }, sec.tags or {}), " · ")
  if collapsed then
    return folded(table.concat({ "§ " .. (sec.n or sec.id), sec.tier }, " · "), "PurrSectionTitle", sec.title, width)
  end
  local inner = width - 4
  local out, head, row = bar_box(width, "PurrSectionBorder", "PurrSectionBg")
  if vim.fn.strdisplaywidth(head_text) > inner then head_text = vim.fn.strcharpart(head_text, 0, inner - 1) .. "…" end
  head(head_text, "PurrSectionTitle")
  for _, l in ipairs(M.wrap(sec.title, inner)) do row(l, "PurrFindingTitle") end
  for _, w in ipairs(sec.why or {}) do
    for k, l in ipairs(M.wrap(w, inner - 2)) do row((k == 1 and "• " or "  ") .. l, "PurrSectionWhy") end
  end
  if sec.check then
    for k, l in ipairs(M.wrap(sec.check, inner - 2)) do row((k == 1 and "? " or "  ") .. l, "PurrSectionCheck") end
  end
  return out
end

--- Collapsed boxes live on the session (not saved):
--- { ["c:<id>"|"f:<id>"|"s:<id>"|"g:<id>"] = true }. `kind`: nil a comment, true (or
--- "f") a finding, "s" a guide section, "g" a GitHub thread.
local function fold_key(item, kind)
  return (kind == "s" and "s:" or kind == "g" and "g:" or kind and "f:" or "c:") .. item.id
end

function M.is_collapsed(session, item, kind)
  return (session.collapsed or {})[fold_key(item, kind)] == true
end

--- Collapse the boxes of `comments`, `findings` and guide `sections`; expand
--- them when they are all collapsed already. Returns true when they end up collapsed.
function M.set_collapsed(session, comments, findings, sections, threads)
  session.collapsed = session.collapsed or {}
  local keys = {}
  for _, c in ipairs(comments) do table.insert(keys, fold_key(c)) end
  for _, f in ipairs(findings) do table.insert(keys, fold_key(f, true)) end
  for _, x in ipairs(sections or {}) do table.insert(keys, fold_key(x, "s")) end
  for _, x in ipairs(threads or {}) do table.insert(keys, fold_key(x, "g")) end
  local all = #keys > 0
  for _, k in ipairs(keys) do all = all and session.collapsed[k] == true end
  for _, k in ipairs(keys) do session.collapsed[k] = (not all) or nil end
  return not all
end

-- UI -------------------------------------------------------------------------------------

local ns = vim.api.nvim_create_namespace("purr.comments")
local function notify(msg, level) require("purr").notify(msg, level) end

function M.set_hl()
  local function set(name, link) vim.api.nvim_set_hl(0, name, { link = link, default = true }) end
  set("PurrCommentBody", "Normal")
  set("PurrCommentDim", "Comment")
  set("PurrCommentReply", "Comment")
  set("PurrCommentType_issue", "DiagnosticError")
  set("PurrCommentType_suggestion", "DiagnosticWarn")
  set("PurrCommentType_question", "DiagnosticInfo")
  set("PurrCommentType_note", "DiagnosticHint")
  set("PurrCommentType_praise", "DiagnosticOk")
  set("PurrFindingTitle", "Bold")
  set("PurrFindingSuggestion", "DiagnosticOk")
  set("PurrFindingDim", "Comment")
  set("PurrFinding_required", "DiagnosticError")
  set("PurrFinding_optional", "DiagnosticWarn")
  set("PurrFinding_nit", "DiagnosticHint")
  set("PurrGuideBar", "DiagnosticInfo")
  set("PurrGuideSummary", "Comment")
  set("PurrGuideCheck", "DiagnosticInfo")
  set("PurrSectionBorder", "DiagnosticInfo")
  set("PurrSectionTitle", "Title")
  set("PurrGithub", "Special")
  -- the background of each box: its colour mixed into Normal (about 10%)
  local hl = require("purr.hl")
  local function bg(name, from)
    vim.api.nvim_set_hl(0, name, { bg = hl.tint(hl.first("fg", { from }), 0.10), default = true })
  end
  for _, t in ipairs(M.types) do bg("PurrCommentBg_" .. t, "PurrCommentType_" .. t) end
  for _, sev in ipairs({ "required", "optional", "nit" }) do bg("PurrFindingBg_" .. sev, "PurrFinding_" .. sev) end
  bg("PurrSectionBg", "PurrSectionBorder")
  bg("PurrGithubBg", "PurrGithub")
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("purr.comments.hl", {}),
  callback = function() M.set_hl() end,
})

local function guide() return require("purr.guide") end

--- A finding's state for its box: "open", "dismissed" or the promoted comment's id.
function M.finding_state(review, f)
  local c = guide().promoted(review, f.id)
  if c then return c.id end
  return (review.dismissed or {})[f.id] and "dismissed" or "open"
end

--- Reload review.json, apply `fn(review)`, save and redraw.
--- `st` is { session, review }.
local function change(st, fn)
  local t, top = st.session.target, st.session.home
  local review = store.read_review(top, t.key) or st.review
  fn(review)
  st.review = review
  local ok, err = M.save(top, t, review)
  if not ok then notify(err, vim.log.levels.ERROR) end
  local purr = require("purr")
  if purr.session == st.session then return purr.review_changed(review) end
end

local function find(review, id)
  for i, c in ipairs(review.comments) do
    if c.id == id then return c, i end
  end
end

-- The write float ------------------------------------------------------------------------

local function title_chunks(ty)
  local out = { { " ", "FloatBorder" } }
  for i, t in ipairs(M.types) do
    if i > 1 then table.insert(out, { " · ", "FloatBorder" }) end
    table.insert(out, t == ty and { "[" .. t .. "]", "PurrCommentType_" .. t } or { t, "PurrCommentDim" })
  end
  table.insert(out, { " ", "FloatBorder" })
  return out
end

--- Open the write float. `opts`: { anchor, type, body, id (edit) }. Returns the float window.
function M.write(st, opts)
  M.set_hl()
  local ty = opts.type or "note"
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype, vim.bo[buf].bufhidden, vim.bo[buf].filetype = "acwrite", "wipe", "markdown"
  pcall(vim.api.nvim_buf_set_name, buf, ("purr: comment %s"):format(opts.id or "new"))
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(opts.body or "", "\n", { plain = true }))
  vim.bo[buf].modified = false
  local width = math.max(50, math.min(80, vim.api.nvim_win_get_width(0) - 8))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "cursor", row = 1, col = 0, width = width, height = 4, border = "rounded", style = "minimal",
    title = title_chunks(ty), title_pos = "left",
    footer = { { " " .. M.location(opts.anchor) .. " · <C-t> type · <C-s> save · q cancel ", "PurrCommentDim" } },
    footer_pos = "right",
  })
  vim.wo[win].wrap, vim.wo[win].linebreak = true, true
  local state = { win = win, buf = buf, type = ty }
  M.writing = state
  local function close()
    M.writing = nil
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
    vim.cmd("stopinsert")
  end
  local function save()
    local body = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    close()
    if body == "" then return notify("empty comment, not saved") end
    change(st, function(review)
      local c = opts.id and find(review, opts.id)
      if c then
        c.body, c.type = body, state.type
      else
        c = vim.tbl_extend("force", opts.anchor, { id = M.next_id(review.comments), type = state.type, body = body,
          status = "open", at = os.date("!%Y-%m-%dT%H:%M:%SZ") })
        table.insert(review.comments, c)
      end
    end)
  end
  local function cycle()
    local i = 1
    for k, t in ipairs(M.types) do if t == state.type then i = k end end
    state.type = M.types[i % #M.types + 1]
    vim.api.nvim_win_set_config(win, { title = title_chunks(state.type), title_pos = "left" })
  end
  state.save, state.cancel, state.cycle = save, close, cycle
  local o = { buffer = buf, nowait = true }
  vim.keymap.set({ "n", "i" }, "<C-s>", save, o)
  vim.keymap.set({ "n", "i" }, "<C-t>", cycle, o)
  vim.keymap.set("n", "q", close, o)
  vim.keymap.set("n", "<Esc>", close, o)
  vim.api.nvim_create_autocmd("BufWriteCmd", { buffer = buf, callback = save })
  vim.api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = function()
    vim.schedule(function() if M.writing == state then close() end end)
  end })
  if (opts.body or "") == "" then vim.cmd("startinsert") end
  return win
end

-- The list float -------------------------------------------------------------------------

local severity_type = { required = "issue", optional = "suggestion", nit = "note" }

local function find_finding(st, id)
  for _, f in ipairs(st.session.guide and st.session.guide.findings or {}) do
    if f.id == id then return f end
  end
end

--- `p` on an AI finding: open the write float prefilled with it; saving makes
--- it your comment (`finding = id`). Returns the float window.
function M.promote(st, id)
  local f = find_finding(st, id)
  if not f then return end
  local body = f.title .. "\n\n" .. f.body
  if f.suggestion then body = body .. "\n\nSuggestion:\n" .. f.suggestion end
  return M.write(st, { anchor = { file = f.file, line = f.line, endLine = f.endLine, side = f.side or "head", finding = f.id },
    type = severity_type[f.severity], body = body })
end

--- `x` on an AI finding: dismiss it, or undo the dismissal.
function M.dismiss(st, id)
  change(st, function(review)
    review.dismissed = review.dismissed or {}
    review.dismissed[id] = not review.dismissed[id] and os.date("!%Y-%m-%dT%H:%M:%SZ") or nil
  end)
end

--- `<CR>` on a box: a float listing comments `list`, guide `findings` and GitHub `threads` whole
--- (`st` = { session, review }); e/d/x on comments, p/x on findings, o on threads, a, q.
function M.float(st, list, findings, threads)
  findings, threads = findings or {}, threads or {}
  local width = math.max(50, math.min(80, vim.api.nvim_win_get_width(0) - 8))
  local lines, owner, hls = {}, {}, {}
  local function add(text, who, group)
    if #lines > 0 and who ~= owner[#owner] then table.insert(lines, ""); table.insert(owner, who) end
    table.insert(lines, text); table.insert(owner, who)
    if group then table.insert(hls, { #lines - 1, group }) end
  end
  for _, f in ipairs(findings) do
    local who = { finding = f.id }
    local state = M.finding_state(st.review, f)
    add(("AI %s · %s · %s · %s"):format(f.id, f.severity, state == "open" and (f.confidence or "open") or state,
      M.location(f)), who, "PurrFinding_" .. f.severity)
    for _, b in ipairs(M.wrap(f.title, width - 2)) do add("  " .. b, who, "PurrFindingTitle") end
    for _, b in ipairs(M.wrap(f.body, width - 2)) do add("  " .. b, who) end
    if f.suggestion then
      for _, b in ipairs(vim.split(f.suggestion, "\n", { plain = true })) do add("    " .. b, who, "PurrFindingSuggestion") end
    end
  end
  for _, x in ipairs(threads) do
    local who = { thread = x }
    add(("GitHub %s · %s · %s"):format(x.id, x.resolved and "resolved" or "open", require("purr.github").location(x)),
      who, "PurrGithub")
    for _, c in ipairs(x.comments) do
      add(("  @%s%s"):format(c.author, c.at and ("  " .. c.at:sub(1, 10)) or ""), who, "PurrCommentDim")
      for _, b in ipairs(M.wrap(vim.trim(c.body), width - 4)) do add("    " .. b, who) end
    end
  end
  for _, c in ipairs(list) do
    local who = { comment = c.id }
    add(("%s · %s · %s · %s"):format(c.id, c.type, c.status, M.location(c)), who, "PurrCommentType_" .. c.type)
    for _, b in ipairs(M.wrap(c.body, width - 2)) do add("  " .. b, who) end
    if c.reply then
      for _, b in ipairs(M.wrap("↳ " .. c.reply, width - 2)) do add("  " .. b, who, "PurrCommentReply") end
    end
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable, vim.bo[buf].bufhidden = false, "wipe"
  for _, h in ipairs(hls) do vim.api.nvim_buf_set_extmark(buf, ns, h[1], 0, { line_hl_group = h[2] }) end
  local code_win = vim.api.nvim_get_current_win()
  local footer = #findings > 0 and " p make it yours · x dismiss · e d x on comments · a ask · q "
    or #list == 0 and " o open on GitHub · q close "
    or " e edit · d delete · x resolve · a ask · q close "
  local win = vim.api.nvim_open_win(buf, true, { relative = "cursor", row = 1, col = 0, width = width,
    height = math.min(#lines, 15), border = "rounded", style = "minimal",
    title = #findings > 0 and " findings and comments " or #list == 0 and " GitHub " or " comments ",
    footer = { { footer, "PurrCommentDim" } }, footer_pos = "right" })
  local function close() if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end end
  local function who() return owner[vim.api.nvim_win_get_cursor(win)[1]] or {} end
  --- Run `fn(comment_id)` for a comment line; on a finding say what works.
  local function on_comment(fn)
    return function()
      local w = who()
      if w.thread then return notify("a GitHub thread: o opens it on GitHub") end
      if not w.comment then return notify("an AI finding: p makes it your comment, x dismisses it") end
      fn(w.comment)
    end
  end
  local o = { buffer = buf, nowait = true }
  vim.keymap.set("n", "q", close, o)
  vim.keymap.set("n", "<Esc>", close, o)
  vim.keymap.set("n", "e", on_comment(function(cid)
    local c = find(st.review, cid)
    close()
    vim.api.nvim_set_current_win(code_win)
    M.write(st, { anchor = c, type = c.type, body = c.body, id = c.id })
  end), o)
  vim.keymap.set("n", "d", on_comment(function(cid)
    close()
    change(st, function(review)
      local _, i = find(review, cid)
      if i then table.remove(review.comments, i) end
    end)
  end), o)
  vim.keymap.set("n", "o", function()
    local w = who()
    if not w.thread then return notify("o opens a GitHub thread") end
    local url = w.thread.comments[1] and w.thread.comments[1].url
    if url then vim.ui.open(url) end
  end, o)
  vim.keymap.set("n", "x", function()
    local w = who()
    if w.thread then return notify("a GitHub thread: resolve it on GitHub (o opens it)") end
    close()
    if w.finding then return M.dismiss(st, w.finding) end
    change(st, function(review)
      local c = find(review, w.comment)
      if c then c.status = c.status == "resolved" and "open" or "resolved" end
    end)
  end, o)
  vim.keymap.set("n", "p", function()
    local w = who()
    if not w.finding then return notify("p works on an AI finding") end
    close()
    vim.api.nvim_set_current_win(code_win)
    M.promote(st, w.finding)
  end, o)
  vim.keymap.set("n", "a", function()
    local w = who()
    local x = w.finding and find_finding(st, w.finding) or (w.comment and find(st.review, w.comment))
    close()
    vim.api.nvim_set_current_win(code_win)
    if x then require("purr.ask").ask_about(x) end
  end, o)
  return win
end

-- Collapse / expand ------------------------------------------------------------------------

--- Redraw the boxes.
function M.redraw() require("purr.overlay").refresh() end

--- Collapse (or expand) `comments`, `findings`, guide `sections` and GitHub `threads`; with
--- `all`, every box of the session instead. Notifies when there is nothing to collapse.
function M.collapse(session, comments, findings, all, sections, threads)
  sections, threads = sections or {}, threads or {}
  if all then
    comments = session.review and session.review.comments or {}
    findings = session.guide and session.guide.findings or {}
    sections = session.sections or {}
    threads = session.github and session.github.threads or {}
  end
  if #comments + #findings + #sections + #threads == 0 then
    return notify(all and "no comments" or "no comment or finding on this line")
  end
  M.set_collapsed(session, comments, findings, sections, threads)
  M.redraw()
end

--- `:Purr comments`: the open comments in the quickfix list.
function M.quickfix(top, review)
  local items = {}
  for _, c in ipairs(M.open_list(review.comments)) do
    local text = ("[%s] %s: %s"):format(c.id, c.type, (vim.split(c.body or "", "\n")[1]))
    if c.file then
      table.insert(items, { filename = top .. "/" .. c.file, lnum = c.line or 1, text = text })
    end
  end
  vim.fn.setqflist({}, " ", { title = "purr comments", items = items })
  return items
end

return M
