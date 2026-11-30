-- Comments: the pure part (ids, locations, comments.md, open/resolve) used by the plugin and `purr`, then the UI: the
-- write float with its type picker, GitHub-style boxes under the anchored
-- line, the list float, ]n/[n, the quickfix list and `y`.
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

--- One collapsed box line: "▸ <head>  <text>", cut to `width`.
local function folded(head, head_hl, text, width)
  local h = "▸ " .. head
  local room = width - vim.fn.strdisplaywidth(h) - 2
  local first = vim.split(text or "", "\n", { plain = true })[1] or ""
  if room < 2 then first = ""
  elseif vim.fn.strdisplaywidth(first) > room then first = vim.fn.strcharpart(first, 0, room - 1):gsub("%s+$", "") .. "…" end
  return { { { " ", "Normal" }, { h, head_hl }, { "  " .. first, "PurrCommentDim" } } }
end

--- The virtual lines of a comment box `width` columns wide:
--- { { { text, hl }, ... }, ... }. Resolved: one dim line (and the reply).
--- `collapsed`: one line, "▸ id · type  first line of the body".
function M.box(c, width, collapsed)
  local indent = { " ", "Normal" }
  local function pad(s, w) return s .. (" "):rep(math.max(0, w - vim.fn.strdisplaywidth(s))) end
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
  local title = (" you · %s%s "):format(c.type, loc)
  local id = " " .. c.id .. " "
  local fill = width - 3 - vim.fn.strdisplaywidth(title) - #id
  local out = { { indent, { "╭─", "PurrCommentBorder" }, { title, "PurrCommentType_" .. c.type },
    { ("─"):rep(math.max(fill, 1)), "PurrCommentBorder" }, { id, "PurrCommentBorder" }, { "╮", "PurrCommentBorder" } } }
  local body = M.wrap(c.body, inner)
  if #body > 6 then body = { unpack(body, 1, 6) }; body[6] = vim.fn.strcharpart(body[6], 0, inner - 1) .. "…" end
  for _, l in ipairs(body) do
    table.insert(out, { indent, { "│ ", "PurrCommentBorder" }, { pad(l, inner), "PurrCommentBody" }, { " │", "PurrCommentBorder" } })
  end
  if c.reply then
    for _, l in ipairs(M.wrap("↳ " .. c.reply, inner)) do
      table.insert(out, { indent, { "│ ", "PurrCommentBorder" }, { pad(l, inner), "PurrCommentReply" }, { " │", "PurrCommentBorder" } })
    end
  end
  table.insert(out, { indent, { "╰" .. ("─"):rep(width - 2) .. "╯", "PurrCommentBorder" } })
  return out
end

--- The virtual lines of an AI finding (guide.json) box. `state`: "open",
--- "dismissed", or the id of the comment it was promoted to (one dim line).
--- `collapsed`: one line, "▸ AI id · severity  title".
function M.finding_box(f, width, state, collapsed)
  local indent = { " ", "Normal" }
  local function pad(s, w) return s .. (" "):rep(math.max(0, w - vim.fn.strdisplaywidth(s))) end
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
  local title = (" AI %s · %s%s "):format(f.id, f.severity, f.confidence == "suspected" and " · suspected" or "")
  local fill = width - 3 - vim.fn.strdisplaywidth(title)
  local border = "PurrFindingBorder"
  local out = { { indent, { "┏━", border }, { title, "PurrFinding_" .. f.severity },
    { ("━"):rep(math.max(fill, 1)), border }, { "┓", border } } }
  local function row(text, group)
    table.insert(out, { indent, { "┃ ", border }, { pad(text, inner), group }, { " ┃", border } })
  end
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
  table.insert(out, { indent, { "┗" .. ("━"):rep(width - 2) .. "┛", border } })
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
--- file), shaped like a finding box: "§ n · tier · tags" on the top border,
--- the title, the why bullets and the check inside. `collapsed`: one line,
--- "▸ § n · tier  title".
function M.section_box(sec, width, collapsed)
  local indent = { " ", "Normal" }
  local function pad(s, w) return s .. (" "):rep(math.max(0, w - vim.fn.strdisplaywidth(s))) end
  local head = table.concat(vim.list_extend({ "§ " .. (sec.n or sec.id), sec.tier }, sec.tags or {}), " · ")
  if collapsed then
    return folded(table.concat({ "§ " .. (sec.n or sec.id), sec.tier }, " · "), "PurrSectionTitle", sec.title, width)
  end
  local inner = width - 4
  local border = "PurrSectionBorder"
  local title = " " .. head .. " "
  if vim.fn.strdisplaywidth(title) > width - 4 then title = vim.fn.strcharpart(title, 0, width - 6) .. "… " end
  local fill = width - 3 - vim.fn.strdisplaywidth(title)
  local out = { { indent, { "╭─", border }, { title, "PurrSectionTitle" }, { ("─"):rep(math.max(fill, 1)), border },
    { "╮", border } } }
  local function row(text, group)
    table.insert(out, { indent, { "│ ", border }, { pad(text, inner), group }, { " │", border } })
  end
  for _, l in ipairs(M.wrap(sec.title, inner)) do row(l, "PurrFindingTitle") end
  for _, w in ipairs(sec.why or {}) do
    for k, l in ipairs(M.wrap(w, inner - 2)) do row((k == 1 and "• " or "  ") .. l, "PurrSectionWhy") end
  end
  if sec.check then
    for k, l in ipairs(M.wrap(sec.check, inner - 2)) do row((k == 1 and "? " or "  ") .. l, "PurrSectionCheck") end
  end
  table.insert(out, { indent, { "╰" .. ("─"):rep(width - 2) .. "╯", border } })
  return out
