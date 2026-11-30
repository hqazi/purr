-- The overview: a header for the target, the guide's sections, the PR
-- description with markdown highlighting or the commit subjects, then the
-- comments. Shown in the centre window; `o` goes back and forth.
local git = require("purr.git")

local M = {}

local ns = vim.api.nvim_create_namespace("purr.overview")

local function dv() return require("purr.diffview") end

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

--- The overview's content for `st` (diffview state), prose wrapped to fit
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
  return o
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
  local function fit(indent) return math.max(20, math.min(78, o.width) - indent) end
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
    area = vim.api.nvim_win_get_width(w) - (info and info.textoff or 0)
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

local function set_hl()
  local function set(name, link) vim.api.nvim_set_hl(0, name, { link = link, default = true }) end
  set("PurrOverviewTitle", "Title")
  set("PurrOverviewSection", "Statement")
  set("PurrOverviewUrl", "Underlined")
  set("PurrOverviewDim", "Comment")
  set("PurrOverviewDiagram", "Special")
end

--- Overview buffers drawn so far: { [buf] = st }, to redraw on resize.
local shown = setmetatable({}, { __mode = "v" })

--- Draw the overview into its buffer.
function M.render(st)
  require("purr.comments").set_hl()
  local ov = st.overview
  local w = st.tab and dv().center_win(st) or vim.fn.bufwinid(ov.buf) -- the panel has no tab
  local rw = w and w > 0 and vim.api.nvim_win_get_buf(w) == ov.buf and w or nil
  ov.width = rw and vim.api.nvim_win_get_width(rw) - ((vim.fn.getwininfo(rw)[1] or {}).textoff or 0) or nil
  shown[ov.buf] = st
  local o = M.build(st, ov.width)
  ov.content = o
  vim.bo[ov.buf].modifiable = true
  vim.api.nvim_buf_set_lines(ov.buf, 0, -1, false, o.lines)
  vim.bo[ov.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(ov.buf, ns, 0, -1)
  for _, h in ipairs(o.hls) do
    vim.api.nvim_buf_set_extmark(ov.buf, ns, h[1], h[2], { end_col = h[3], hl_group = h[4] })
  end
  if o.right then right(ov.buf, rw, 0, o.right) end
  for l, text in pairs(o.rights or {}) do right(ov.buf, rw, l, text) end
  if o.md then markdown(ov.buf, o.md[1], o.md[2], o.indent) end
  -- new lines drop the manual fold: put it back where the overview is shown
  if w and w > 0 and vim.api.nvim_win_get_buf(w) == ov.buf then M.fold_description(st, w) end
end

local win_opts = {
  number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", wrap = true,
  linebreak = true, list = false, spell = false, cursorline = false, statuscolumn = " ",
  fillchars = "eob: ,fold: ",
  foldenable = false, conceallevel = 0,
}

local function new_buf(st)
  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, buf, "purr: " .. st.session.target.key .. " overview")
  vim.bo[buf].bufhidden, vim.bo[buf].modifiable, vim.bo[buf].filetype = "hide", false, "purr-overview"
  local k = require("purr").config.keys
  local function map(lhs, fn, desc)
    if lhs and lhs ~= "" then vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, desc = "purr: " .. desc }) end
  end
  map(k.overview, function() dv().show_diff() end, "back to the diff")
  map(k.toggle, function() M.enter(st) end, "jump to the item")
  map(k.submit, function() require("purr.submit").open() end, "submit to GitHub")
  map(k.refresh, function() require("purr").command({ "refresh" }) end, "refresh")
  map(k.help, function() dv().help() end, "help")
  map(k.close, function() dv().close() end, "close")
  vim.api.nvim_create_autocmd("BufWinEnter", { buffer = buf, callback = function()
    for o, v in pairs(win_opts) do vim.api.nvim_set_option_value(o, v, { scope = "local", win = 0 }) end
  end })
  return buf
end

--- <CR> in the overview: jump to the comment, finding, flow step or file
--- under the cursor; on the DESCRIPTION fold, toggle it.
function M.enter(st)
  local c = st.overview.content
  local l = vim.api.nvim_win_get_cursor(0)[1]
  local id = (c.comments or {})[l]
  if id then return require("purr.comments").jump_to(id) end
  local j = (c.jumps or {})[l]
  if j and j.index then return dv().goto_file(j.index) end
  if j and j.section then
    local se = st.model.sections[j.section]
    if se then return dv().goto_line(se.start) end
    local sec = st.session.sections[j.section]
    return dv().goto_file(sec.parts[1].file)
  end
  if j then
    local line = require("purr.model").find(st.model, j.file, j.side, j.line)
    if not line then return end
    dv().show_diff()
    vim.cmd("silent! " .. line .. "foldopen")
    return vim.api.nvim_win_set_cursor(0, { line, 0 })
  end
  if c.desc and l >= c.desc[1] and l <= c.desc[2] then vim.cmd("silent! normal! za") end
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

--- Show the overview in the centre window and focus it.
function M.show(st)
  set_hl()
  st.overview = st.overview or {}
  if not (st.overview.buf and vim.api.nvim_buf_is_valid(st.overview.buf)) then st.overview.buf = new_buf(st) end
  local w = dv().center_win(st)
  vim.api.nvim_win_set_buf(w, st.overview.buf)
  M.render(st)
  vim.api.nvim_set_current_win(w)
  vim.api.nvim_win_set_cursor(w, { 1, 0 })
  M.fold_description(st, w)
  require("purr.tree").follow(st)
end

--- Is the overview in the centre window?
function M.shown(st)
  local w = dv().center_win(st)
  return st.overview and w and vim.api.nvim_win_get_buf(w) == st.overview.buf or false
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

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("purr.overview.hl", {}),
  callback = set_hl,
})

return M
