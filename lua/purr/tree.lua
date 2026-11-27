-- The file tree: Overview, then the changed files as a directory tree with status, viewed mark and counts; a viewed footer.
-- `build` is pure; the rest draws it in the left window of the review tab.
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

--- Lay out the tree. `entries` = model.files ({ file, viewed }); opts:
---   collapsed = { [dir] = true }, counts = { [path] = n } (comments + findings),
---   guide = a valid guide: the files flat in `entries` order (guide.order)
---   under "To read" and "Skim or trust" instead of the directory tree;
---   sections = model.sections (guide order): the sections, numbered, with
---   their files beneath (rows carry `section` and `line`, the diff line).
--- Returns { lines, rows, hls, file_line, viewed, total }:
---   rows[l] = { kind = "overview"|"group"|"section"|"dir"|"file"|"blank"|"footer",
---               file = i?, dir = path?, section = k?, line = diff line? }
---   hls = { { line, start_col, end_col, group } } (0-based, bytes)
---   file_line[i] = the line showing file i, or its collapsed directory;
---   section_line[k], part_line["k:i"] in guide order.
function M.build(entries, opts)
  opts = opts or {}
  local collapsed, counts = opts.collapsed or {}, opts.counts or {}
  local t = { lines = {}, rows = {}, hls = {}, file_line = {}, viewed = 0, total = #entries }
  local function add(text, row, spans)
    table.insert(t.lines, text)
    table.insert(t.rows, row)
    for _, s in ipairs(spans or {}) do table.insert(t.hls, { #t.lines - 1, s[1], s[2], s[3] }) end
    return #t.lines
  end
  add("Overview", { kind = "overview" }, { { 0, #"Overview", "PurrTreeOverview" } })

  local function file_row(i, indent, name, tag)
    local e = entries[i]
    if e.viewed == "viewed" then t.viewed = t.viewed + 1 end
    local mark = ({ viewed = "✓", changed = "~" })[e.viewed] or " "
    local letter = model.letter(e.file)
    local n = counts[e.file.path] or 0
    local head = indent .. mark .. " "
    local text = head .. letter .. " " .. name .. (n > 0 and (" " .. n) or "")
    local spans = { { #head, #head + 1, "PurrTreeStatus" .. letter:gsub("%?", "U") } }
    if e.viewed then table.insert(spans, { #indent, #indent + #mark, e.viewed == "viewed" and "PurrTreeViewed" or "PurrTreeChanged" }) end
    if e.viewed == "viewed" then table.insert(spans, { #head + 2, #head + 2 + #name, "PurrTreeDim" }) end
    if n > 0 then table.insert(spans, { #text - #tostring(n), #text, "PurrTreeCount" }) end
    if tag then
      text = text .. " " .. tag
      table.insert(spans, { #text - #tag, #text, "PurrTreeDim" })
    end
    t.file_line[i] = add(text, { kind = "file", file = i }, spans)
  end

  local function footer()
    add("", { kind = "blank" })
    local text = ("%d/%d viewed"):format(t.viewed, t.total)
    add(text, { kind = "footer" }, { { 0, #text, "PurrTreeDim" } })
    return t
  end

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
          local title = (sec.n and (sec.n .. ". ") or "") .. sec.title
          local text = mark .. " " .. title
          local spans = { { #mark + 1, #text, se.viewed == "viewed" and "PurrTreeDim" or "PurrTreeSection" } }
          if se.viewed then table.insert(spans, { 0, #mark, se.viewed == "viewed" and "PurrTreeViewed" or "PurrTreeChanged" }) end
          if sec.tier and sec.tier ~= "read" then
            text = text .. " · " .. sec.tier
            table.insert(spans, { #text - #sec.tier, #text, "PurrTreeDim" })
          end
          t.section_line[k] = add(text, { kind = "section", section = k, line = se.start }, spans)
          for pi, p in ipairs(sec.parts) do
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
            local l = add(row, { kind = "file", file = p.file, section = k, line = se.heads[pi] }, sp)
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

-- Window -------------------------------------------------------------------------------

local function set_hl()
  local function set(name, link) vim.api.nvim_set_hl(0, name, { link = link, default = true }) end
  set("PurrTreeOverview", "Title")
  set("PurrTreeDir", "Directory")
  set("PurrTreeStatusA", "Added")
  set("PurrTreeStatusU", "Added")
  set("PurrTreeStatusM", "Changed")
  set("PurrTreeStatusR", "Changed")
  set("PurrTreeStatusD", "Removed")
  set("PurrTreeViewed", "DiagnosticOk")
  set("PurrTreeChanged", "DiagnosticWarn")
  set("PurrTreeCount", "DiagnosticInfo")
  set("PurrTreeDim", "Comment")
  set("PurrTreeGroup", "Statement")
  set("PurrTreeSection", "Title")
end

local win_opts = {
  number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", wrap = false,
  list = false, spell = false, cursorline = true, winfixwidth = true, statuscolumn = " ",
  fillchars = "eob: ", statusline = " files",
  foldenable = false,
}

local function set_win_opts(win)
  for k, v in pairs(win_opts) do vim.api.nvim_set_option_value(k, v, { scope = "local", win = win }) end
end

local function dv() return require("purr.diffview") end

--- The tree window of the review tab, or nil.
function M.win(st)
  local tr = st.tree
  if not (tr and vim.api.nvim_buf_is_valid(tr.buf)) then return nil end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(st.tab)) do
    if vim.api.nvim_win_get_buf(w) == tr.buf then return w end
  end
end

--- Redraw the tree from the diff model (keeps the cursor line).
function M.render(st)
  local tr = st.tree
  if not (tr and tr.buf and vim.api.nvim_buf_is_valid(tr.buf)) then return end
  local t = M.build(st.model.files, { collapsed = tr.collapsed, counts = tr.counts, guide = st.session.guide,
    sections = tr.sections or st.model.sections })
  tr.layout = t
  vim.bo[tr.buf].modifiable = true
  vim.api.nvim_buf_set_lines(tr.buf, 0, -1, false, t.lines)
  vim.bo[tr.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(tr.buf, ns, 0, -1)
  for _, h in ipairs(t.hls) do
    vim.api.nvim_buf_set_extmark(tr.buf, ns, h[1], h[2], { end_col = h[3], hl_group = h[4] })
  end
end

--- <CR>: Overview → the overview; a directory → collapse or expand; a file or
--- section → the diff at its header.
function M.select()
  local st = dv().state
  local t = st and st.tree and st.tree.layout
  if not t then return end
  local tree_win = vim.api.nvim_get_current_win()
  local l = vim.api.nvim_win_get_cursor(tree_win)[1]
  local r = t.rows[l]
  if not r then return end
  if r.kind == "overview" then
    require("purr.overview").show(st)
  elseif r.kind == "dir" then
    st.tree.collapsed[r.dir] = not st.tree.collapsed[r.dir] or nil
    M.render(st)
    pcall(vim.api.nvim_win_set_cursor, tree_win, { l, 0 })
  elseif r.line then
    dv().goto_line(r.line)
  elseif r.kind == "file" then
    dv().goto_file(r.file)
  end
end

--- Put the tree cursor on the file shown at the diff cursor (or on Overview).
function M.follow(st)
  local w = st and M.win(st)
  local t = st and st.tree and st.tree.layout
  if not (w and t) then return end
  local l = 1
  local center = dv().center_win(st)
  if center and vim.api.nvim_win_get_buf(center) == st.buf then
    local r = st.model.rows[vim.api.nvim_win_get_cursor(center)[1]]
    if r and r.section and t.section_line then
      l = (r.kind ~= "section" and t.part_line[r.section .. ":" .. tostring(r.file)]) or t.section_line[r.section] or l
    else
      l = r and t.file_line[r.file] or l
    end
  end
  if vim.api.nvim_win_get_cursor(w)[1] ~= l then pcall(vim.api.nvim_win_set_cursor, w, { l, 0 }) end
end

local function new_buf(st)
  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_name, buf, "purr: " .. st.session.target.key .. " files")
  vim.bo[buf].bufhidden, vim.bo[buf].modifiable, vim.bo[buf].filetype = "hide", false, "purr-tree"
  local k = require("purr").config.keys
  local function map(lhs, fn, desc)
    if lhs and lhs ~= "" then vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, desc = "purr: " .. desc }) end
  end
  map(k.toggle, M.select, "open the file, the overview, or fold a directory")
  map(k.overview, function() require("purr.overview").show(st) end, "overview")
  map(k.refresh, function() require("purr").command({ "refresh" }) end, "refresh")
  map(k.help, function() dv().help() end, "help")
  map(k.close, function() dv().close() end, "close")
  vim.api.nvim_create_autocmd("BufWinEnter", { buffer = buf, callback = function() set_win_opts(0) end })
  return buf
end

--- Make sure the review tab has the tree window left of `center`, and draw it.
function M.open(st, center)
  set_hl()
  st.tree = st.tree or { collapsed = {}, counts = {} }
  if not (st.tree.buf and vim.api.nvim_buf_is_valid(st.tree.buf)) then st.tree.buf = new_buf(st) end
  if not M.win(st) then
    local w = vim.api.nvim_open_win(st.tree.buf, false, { split = "left", win = center,
      width = require("purr").config.tree_width })
    set_win_opts(w)
  end
  M.render(st)
  M.follow(st)
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("purr.tree.hl", {}),
  callback = set_hl,
})

return M