end

--- Collapsed boxes live on the session (not saved):
--- { ["c:<id>"|"f:<id>"|"s:<id>"] = true }. `kind`: nil a comment, true (or
--- "f") a finding, "s" a guide section.
local function fold_key(item, kind)
  return (kind == "s" and "s:" or kind and "f:" or "c:") .. item.id
end

function M.is_collapsed(session, item, kind)
  return (session.collapsed or {})[fold_key(item, kind)] == true
end

--- Collapse the boxes of `comments`, `findings` and guide `sections`; expand
--- them when they are all collapsed already. Returns true when they end up collapsed.
function M.set_collapsed(session, comments, findings, sections)
  session.collapsed = session.collapsed or {}
  local keys = {}
  for _, c in ipairs(comments) do table.insert(keys, fold_key(c)) end
  for _, f in ipairs(findings) do table.insert(keys, fold_key(f, true)) end
  for _, x in ipairs(sections or {}) do table.insert(keys, fold_key(x, "s")) end
  local all = #keys > 0
  for _, k in ipairs(keys) do all = all and session.collapsed[k] == true end
  for _, k in ipairs(keys) do session.collapsed[k] = (not all) or nil end
  return not all
end

-- UI -------------------------------------------------------------------------------------

local ns = vim.api.nvim_create_namespace("purr.comments")
local function dv() return require("purr.diffview") end
local function notify(msg, level) require("purr").notify(msg, level) end
local function model() return require("purr.model") end

function M.set_hl()
  local function set(name, link) vim.api.nvim_set_hl(0, name, { link = link, default = true }) end
  set("PurrCommentBorder", "FloatBorder")
  set("PurrCommentBody", "Normal")
  set("PurrCommentDim", "Comment")
  set("PurrCommentReply", "Comment")
  set("PurrCommentType_issue", "DiagnosticError")
  set("PurrCommentType_suggestion", "DiagnosticWarn")
  set("PurrCommentType_question", "DiagnosticInfo")
  set("PurrCommentType_note", "DiagnosticHint")
  set("PurrCommentType_praise", "DiagnosticOk")
  set("PurrFindingBorder", "DiagnosticInfo")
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
end

--- The diff buffer line comment `c` shows under, or nil.
function M.anchor(st, c)
  if not c.file then return nil end
  local i = model().file_index(st.model, c.file)
  if not i then return nil end
  if c.fileLevel then return st.model.files[i].start end
  return model().find(st.model, c.file, c.side, c.endLine or c.line)
