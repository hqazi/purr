-- The overview: a header for the target, the guide's sections, the PR
-- description with markdown highlighting or the commit subjects, then the
-- comments. A centred float over the review; <localleader>o opens and
-- closes it. The buffer is the panel's (pst.overview).
local git = require("purr.git")
local util = require("purr.util")

local M = {}

local ns = vim.api.nvim_create_namespace("purr.overview")

--- The overview is laid out in at most this many columns, however wide the editor.
M.max_width = 100

local function short(oid) return oid and oid:sub(1, 7) or "?" end

--- Commit subjects in base..head: { "<short> <subject>" }.
function M.commits(top, t)
  local out = git.run({ "log", "--no-color", "--format=%h %s", t.base .. ".." .. (t.headOid or t.head or "HEAD") }, top)
  local list = {}
  for l in (out or ""):gmatch("[^\n]+") do table.insert(list, l) end
  return list
end

local function viewed_count(m)
  local n = 0
  for _, e in ipairs(m.files) do
    if e.viewed == "viewed" then n = n + 1 end
  end
  return n, #m.files
end

--- The overview's content for `st` (the panel's state), prose wrapped to fit
--- `width` text columns (default 80):
---   { lines, right = text right-aligned on line 1, hls = { { line, s, e, group } },
---     md = { first, last } (0-based lines of the description, or nil), indent }
function M.build(st, width)
  local t, top = st.session.target, st.session.top
  local o = { lines = {}, hls = {}, indent = 2, width = width or 80 }
  local function add(text, group)
    table.insert(o.lines, text)
    if group then table.insert(o.hls, { #o.lines - 1, 0, #text, group }) end
  end
  local function title(text) add(text, "PurrOverviewSection") end
  local seen, total = viewed_count(st.model)
  local viewed = ("%d/%d viewed"):format(seen, total)
  o.jumps = {}

  if t.kind == "pr" then
    add(("PR #%d · %s"):format(t.number, t.title or ""), "PurrOverviewTitle")
    o.right = table.concat(vim.tbl_filter(function(s) return s ~= "" end,
      { (t.state or ""):lower(), t.author or "", viewed }), " · ")
    if t.url then add(t.url, "PurrOverviewUrl") end
    add("")
    M.ai(st, o, add)
    title("DESCRIPTION")
    o.desc = { #o.lines }
    local body = vim.split((t.body or ""):gsub("\r\n?", "\n"), "\n", { plain = true })
    while #body > 0 and vim.trim(body[#body]) == "" do table.remove(body) end
    if #body == 0 then
      add("  (no description)", "PurrOverviewDim")
    else
      o.md = { #o.lines }
      for _, l in ipairs(body) do add(l == "" and "" or ("  " .. l)) end
      o.md[2] = #o.lines - 1
    end
    o.desc[2] = #o.lines
  else
    if t.kind == "branch" then
      add(("branch %s vs %s"):format(t.branch, t.baseRef), "PurrOverviewTitle")
    else
      add(("uncommitted changes in %s"):format(vim.fn.fnamemodify(top, ":~")), "PurrOverviewTitle")
    end
    o.right = viewed
    add(("%s..%s"):format(short(t.base), t.head and short(t.headOid) or "working tree"), "PurrOverviewDim")
    add("")
    M.ai(st, o, add)
    local commits = M.commits(top, t)
    if #commits > 0 or t.kind == "branch" then
      title(("COMMITS (%d)"):format(#commits))
      for _, c in ipairs(commits) do
        add("  " .. c)
        table.insert(o.hls, { #o.lines - 1, 2, 2 + #c:match("^%S+"), "PurrOverviewDim" })
      end
      if not t.head and require("purr.git").dirty(top) then add("  + uncommitted changes", "PurrOverviewDim") end
    end
  end
  add("")
  local cm = require("purr.comments")
  local open = cm.open_list(st.review and st.review.comments or {})
  title(("YOUR COMMENTS (%d open)"):format(#open))
  if #open == 0 then add("  none yet", "PurrOverviewDim") end
  o.comments = {}
  for _, c in ipairs(open) do
    local loc = cm.location(c)
    local first = vim.split(c.body or "", "\n", { plain = true })[1]
    local text = ("  %-10s  %s  %s"):format(c.type, loc, first)
    add(text)
    table.insert(o.hls, { #o.lines - 1, 2, 2 + #c.type, "PurrCommentType_" .. c.type })
    table.insert(o.hls, { #o.lines - 1, 14, 14 + #loc, "PurrOverviewDim" })
    o.comments[#o.lines] = c.id
  end
  M.github(st, o, add)
  return o
end

--- ON GITHUB, for a PR whose threads were fetched: the unresolved review threads (an outdated one marked so),
--- then the conversation, each on one line: author, where, the first line.
function M.github(st, o, add)
  local gh = st.session.github
  if st.session.target.kind ~= "pr" or not gh then return end
  local github = require("purr.github")
  local open = github.unresolved(gh)
  add("")
  add(("ON GITHUB (%s, %s)"):format(util.plural(#open, "unresolved thread"),
    util.plural(#gh.conversation, "comment")), "PurrOverviewSection")
  if #open + #gh.conversation == 0 then add("  nothing yet", "PurrOverviewDim") end
  local function first(body) return vim.split(vim.trim(body or ""), "\n", { plain = true })[1] or "" end
  for _, x in ipairs(open) do
    local c = x.comments[1]
    local who, loc = "@" .. c.author, github.location(x)
    local text = ("  %s  %s  %s"):format(who, loc, first(c.body))
    add(text)
    table.insert(o.hls, { #o.lines - 1, 2, 2 + #who, "PurrGithub" })
    table.insert(o.hls, { #o.lines - 1, 4 + #who, 4 + #who + #loc, "PurrOverviewDim" })
    o.jumps[#o.lines] = { file = x.file, line = not (x.outdated or x.fileLevel) and (x.endLine or x.line) or nil,
      side = x.side }
  end
  for _, c in ipairs(gh.conversation) do
    local who = "@" .. c.author
    local state = c.state and c.state ~= "commented" and (c.state:gsub("_", " ") .. ": ") or ""
    add(("  %s  %s%s"):format(who, state, first(c.body)))
    table.insert(o.hls, { #o.lines - 1, 2, 2 + #who, "PurrGithub" })
  end
end

--- The guide's sections of the overview: AI OVERVIEW, DECISIONS,
--- FINDINGS, FLOW, TO READ / SKIM OR TRUST. Adds lines with `add(text,
--- group)`; `o.jumps[line]` = { file, line, side } or { index } (a diff file).
function M.ai(st, o, add)
  local g = st.session.guide
  if not g then return end
  local gd = require("purr.guide")
  local wrap = require("purr.comments").wrap
  local function title(text, right)
    add(text, "PurrOverviewSection")
    if right then o.rights = o.rights or {}; o.rights[#o.lines - 1] = right end
  end
  local function dim(s, e) table.insert(o.hls, { #o.lines - 1, s, e, "PurrOverviewDim" }) end
  title("AI OVERVIEW" .. (g.by and ("  by " .. g.by) or ""))
  if g.by then dim(#"AI OVERVIEW", #o.lines[#o.lines]) end
  -- prose wraps to the window (at most 76 columns), not Neovim's soft wrap,
  -- which would break a pre-wrapped line again in a narrow window
  local function fit(indent) return math.max(20, math.min(M.max_width - 2, o.width) - indent) end
  for _, l in ipairs(wrap(g.summary, fit(2))) do add("  " .. l) end
  if g.diagram then
    add("")
    for _, l in ipairs(vim.split(g.diagram, "\n", { plain = true })) do add("  " .. l, "PurrOverviewDiagram") end
  end
  add("")
  if g.decisions and #g.decisions > 0 then
    title("DECISIONS FOR YOU")
    for _, d in ipairs(g.decisions) do
      for k, l in ipairs(wrap(d, fit(4))) do add((k == 1 and "  - " or "    ") .. l) end
    end
    add("")
  end
  local findings = gd.sorted_findings(g)
  if #findings > 0 then
    title(("FINDINGS (%d)"):format(#findings))
    for _, f in ipairs(findings) do
      local state = require("purr.comments").finding_state(st.review, f)
      local loc = vim.fn.fnamemodify(f.file, ":t") .. ":" .. f.line
      local text = ("  %-9s %-3s %s"):format(f.severity, f.id, f.title)
      local tail = state == "open" and "" or ("  (" .. (state == "dismissed" and "dismissed" or "→ " .. state) .. ")")
      add(text .. "  " .. loc .. tail)
      table.insert(o.hls, { #o.lines - 1, 2, 2 + #f.severity, "PurrFinding_" .. f.severity })
      dim(#text + 2, #text + 2 + #loc + #tail)
      if state ~= "open" then dim(2, #text) end
      o.jumps[#o.lines] = { file = f.file, line = f.endLine or f.line, side = f.side or "head" }
    end
    add("")
  end
  for _, fl in ipairs(g.flows or {}) do
    local head = "FLOW  " .. (fl.name or "")
    add(head .. (fl.caption and (" · " .. fl.caption) or ""), "PurrOverviewSection")
    dim(#head, #o.lines[#o.lines])
    local w = 0
    for _, s in ipairs(fl.steps or {}) do w = math.max(w, vim.fn.strdisplaywidth(s.label or "")) end
    for _, s in ipairs(fl.steps or {}) do
      local label = (s.label or "") .. (" "):rep(w - vim.fn.strdisplaywidth(s.label or ""))
      local loc = s.file and (s.file .. (s.line and (":" .. s.line) or "")) or ""
      local text = "  " .. label .. "  " .. loc
      add(text .. (s.note and ("  " .. s.note) or ""))
      dim(#text, #o.lines[#o.lines])
      if s.file then o.jumps[#o.lines] = { file = s.file, line = s.line or 1, side = "head" } end
    end
    add("")
  end
  if st.session.sections then return M.sections(st, o, add, dim) end
  local groups = { read = {}, other = {} }
  for i, e in ipairs(st.model.files) do table.insert(groups[gd.group(g, e.file)], i) end
  for _, grp in ipairs({ { "read", "TO READ" }, { "other", "SKIM OR TRUST" } }) do
    if #groups[grp[1]] > 0 then
      title(grp[2])
      for _, i in ipairs(groups[grp[1]]) do
        local e = st.model.files[i]
        local entry = gd.entry(g, e.file)
        local box = e.viewed == "viewed" and "[x] " or "[ ] "
        local text = "  " .. box .. e.file.path
        local tier = grp[1] == "other" and entry and ("  " .. entry.tier) or ""
        add(text .. tier)
        dim(#text, #o.lines[#o.lines])
        o.jumps[#o.lines] = { index = i }
      end
      add("")
    end
  end
end

--- TO READ / SKIM OR TRUST from the guide's sections: `[x] n. title`, the
--- open findings in it on the right; <CR> jumps to the section.
function M.sections(st, o, add, dim)
  local gd, model = require("purr.guide"), require("purr.model")
  local secs, files = st.session.sections, st.session.files
  local seen = st.review.sections or {}
  o.rights = o.rights or {}
  for _, grp in ipairs({ { "read", "TO READ" }, { "other", "SKIM OR TRUST" } }) do
    local first = true
    for k, sec in ipairs(secs) do
      if sec.group == grp[1] then
        if first then add(grp[2], "PurrOverviewSection"); first = false end
        local box = seen[sec.id] == model.section_hash(sec, files) and "[x] " or "[ ] "
        local text = "  " .. box .. (sec.n and (sec.n .. ". ") or "") .. sec.title
        local tier = sec.tier and sec.tier ~= "read" and ("  " .. sec.tier) or ""
        add(text .. tier)
        dim(#text, #o.lines[#o.lines])
        local sev = {}
        for _, f in ipairs(gd.findings_in(st.session.guide, sec, files)) do
          if gd.open(st.review, f) then sev[f.severity] = (sev[f.severity] or 0) + 1 end
        end
        local right = {}
        for _, name in ipairs(gd.SEVERITIES) do
          if sev[name] then table.insert(right, ("● %d %s"):format(sev[name], name)) end
        end
        if #right > 0 then o.rights[#o.lines - 1] = table.concat(right, "  ") end
        o.jumps[#o.lines] = { section = k }
      end
    end
    if not first then add("") end
  end
end

--- Put `text` right-aligned on 0-based line `l` of the overview, inside the
--- text area of window `w` (a `right_align` virt_text wraps onto the next
--- screen line when the window has a statuscolumn and 'wrap').
local function right(buf, w, l, text)
  local width = vim.fn.strdisplaywidth(text)
  local area = 80
  if w then
    local info = vim.fn.getwininfo(w)[1]
    area = math.min(M.max_width, vim.api.nvim_win_get_width(w) - (info and info.textoff or 0))
  end
  local line = vim.api.nvim_buf_get_lines(buf, l, l + 1, false)[1] or ""
  local col = area - width - 1
  if col < vim.fn.strdisplaywidth(line) + 2 then
    vim.api.nvim_buf_set_extmark(buf, ns, l, 0, { virt_text = { { text, "PurrOverviewDim" } }, virt_text_pos = "eol" })
  else
    vim.api.nvim_buf_set_extmark(buf, ns, l, 0, { virt_text = { { text, "PurrOverviewDim" } }, virt_text_win_col = col })
  end
end

--- Highlight markdown `lines` (0-based buffer lines first..last, each indented
--- by `indent` bytes) with the markdown treesitter parser, if there is one.
local function markdown(buf, first, last, indent)
  local raw = vim.api.nvim_buf_get_lines(buf, first, last + 1, false)
  local text = table.concat(vim.tbl_map(function(l) return l:sub(indent + 1) end, raw), "\n")
  local ok, parser = pcall(vim.treesitter.get_string_parser, text, "markdown")
  if not ok or not parser then return end
  if not pcall(function() parser:parse(true) end) then return end
  parser:for_each_tree(function(tree, lt)
    local q = vim.treesitter.query.get(lt:lang(), "highlights")
    if not q then return end
    for id, node in q:iter_captures(tree:root(), text) do
      local name = q.captures[id]
      if not (name:find("^_") or name == "spell" or name == "nospell" or name == "conceal") then
        local sr, sc, er, ec = node:range()
        pcall(vim.api.nvim_buf_set_extmark, buf, ns, first + sr, sc + indent, {
          end_row = first + er, end_col = ec > 0 and ec + indent or 0,
          hl_group = "@" .. name .. "." .. lt:lang(), priority = 110, strict = false })
      end
    end
  end)
end

--- Overview buffers drawn so far: { [buf] = st }, to redraw on resize.
local shown = setmetatable({}, { __mode = "v" })

--- Draw the overview into its buffer.
function M.render(st)
  local ov = st.overview
  -- the overview's window, in whichever tab page
  local w = vim.fn.win_findbuf(ov.buf)[1] or -1
  local rw = w > 0 and w or nil
  ov.width = rw and vim.api.nvim_win_get_width(rw) - ((vim.fn.getwininfo(rw)[1] or {}).textoff or 0) or nil
  shown[ov.buf] = st
  local o = M.build(st, ov.width)
  ov.content = o
  vim.bo[ov.buf].modifiable = true
  vim.api.nvim_buf_set_lines(ov.buf, 0, -1, false, o.lines)
  vim.bo[ov.buf].modifiable = false
  util.apply_hls(ov.buf, ns, o.hls)
  if o.right then right(ov.buf, rw, 0, o.right) end
  for l, text in pairs(o.rights or {}) do right(ov.buf, rw, l, text) end
  if o.md then markdown(ov.buf, o.md[1], o.md[2], o.indent) end
  -- new lines drop the manual fold: put it back where the overview is shown
  if w and w > 0 and vim.api.nvim_win_get_buf(w) == ov.buf then M.fold_description(st, w) end
end

--- Fold DESCRIPTION (closed) when a guide exists, in window `w`.
function M.fold_description(st, w)
  local d = st.session.guide and st.overview.content.desc
  vim.api.nvim_set_option_value("foldenable", d ~= nil, { scope = "local", win = w })
  if not d then return end
  vim.api.nvim_win_call(w, function()
    vim.wo.foldmethod = "manual"
    vim.wo.foldtext = "v:lua.require'purr.overview'.foldtext()"
    vim.cmd("normal! zE")
    vim.cmd(("%d,%dfold"):format(d[1], d[2]))
  end)
end

function M.foldtext()
  return { { "DESCRIPTION", "PurrOverviewSection" },
    { ("  ▸ %d lines, <CR> to open"):format(vim.v.foldend - vim.v.foldstart), "PurrOverviewDim" } }
end

-- The float ---------------------------------------------------------------------

--- { win, prev, aug }: the overview's float and the window it was opened from.
M.float = {}

local function pst() local p = require("purr.panel").state; return p and p.pst end

--- Is the overview's float open?
function M.is_open()
  return M.float.win ~= nil and vim.api.nvim_win_is_valid(M.float.win)
end

local win_opts = {
  number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", list = false, spell = false,
  cursorline = true, statuscolumn = "  ", fillchars = "eob: ,fold: ", wrap = true, linebreak = true,
  breakindent = true, breakindentopt = "shift:2", conceallevel = 0,
}

--- Centred, about 80% of the editor (like the dashboard), at most M.max_width text columns wide.
local function geometry()
  local cols, lines = vim.o.columns, vim.o.lines
  local width = math.max(math.min(M.max_width + #win_opts.statuscolumn, math.floor(cols * 0.8), cols - 2), 1)
  local height = math.max(math.min(math.floor(lines * 0.8), lines - 4), 1)
  return { relative = "editor", width = width, height = height,
    row = math.max(math.floor((lines - height) / 2) - 1, 0), col = math.max(math.floor((cols - width) / 2), 0) }
end

--- Open the overview in a float over the review, cursor on top.
function M.open()
  local st = pst()
  if not st then return end
  if M.is_open() then
    vim.api.nvim_set_current_win(M.float.win)
  else
    M.close()
    local prev = vim.api.nvim_get_current_win()
    local cfg = geometry()
    cfg.style, cfg.border, cfg.title, cfg.title_pos = "minimal", "rounded", " overview ", "center"
    local w = vim.api.nvim_open_win(st.overview.buf, true, cfg)
    for k, v in pairs(win_opts) do vim.api.nvim_set_option_value(k, v, { scope = "local", win = w }) end
    local f = { win = w, prev = prev, aug = vim.api.nvim_create_augroup("purr.overview.float", { clear = true }) }
    M.float = f
    vim.api.nvim_create_autocmd("VimResized", { group = f.aug, callback = function()
      if M.float ~= f or not M.is_open() then return end
      vim.api.nvim_win_set_config(f.win, geometry())
      M.render(st)
    end })
    -- the float goes when the cursor leaves it (a jump, a click elsewhere)
    vim.api.nvim_create_autocmd("WinLeave", { group = f.aug, callback = function()
      if M.float == f and vim.api.nvim_get_current_win() == f.win then
        vim.schedule(function() if M.float == f then M.close() end end)
      end
    end })
  end
  M.render(st)
  pcall(vim.api.nvim_win_set_cursor, M.float.win, { 1, 0 })
end

--- Close the overview's float, back to the window it was opened from.
function M.close()
  local f = M.float
  M.float = {}
  if f.aug then pcall(vim.api.nvim_del_augroup_by_id, f.aug) end
  if f.win and vim.api.nvim_win_is_valid(f.win) then
    local back = vim.api.nvim_get_current_win() == f.win and f.prev and vim.api.nvim_win_is_valid(f.prev)
    pcall(vim.api.nvim_win_close, f.win, true)
    if back then pcall(vim.api.nvim_set_current_win, f.prev) end
  end
end

--- <localleader>o, :Purr overview: open the overview, or close it.
function M.toggle()
  if M.is_open() then return M.close() end
  M.open()
end

--- <CR> in the overview: a comment line opens its file at the line, a
--- section its first hunk, a file or finding/flow line the file, the float
--- closed first; on the DESCRIPTION fold, toggle it.
function M.enter()
  local st = pst()
  if not st then return end
  local ov = require("purr.overlay")
  local c = st.overview.content or {}
  local l = vim.api.nvim_win_get_cursor(0)[1]
  local id = (c.comments or {})[l]
  local j = (c.jumps or {})[l]
  if not (id or j) then
    if c.desc and l >= c.desc[1] and l <= c.desc[2] then vim.cmd("silent! normal! za") end
    return
  end
  M.close()
  if j and j.section then return ov.open_section(j.section) end
  if j and j.index then return ov.open_file(j.index) end
  if j and j.file then
    for i, f in ipairs(st.session.files) do
      if f.path == j.file or f.old_path == j.file then
        return ov.open_file(i, (j.side ~= "base" and f.status ~= "deleted") and j.line or nil)
      end
    end
    return
  end
  for _, cm in ipairs(st.review.comments) do
    if cm.id == id then
      for i, f in ipairs(st.session.files) do
        if f.path == cm.file then return ov.open_file(i, (not cm.fileLevel) and (cm.endLine or cm.line) or nil) end
      end
    end
  end
end

--- The overview buffer's keys: <CR> opens the item, q and the overview key close the float.
function M.map_keys(buf)
  local function map(lhs, fn, desc)
    if lhs and lhs ~= "" then vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, desc = "purr: " .. desc }) end
  end
  map("<CR>", M.enter, "open the item")
  map("q", M.close, "close the overview")
  map(require("purr").resolve_keys(require("purr").config).overview, M.close, "close the overview")
end

--- Windows `wins` were resized: rewrap the overviews whose text width changed.
function M.resized(wins)
  for _, w in ipairs(wins) do
    local b = vim.api.nvim_win_is_valid(w) and vim.api.nvim_win_get_buf(w)
    local st = b and shown[b]
    if st and st.overview and st.overview.buf == b then
      local info = vim.fn.getwininfo(w)[1] or {}
      if vim.api.nvim_win_get_width(w) - (info.textoff or 0) ~= st.overview.width then M.render(st) end
    end
  end
end

vim.api.nvim_create_autocmd("WinResized", {
  group = vim.api.nvim_create_augroup("purr.overview.resize", {}),
  callback = function() M.resized(vim.v.event.windows or {}) end,
})

return M
