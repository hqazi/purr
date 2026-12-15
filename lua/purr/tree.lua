-- The file tree: Overview, then the changed files as a directory tree with status, viewed mark and counts; a viewed footer.
-- `build` is pure; `render` draws it into the Purr panel's files view.
local model = require("purr.model")

local M = {}

local ns = vim.api.nvim_create_namespace("purr.tree")

-- Pure layout ------------------------------------------------------------------------

--- Directory nodes from the file entries (model.files), in path order; a
--- directory whose only child is a directory merges with it (`app/generated`).
local function nodes(entries)
  local root = { children = {} }
  for i, e in ipairs(entries) do
    local parts = vim.split(e.file.path, "/", { plain = true })
    local node, path = root, nil
    for k = 1, #parts - 1 do
      path = path and (path .. "/" .. parts[k]) or parts[k]
      local child
      for _, c in ipairs(node.children) do
        if c.dir == path then child = c end
      end
      if not child then
        child = { dir = path, name = parts[k], children = {} }
        table.insert(node.children, child)
      end
      node = child
    end
    table.insert(node.children, { file = i, name = parts[#parts] })
  end
  local function squash(node)
    for _, c in ipairs(node.children) do
      if c.dir then
        while #c.children == 1 and c.children[1].dir do
          local only = c.children[1]
          c.name, c.dir, c.children = c.name .. "/" .. only.name, only.dir, only.children
        end
        squash(c)
      end
    end
  end
  squash(root)
  return root
end

local function count_files(node)
  local n = 0
  for _, c in ipairs(node.children) do n = n + (c.file and 1 or count_files(c)) end
  return n
end

--- The header lines of the files view (pure). `ctx`: { target, viewed, total,
--- sections = { viewed, total }? (with guide sections they are counted instead
--- of files), findings = open findings, comments = open comments,
--- note = text for the end of the last line, e.g. a guide run's progress }.
function M.header(ctx)
  local t = ctx.target or {}
  local first = t.kind == "pr" and ("PR #%d %s"):format(t.number or 0, t.title or ""):gsub("%s+$", "")
    or t.kind == "branch" and ("branch " .. (t.branch or "?"))
    or "uncommitted changes"
  local second = ctx.sections
      and ("%d of %d sections viewed"):format(ctx.sections.viewed, ctx.sections.total)
    or ("%d of %d files viewed"):format(ctx.viewed or 0, ctx.total or 0)
  local third = ("findings %d · comments %d open"):format(ctx.findings or 0, ctx.comments or 0)
  if ctx.note and ctx.note ~= "" then third = third .. " · " .. ctx.note end
  return { first, second, third }
end

--- Lay out the tree. `entries` = model.build(…).files ({ file, viewed }); opts:
---   collapsed = { [dir] = true }, counts = { [path] = n } (comments + findings),
---   guide = a valid guide: the files flat in `entries` order (guide.order)
---   under "To read" and "Skim or trust" instead of the directory tree;
---   sections = panel.sections (guide order): { sec, viewed }, the sections
---   numbered, with their files beneath (rows carry `section`);
---   header = the context of `M.header` (target, findings, comments, note):
---   the lines come first, then a blank line, so every row below them is
---   shifted by `offset`; current = the file index shown in the code window
---   (marked ▸), current_section likewise for sections.
--- Returns { lines, rows, hls, file_line, viewed, total, offset }:
---   rows[l] = { kind = "header"|"overview"|"group"|"section"|"dir"|"file"|"blank",
---               file = i?, dir = path?, section = k? }
---   hls = { { line, start_col, end_col, group } } (0-based, bytes)
---   file_line[i] = the line showing file i, or its collapsed directory;
---   section_line[k], part_line["k:i"] in guide order.
function M.build(entries, opts)
  opts = opts or {}
  local collapsed, counts = opts.collapsed or {}, opts.counts or {}
  local t = { lines = {}, rows = {}, hls = {}, file_line = {}, viewed = 0, total = #entries, offset = 0 }
  local function add(text, row, spans)
    table.insert(t.lines, text)
    table.insert(t.rows, row)
    for _, s in ipairs(spans or {}) do table.insert(t.hls, { #t.lines - 1, s[1], s[2], s[3] }) end
    return #t.lines
  end
  if opts.header then
    local ctx = vim.tbl_extend("force", opts.header, { total = #entries, viewed = 0 })
    for _, e in ipairs(entries) do
      if e.viewed == "viewed" then ctx.viewed = ctx.viewed + 1 end
    end
    if opts.sections and #opts.sections > 0 then
      ctx.sections = { viewed = 0, total = #opts.sections }
      for _, se in ipairs(opts.sections) do
        if se.viewed == "viewed" then ctx.sections.viewed = ctx.sections.viewed + 1 end
      end
    end
    for k, text in ipairs(M.header(ctx)) do
      add(text, { kind = "header" }, { { 0, #text, k == 1 and "PurrTreeTarget" or "PurrTreeDim" } })
    end
    add("", { kind = "blank" })
    t.offset = #t.lines
  end
  add("Overview", { kind = "overview" }, { { 0, #"Overview", "PurrTreeOverview" } })

  local function file_row(i, indent, name, tag)
    local e = entries[i]
    if e.viewed == "viewed" then t.viewed = t.viewed + 1 end
    local mark = ({ viewed = "✓", changed = "~" })[e.viewed] or " "
    if opts.current == i then mark = "▸" end
    local letter = model.letter(e.file)
    local n = counts[e.file.path] or 0
    local head = indent .. mark .. " "
    local text = head .. letter .. " " .. name .. (n > 0 and (" " .. n) or "")
    local spans = { { #head, #head + 1, "PurrTreeStatus" .. letter:gsub("%?", "U") } }
    if opts.current == i then
      table.insert(spans, { #indent, #indent + #mark, "PurrTreeCurrent" })
    elseif e.viewed then
      table.insert(spans, { #indent, #indent + #mark, e.viewed == "viewed" and "PurrTreeViewed" or "PurrTreeChanged" })
    end
    if e.viewed == "viewed" then table.insert(spans, { #head + 2, #head + 2 + #name, "PurrTreeDim" }) end
    if n > 0 then table.insert(spans, { #text - #tostring(n), #text, "PurrTreeCount" }) end
    if tag then
      text = text .. " " .. tag
      table.insert(spans, { #text - #tag, #text, "PurrTreeDim" })
    end
    t.file_line[i] = add(text, { kind = "file", file = i }, spans)
  end

  local function footer() return t end

  -- Guide order: the sections, numbered, each with its files beneath.
  if opts.sections and #opts.sections > 0 then
    t.section_line, t.part_line = {}, {}
    for _, e in ipairs(entries) do
      if e.viewed == "viewed" then t.viewed = t.viewed + 1 end
    end
    for _, grp in ipairs({ { "read", "To read" }, { "other", "Skim or trust" } }) do
      local first = true
      for k, se in ipairs(opts.sections) do
        local sec = se.sec
        if sec.group == grp[1] then
          if first then add(grp[2], { kind = "group" }, { { 0, #grp[2], "PurrTreeGroup" } }); first = false end
          local mark = ({ viewed = "✓", changed = "~" })[se.viewed] or " "
          if opts.current_section == k then mark = "▸" end
          local title = (sec.n and (sec.n .. ". ") or "") .. sec.title
          local text = mark .. " " .. title
          local spans = { { #mark + 1, #text, se.viewed == "viewed" and "PurrTreeDim" or "PurrTreeSection" } }
          if opts.current_section == k then
            table.insert(spans, { 0, #mark, "PurrTreeCurrent" })
          elseif se.viewed then
            table.insert(spans, { 0, #mark, se.viewed == "viewed" and "PurrTreeViewed" or "PurrTreeChanged" })
          end
          if sec.tier and sec.tier ~= "read" then
            text = text .. " · " .. sec.tier
            table.insert(spans, { #text - #sec.tier, #text, "PurrTreeDim" })
          end
          t.section_line[k] = add(text, { kind = "section", section = k }, spans)
          for _, p in ipairs(sec.parts) do
            local e = entries[p.file]
            local letter = model.letter(e.file)
            local dir, name = e.file.path:match("^(.*)/([^/]+)$")
            local row = "    " .. letter .. " " .. (name or e.file.path)
            local sp = { { 4, 5, "PurrTreeStatus" .. letter:gsub("%?", "U") } }
            local n = counts[e.file.path] or 0
            if n > 0 then
              row = row .. " " .. n
              table.insert(sp, { #row - #tostring(n), #row, "PurrTreeCount" })
            end
            if dir then
              row = row .. " " .. dir
              table.insert(sp, { #row - #dir, #row, "PurrTreeDim" })
            end
            local l = add(row, { kind = "file", file = p.file, section = k }, sp)
            t.part_line[k .. ":" .. p.file] = l
            t.file_line[p.file] = t.file_line[p.file] or l
          end
        end
      end
    end
    return footer()
  end

  -- With a guide: the files flat in review order, under "To read" and "Skim or trust".
  if opts.guide then
    local g, gd = opts.guide, require("purr.guide")
    for _, grp in ipairs({ { "read", "To read" }, { "other", "Skim or trust" } }) do
      local first = true
      for i, e in ipairs(entries) do
        if gd.group(g, e.file) == grp[1] then
          if first then add(grp[2], { kind = "group" }, { { 0, #grp[2], "PurrTreeGroup" } }); first = false end
          local dir, name = e.file.path:match("^(.*)/([^/]+)$")
          local tier = grp[1] == "other" and gd.tier(g, e.file)
          local tag = table.concat(vim.tbl_filter(function(s) return s end, { dir or nil, tier or nil }), " · ")
          file_row(i, "", name or e.file.path, tag ~= "" and tag or nil)
        end
      end
    end
    return footer()
  end

  local function walk(node, depth, hidden_at)
    for _, c in ipairs(node.children) do
      local indent = ("  "):rep(depth)
      if c.dir then
        local closed = collapsed[c.dir]
        local l = hidden_at
        if not hidden_at then
          local text = indent .. (closed and "▸ " or "▾ ") .. c.name .. "/"
          if closed then text = text .. (" (%d)"):format(count_files(c)) end
          l = add(text, { kind = "dir", dir = c.dir }, { { #indent, #text, "PurrTreeDir" } })
        end
        walk(c, depth + 1, hidden_at or (closed and l) or nil)
      elseif hidden_at then
        if entries[c.file].viewed == "viewed" then t.viewed = t.viewed + 1 end
        t.file_line[c.file] = hidden_at
      else
        file_row(c.file, indent, c.name)
      end
    end
  end
  walk(nodes(entries), 0, nil)
  return footer()
end

-- Panel ----------------------------------------------------------------------------------

local function set_hl()
  local function set(name, link) vim.api.nvim_set_hl(0, name, { link = link, default = true }) end
  set("PurrTreeOverview", "Title")
  set("PurrTreeDir", "Directory")
  set("PurrTreeStatusA", "Added")
  set("PurrTreeStatusU", "Added")
  set("PurrTreeStatusM", "Changed")
  set("PurrTreeStatusR", "Changed")
  set("PurrTreeStatusD", "Removed")
  set("PurrTreeTarget", "Title")
  set("PurrTreeCurrent", "DiagnosticInfo")
  set("PurrTreeViewed", "DiagnosticOk")
  set("PurrTreeChanged", "DiagnosticWarn")
  set("PurrTreeCount", "DiagnosticInfo")
  set("PurrTreeDim", "Comment")
  set("PurrTreeGroup", "Statement")
  set("PurrTreeSection", "Title")
end

--- Redraw the tree into `st.tree.buf` (the panel's state; keeps the cursor line).
function M.render(st)
  local tr = st.tree
  if not (tr and tr.buf and vim.api.nvim_buf_is_valid(tr.buf)) then return end
  set_hl()
  local ov = require("purr.overlay")
  local step = tr.sections and ov.current_step()
  local sess = st.session
  local t = M.build(st.model.files, { collapsed = tr.collapsed, counts = tr.counts, guide = sess.guide,
    sections = tr.sections, current = ov.state and ov.state.current, current_section = step and step.section,
    header = { target = sess.target, findings = tr.findings or 0, comments = tr.open_comments or 0, note = tr.note } })
  tr.layout = t
  tr.shown = { ov.state and ov.state.current, step and step.section }
  vim.bo[tr.buf].modifiable = true
  vim.api.nvim_buf_set_lines(tr.buf, 0, -1, false, t.lines)
  vim.bo[tr.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(tr.buf, ns, 0, -1)
  for _, h in ipairs(t.hls) do
    vim.api.nvim_buf_set_extmark(tr.buf, ns, h[1], h[2], { end_col = h[3], hl_group = h[4] })
  end
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("purr.tree.hl", {}),
  callback = set_hl,
})

return M