end

--- The diff buffer line AI finding `f` shows under, or nil.
function M.finding_anchor(st, f)
  if not st.buf then return nil end -- real files (overlay.lua) place findings themselves
  if not model().file_index(st.model, f.file) then return nil end
  return model().find(st.model, f.file, f.side or "head", f.endLine or f.line)
end

local function guide() return require("purr.guide") end

--- A finding's state for its box: "open", "dismissed" or the promoted comment's id.
function M.finding_state(review, f)
  local c = guide().promoted(review, f.id)
  if c then return c.id end
  return (review.dismissed or {})[f.id] and "dismissed" or "open"
end

--- Comments shown under buffer line `l`.
function M.at(st, l)
  return vim.tbl_filter(function(c) return M.anchor(st, c) == l end, st.review.comments)
end

--- AI findings shown under buffer line `l`.
function M.findings_at(st, l)
  local g = st.session.guide
  return vim.tbl_filter(function(f) return M.finding_anchor(st, f) == l end, g and g.findings or {})
end

local function box_width(st)
  local w = dv().center_win(st)
  local cols = w and vim.api.nvim_win_get_width(w) or 80
  return math.max(24, math.min(76, cols - (2 * st.model.width + 3) - 3))
end

--- Draw the guide summaries, the finding and comment boxes, the tree counts
--- and the overview from `st.review` and the guide.
--- Side by side (`st.split`): each side draws what is on it (`st.layout`),
--- then the sides are padded to stay aligned.
function M.render(st)
  if st.split and not st.layout then
    for _, side in ipairs({ "base", "head" }) do M.render(dv().view(st, side)) end
    return dv().pad(st)
  end
  -- on this side of a side-by-side layout (always, in unified)?
  local function here(side) return not st.layout or ((side == "base") == (st.layout == "base")) end
  M.set_hl()
  vim.api.nvim_buf_clear_namespace(st.buf, ns, 0, -1)
  local by_line, counts = {}, {}
  local function at(l)
    by_line[l] = by_line[l] or { summary = {}, findings = {}, comments = {} }
    return by_line[l]
  end
  local g = st.session.guide
  local width = box_width(st)
  if g then
    for _, e in ipairs(st.model.files) do
      local entry = guide().entry(g, e.file)
      if entry and (entry.summary or entry.check) and here("head") then at(e.start).summary = M.summary_lines(entry, width) end
    end
    for _, f in ipairs(g.findings or {}) do
      local l = M.finding_anchor(st, f)
      if l then
        if here(f.side) then table.insert(at(l).findings, f) end
        if guide().open(st.review, f) then
          local p = st.model.files[st.model.rows[l].file].file.path
          counts[p] = (counts[p] or 0) + 1
        end
      end
    end
  end
  for _, c in ipairs(st.review.comments) do
    local l = M.anchor(st, c)
    if l and here(c.side) then table.insert(at(l).comments, c) end
    if c.file and c.status ~= "resolved" then counts[c.file] = (counts[c.file] or 0) + 1 end
  end
  for l, item in pairs(by_line) do
    local virt = vim.list_extend({}, item.summary)
    for _, f in ipairs(item.findings) do
      vim.list_extend(virt, M.finding_box(f, width, M.finding_state(st.review, f), M.is_collapsed(st.session, f, true)))
    end
    for _, c in ipairs(item.comments) do vim.list_extend(virt, M.box(c, width, M.is_collapsed(st.session, c))) end
    vim.api.nvim_buf_set_extmark(st.buf, ns, l - 1, 0, { virt_lines = virt })
  end
  if st.tree then
    st.tree.counts = counts
    require("purr.tree").render(st)
  else
    st.tree = { collapsed = {}, counts = counts } -- tree.open keeps it
  end
  if st.overview and st.overview.buf and vim.api.nvim_buf_is_valid(st.overview.buf) then
    require("purr.overview").render(st)
  end
end

--- Reload review.json, apply `fn(review)`, save and redraw both views.
--- `st` is the diff tab's state or the real files' { session, review }.
local function change(st, fn)
  local t, top = st.session.target, st.session.top
  local review = store.read_review(top, t.key) or st.review
  fn(review)
  st.review = review
  local ok, err = M.save(top, t, review)
  if not ok then notify(err, vim.log.levels.ERROR) end
  local purr = require("purr")
  if purr.session == st.session then return purr.review_changed(review) end
  if st.buf then M.render(st) end
end

local function find(review, id)
  for i, c in ipairs(review.comments) do
    if c.id == id then return c, i end
  end
end

--- The anchor for buffer lines `l1..l2`: { file, line, endLine?, side } or nil, err.
function M.anchor_for(st, l1, l2)
  local m = st.model
  local r1, r2 = m.rows[l1], m.rows[l2]
  if not (r1 and r2) then return nil end
  if r1.file ~= r2.file then return nil, "a comment range must stay in one file" end
  local f = m.files[r2.file].file
  -- the side of the last numbered line; the range is its lines on that side
  local side
  for l = l2, l1, -1 do
    if m.rows[l].side then side = m.rows[l].side; break end
  end
  if not side then return { file = f.path, fileLevel = true } end
  local key = side == "base" and "old" or "new"
  local lo, hi
  for l = l1, l2 do
    local r = m.rows[l]
    local n = r[key]
    if n and (r.side == side or r.kind == "ctx") then lo, hi = lo or n, n end
  end
  return { file = f.path, line = lo, endLine = hi ~= lo and hi or nil, side = side }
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

--- `c` on the cursor line (or `l1..l2` from visual mode).
function M.comment(l1, l2)
  local st = dv().state
  l1 = l1 or vim.api.nvim_win_get_cursor(0)[1]
  l2 = l2 or l1
  if l2 < l1 then l1, l2 = l2, l1 end
  local a, err = M.anchor_for(st, l1, l2)
  if not a then return err and notify(err, vim.log.levels.WARN) end
  vim.api.nvim_win_set_cursor(0, { l2, 0 })
  return M.write(st, { anchor = a })
end

--- `C`: a comment on the cursor's file.
function M.comment_file()
  local st = dv().state
  local r = st.model.rows[vim.api.nvim_win_get_cursor(0)[1]]
  if not r then return end
  vim.api.nvim_win_set_cursor(0, { st.model.files[r.file].start, 0 })
  return M.write(st, { anchor = { file = st.model.files[r.file].file.path, fileLevel = true } })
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
  local l = M.finding_anchor(st, f)
  if l then pcall(vim.api.nvim_win_set_cursor, 0, { l, 0 }) end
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

--- `<CR>` on a line with comments or AI findings: a float listing them;
--- e/d/x on comments, p/x on findings, q. Returns the window or nil.
function M.show(l)
  local st = dv().state
  l = l or vim.api.nvim_win_get_cursor(0)[1]
  local list, findings = M.at(st, l), M.findings_at(st, l)
  if #list + #findings == 0 then return nil end
  return M.float(st, list, findings)
end

--- The list float for comments `list` and guide `findings` (diff tab state or
--- real files' { session, review }).
function M.float(st, list, findings)
  findings = findings or {}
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
  local diff_win = vim.api.nvim_get_current_win()
  local footer = #findings > 0 and " p make it yours · x dismiss · e d x on comments · a ask · q "
    or " e edit · d delete · x resolve · a ask · q close "
  local win = vim.api.nvim_open_win(buf, true, { relative = "cursor", row = 1, col = 0, width = width,
    height = math.min(#lines, 15), border = "rounded", style = "minimal",
    title = #findings > 0 and " findings and comments " or " comments ",
    footer = { { footer, "PurrCommentDim" } }, footer_pos = "right" })
  local function close() if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end end
  local function who() return owner[vim.api.nvim_win_get_cursor(win)[1]] or {} end
  --- Run `fn(comment_id)` for a comment line; on a finding say what works.
  local function on_comment(fn)
    return function()
      local w = who()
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
    vim.api.nvim_set_current_win(diff_win)
    M.write(st, { anchor = c, type = c.type, body = c.body, id = c.id })
  end), o)
  vim.keymap.set("n", "d", on_comment(function(cid)
    close()
    change(st, function(review)
      local _, i = find(review, cid)
      if i then table.remove(review.comments, i) end
    end)
  end), o)
  vim.keymap.set("n", "x", function()
    local w = who()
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
    vim.api.nvim_set_current_win(diff_win)
    M.promote(st, w.finding)
  end, o)
  vim.keymap.set("n", "a", function()
    local w = who()
    local x = w.finding and find_finding(st, w.finding) or (w.comment and find(st.review, w.comment))
    close()
    vim.api.nvim_set_current_win(diff_win)
    if x then require("purr.ask").ask_about(x) end
  end, o)
  return win
end

-- Collapse / expand ------------------------------------------------------------------------

--- Redraw the boxes in the diff tab and the real files.
function M.redraw(session)
  local st = dv().state
  if st and st.session == session and st.buf then M.render(st) end
  require("purr.overlay").refresh()
end

--- Collapse (or expand) `comments`, `findings` and guide `sections`; with
--- `all`, every box of the session instead. Notifies when there is nothing to collapse.
function M.collapse(session, comments, findings, all, sections)
  sections = sections or {}
  if all then
    comments = session.review and session.review.comments or {}
    findings = session.guide and session.guide.findings or {}
    sections = session.sections or {}
  end
  if #comments + #findings + #sections == 0 then return notify(all and "no comments" or "no comment or finding on this line") end
  M.set_collapsed(session, comments, findings, sections)
  M.redraw(session)
end

--- x / X in the diff tab: the boxes under the cursor line, or all of them.
function M.collapse_here(all)
  local st = dv().state
  local l = vim.api.nvim_win_get_cursor(0)[1]
  M.collapse(st.session, M.at(st, l), M.findings_at(st, l), all)
end

-- Navigation, quickfix, copy -------------------------------------------------------------

--- `]n` / `[n`: the next / previous line with comments or AI findings.
function M.step(dir)
  local st = dv().state
  local seen, list = {}, {}
  local function mark(l) if l and not seen[l] then seen[l] = true; table.insert(list, l) end end
  for _, c in ipairs(st.review.comments) do mark(M.anchor(st, c)) end
  for _, f in ipairs(st.session.guide and st.session.guide.findings or {}) do mark(M.finding_anchor(st, f)) end
  table.sort(list)
  local l = model().step(list, vim.api.nvim_win_get_cursor(0)[1], dir)
  if l then
    vim.cmd("silent! " .. l .. "foldopen")
    vim.api.nvim_win_set_cursor(0, { l, 0 })
  end
end

--- Jump the diff to comment `id`.
function M.jump_to(id)
  local st = dv().state
  local c = find(st.review, id)
  local l = c and M.anchor(st, c)
  if not l then return end
  dv().show_diff()
  vim.cmd("silent! " .. l .. "foldopen")
  vim.api.nvim_win_set_cursor(0, { l, 0 })
end

--- `:Purr comments`: the open comments in the quickfix list (the diff lines
--- while a review is open, else the real files).
function M.quickfix(top, review)
  local st = dv().state
  local items = {}
  for _, c in ipairs(M.open_list(review.comments)) do
    local text = ("[%s] %s: %s"):format(c.id, c.type, (vim.split(c.body or "", "\n")[1]))
    local l = st and M.anchor(st, c)
    if l then
      table.insert(items, { bufnr = st.buf, lnum = l, text = M.location(c) .. "  " .. text })
    elseif c.file then
      table.insert(items, { filename = top .. "/" .. c.file, lnum = c.line or 1, text = text })
    end
  end
  vim.fn.setqflist({}, " ", { title = "purr comments", items = items })
  return items
end

--- `y`: comments.md into the unnamed and clipboard registers.
function M.copy()
  local st = dv().state
  local text = table.concat(M.markdown(st.session.target, st.review.comments), "\n") .. "\n"
  vim.fn.setreg('"', text)
  if vim.fn.has("clipboard") == 1 then pcall(vim.fn.setreg, "+", text) end
  notify(("copied %d open comments"):format(#M.open_list(st.review.comments)))
  return text
end

return M
