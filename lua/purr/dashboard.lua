-- The dashboard (:Purr home, :Purr reviews, :Purr prs): one centred float with two tabs, the reviews in
-- `.purr/` (and what :Purr would open here) and the PRs from `gh pr list`. `build` is pure; the UI below it.
local git = require("purr.git")
local store = require("purr.store")
local target = require("purr.target")
local util = require("purr.util")

local M = {}

M.tabs = { "reviews", "prs" }

M.SPINNER = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

M.FOOTER = {
  reviews = "<CR> open   dd remove   D remove merged/closed   r refresh",
  prs = "<CR> open   r refresh",
}

--- The keys, for `g?` (and the docs).
M.KEYS = {
  { "R / P / <Tab>", "Reviews / Pull requests / the other tab" },
  { "<CR>", "open the review, the changes or the PR under the cursor" },
  { "dd", "remove the review under the cursor (worktree, comments, chats)" },
  { "D", "remove every merged or closed PR review" },
  { "r", "refresh" },
  { "g?", "this help / back" },
  { "q / <Esc>", "close" },
}

--- `text` cut or padded to `w` display columns (pure).
local function fit(text, w)
  local dw = vim.fn.strdisplaywidth(text)
  if dw <= w then return text .. (" "):rep(w - dw) end
  local n = vim.fn.strchars(text)
  while n > 0 and vim.fn.strdisplaywidth(vim.fn.strcharpart(text, 0, n)) > w - 1 do n = n - 1 end
  local cut = vim.fn.strcharpart(text, 0, n) .. "…"
  return cut .. (" "):rep(w - vim.fn.strdisplaywidth(cut))
end

--- A review's name in the list (pure).
function M.review_name(t)
  if t.kind == "pr" then return vim.trim(("PR #%s  %s"):format(t.number, t.title or "")) end
  if t.kind == "branch" then return "branch " .. (t.branch or "?") end
  return "uncommitted changes"
end

--- "2h" for epoch second `when` seen at `now` (pure).
local function age(when, now)
  if not when or when <= 0 then return "" end
  return target.age(os.date("!%Y-%m-%dT%H:%M:%SZ", when), now)
end

--- The PRs of `groups` (from `target.pr_list`) by group, a PR in two groups only in the first (pure).
function M.dedup(groups)
  local seen, out = {}, {}
  for _, g in ipairs(groups or {}) do
    local prs = {}
    for _, pr in ipairs(g.prs or {}) do
      if pr.number and not seen[pr.number] then
        seen[pr.number] = true
        table.insert(prs, pr)
      end
    end
    table.insert(out, { label = g.label, prs = prs })
  end
  return out
end

--- The dashboard's lines (pure). `data`:
---   { tab = "reviews" | "prs", help = bool,
---     here = { { label, files, words } } (nil while it is gathered),
---     reviews = { { key, target, open, worktree, when, viewed, total, guide, risks = { unsaved, edited } } }
---       (total and edited nil while they are gathered),
---     current = the open session's key, or nil,
---     prs = { loading = bool, err = string, groups = { { label, prs } } } }
--- `opts` = { width, now (epoch second), frame (spinner step) }.
--- Returns { lines, hls = { { line, start_col, end_col, group } } (0-based, bytes), rows = { [lnum] = row } }
--- with a row { kind = "here", words } | { kind = "review", entry } | { kind = "pr", number } on the lines
--- <CR> acts on (1-based).
function M.build(data, opts)
  opts = opts or {}
  local width = opts.width or 80
  local now = opts.now or os.time()
  local labw = math.max(16, math.floor((width - 8) / 2))
  local out = { lines = {}, hls = {}, rows = {} }

  --- One line from segments { text, group? }; `row` is what <CR> acts on there.
  local function add(segs, row)
    local s, n = "", #out.lines
    for _, sg in ipairs(segs or {}) do
      if sg[2] and #sg[1] > 0 then table.insert(out.hls, { n, #s, #s + #sg[1], sg[2] }) end
      s = s .. sg[1]
    end
    table.insert(out.lines, s)
    if row then out.rows[n + 1] = row end
  end
  local function dim(text) return { text, "PurrDashDim" } end
  --- `parts` ({ text, group? }) joined with dim " · ".
  local function joined(parts)
    local segs = {}
    for i, p in ipairs(parts) do
      if i > 1 then table.insert(segs, dim(" · ")) end
      table.insert(segs, p)
    end
    return segs
  end

  -- the header: the tabs on the left, the help and close keys on the right
  local prs = data.prs or {}
  local nprs = ""
  if prs.loading then
    nprs = " (…)"
  elseif prs.groups then
    local n = 0
    for _, g in ipairs(M.dedup(prs.groups)) do n = n + #g.prs end
    nprs = (" (%d)"):format(n)
  end
  local tabs = {
    { ("[R] Reviews (%d)"):format(#(data.reviews or {})), data.tab == "reviews" },
    { "[P] Pull requests" .. nprs, data.tab == "prs" },
  }
  local head = { { "  " } }
  for i, t in ipairs(tabs) do
    if i > 1 then table.insert(head, { "   " }) end
    table.insert(head, { t[1], t[2] and "PurrDashTabActive" or "PurrDashTab" })
  end
  local right = "g? help   q close"
  local used = 2 + vim.fn.strdisplaywidth(tabs[1][1]) + 3 + vim.fn.strdisplaywidth(tabs[2][1])
  table.insert(head, { (" "):rep(math.max(2, width - used - #right - 2)) })
  table.insert(head, dim(right))
  add(head)
  add()

  if data.help then
    add({ { "  Keys", "PurrDashTitle" } })
    for _, k in ipairs(M.KEYS) do add({ { "    " .. fit(k[1], 16) }, dim(k[2]) }) end
    add()
    add({ dim("  g? back") })
    return out
  end

  if data.tab == "prs" then
    if prs.loading then
      add({ { "  " .. M.SPINNER[(opts.frame or 0) % #M.SPINNER + 1] .. " " }, dim("loading…") })
    elseif prs.err then
      add({ { "  " .. prs.err, "PurrDashWarn" } })
    else
      local reviewed = {}
      for _, e in ipairs(data.reviews or {}) do
        if e.target.kind == "pr" and e.target.number then reviewed[e.target.number] = e end
      end
      for i, g in ipairs(M.dedup(prs.groups)) do
        if i > 1 then add() end
        local label = g.label or ""
        add({ { "  " .. label:sub(1, 1):upper() .. label:sub(2), "PurrDashTitle" } })
        if #g.prs == 0 then add({ dim("    none") }) end
        for _, pr in ipairs(g.prs) do
          local author = type(pr.author) == "table" and pr.author.login or pr.author
          local parts = {}
          if pr.isDraft then table.insert(parts, dim("draft")) end
          if author and author ~= "" then table.insert(parts, dim(author)) end
          local a = target.age(pr.updatedAt, now)
          if a ~= "" then table.insert(parts, dim(a)) end
          local e = reviewed[pr.number]
          if e then
            table.insert(parts, { "in .purr/" })
            if (e.open or 0) > 0 then table.insert(parts, dim(e.open .. " open")) end
          end
          local segs = { { "    " .. fit(("#%d  %s"):format(pr.number, pr.title or ""), labw) .. "  " } }
          add(vim.list_extend(segs, joined(parts)), { kind = "pr", number = pr.number })
        end
      end
    end
  else
    add({ { "  Here", "PurrDashTitle" } })
    if not data.here then
      add({ dim("    checking…") })
    elseif #data.here == 0 then
      add({ dim("    no changes here") })
    end
    for _, h in ipairs(data.here or {}) do
      add({ { "    " .. fit(h.label, labw) .. "  " }, dim(util.plural(h.files, "file")) }, { kind = "here", words = h.words })
    end
    add()
    add({ { "  Reviews", "PurrDashTitle" } })
    if #(data.reviews or {}) == 0 then add({ dim("    no reviews in .purr/ yet") }) end
    for _, e in ipairs(data.reviews or {}) do
      local t = e.target
      local parts = {}
      if e.total then table.insert(parts, { ("%d/%d viewed"):format(e.viewed or 0, e.total) }) end
      if (e.open or 0) > 0 then table.insert(parts, { e.open .. " open" }) end
      if e.guide then table.insert(parts, { "guide" }) end
      if t.kind == "pr" and t.state and t.state ~= "open" then table.insert(parts, { t.state, "PurrDashWarn" }) end
      local risks = e.risks or {}
      if risks.edited then table.insert(parts, { "⚠ edited", "PurrDashWarn" }) end
      if #(risks.unsaved or {}) > 0 then table.insert(parts, { "⚠ unsaved", "PurrDashWarn" }) end
      local row = { kind = "review", entry = e }
      local mark = e.key == data.current and "  ▸ " or "    "
      add(vim.list_extend({ { mark .. fit(M.review_name(t), labw) .. "  " } }, joined(parts)), row)
      local sub = {}
      if e.worktree then table.insert(sub, "worktree") end
      local a = age(e.when, now)
      if a ~= "" then table.insert(sub, "opened " .. a .. " ago") end
      if #sub > 0 then add({ dim("      " .. table.concat(sub, " · ")) }, row) end
    end
  end
  add()
  add({ dim("  " .. M.FOOTER[data.tab] .. "   <Tab> switch") })
  return out
end

-- UI ------------------------------------------------------------------------

--- The open dashboard: { buf, win, tab, home, data, frame, timer, gen } or nil.
M.state = nil
local ns = vim.api.nvim_create_namespace("purr.dashboard")

local function purr() return require("purr") end
local function notify(msg, level) purr().notify(msg, level) end

--- What :Purr would open in `top` and the current branch against the default one, when they have changes:
--- `cb(rows)`, on the main loop. The diffs run in the background: in a monorepo they take a while.
local function here_rows(top, cb)
  local slots, left = {}, 2
  local function done()
    left = left - 1
    if left == 0 then cb(vim.tbl_values(slots)) end
  end
  git.changed_paths_async(top, "HEAD", nil, function(paths)
    if paths and #paths > 0 then slots[1] = { label = "uncommitted changes", files = #paths, words = {} } end
    done()
  end)
  local branch, default = git.current_branch(top), git.default_branch(top)
  if not (branch and default and branch ~= default) then return done() end
  git.run_async({ "merge-base", default, "HEAD" }, top, function(base)
    if not base then return done() end
    git.changed_paths_async(top, vim.trim(base), "HEAD", function(paths)
      if paths and #paths > 0 then
        slots[2] = { label = branch .. " vs " .. default, files = #paths, words = { branch } }
      end
      done()
    end)
  end)
end

--- `store.reviews(home)` with what a row shows. The guide and the unsaved buffers are filled in now; each
--- review's viewed / total files and whether its worktree has edits (a `git status` there, slow in a
--- monorepo) in the background, `on_update()` called on the main loop as each lands. Returns the list and
--- the number of git calls started.
local function review_rows(home, on_update)
  local list, started = store.reviews(home), 0
  for _, e in ipairs(list) do
    local t = e.target
    e.guide = vim.fn.filereadable(store.dir(home, e.key) .. "/guide.json") == 1
    e.risks = { unsaved = store.unsaved(home, e.key) }
    if not e.worktree then e.risks.edited = false end
    if t.base then
      started = started + 1
      git.changed_paths_async(home, t.base, t.head, function(paths)
        if not paths then return on_update() end
        local review = store.read_review(home, e.key) or { viewed = {} }
        local n = 0
        for _, p in ipairs(paths) do
          if review.viewed[p] then n = n + 1 end
        end
        e.total, e.viewed = #paths, n
        on_update()
      end)
    end
    if e.worktree then
      started = started + 1
      git.dirty_async(store.worktree(home, e.key), function(dirty)
        e.risks.edited = dirty
        on_update()
      end)
    end
  end
  return list, started
end

local function geometry()
  local cols, lines = vim.o.columns, vim.o.lines
  local width = math.max(math.min(120, math.floor(cols * 0.8), cols - 2), 1)
  local height = math.max(math.min(math.floor(lines * 0.8), lines - 4), 1)
  return { relative = "editor", width = width, height = height,
    row = math.max(math.floor((lines - height) / 2) - 1, 0), col = math.max(math.floor((cols - width) / 2), 0) }
end

local function valid(st) return st and st.win and vim.api.nvim_win_is_valid(st.win) end

local function stop_timer(st)
  if st and st.timer then
    st.timer:stop()
    if not st.timer:is_closing() then st.timer:close() end
    st.timer = nil
  end
end

--- What a row is, to find it again when the lines around it change.
local function identity(row)
  if not row then return end
  if row.kind == "review" then return "review " .. row.entry.key end
  if row.kind == "pr" then return "pr " .. row.number end
  return "here " .. table.concat(row.words or {}, " ")
end

--- Draw the open dashboard; `first` puts the cursor on the first row. Otherwise the cursor stays on its row
--- as rows land above it, or on the first row while it hasn't moved from there.
function M.render(first)
  local st = M.state
  if not valid(st) then return end
  local width = vim.api.nvim_win_get_width(st.win)
  local cur = vim.api.nvim_win_get_cursor(st.win)[1]
  first = first or cur == st.auto
  local was = identity(st.rows and st.rows[cur])
  st.data.tab = st.tab
  local b = M.build(st.data, { width = width, frame = st.frame })
  st.rows = b.rows
  vim.bo[st.buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.buf, 0, -1, false, b.lines)
  vim.bo[st.buf].modifiable = false
  util.apply_hls(st.buf, ns, b.hls)
  local lnums = vim.tbl_keys(b.rows)
  table.sort(lnums)
  local l
  if not first and was and identity(b.rows[cur]) == was then
    l = cur -- still on its row (a review's second line included)
  elseif not first and was then
    for _, n in ipairs(lnums) do
      if identity(b.rows[n]) == was then l = n; break end
    end
  end
  if not l and (first or not b.rows[cur]) then l = lnums[1] or (first and math.min(cur, #b.lines)) end
  if l then vim.api.nvim_win_set_cursor(st.win, { l, 0 }) end
  st.auto = first and vim.api.nvim_win_get_cursor(st.win)[1] or nil
end

--- Start `gh pr list` for the open dashboard, with a spinner until it answers.
local function fetch_prs(st)
  st.gen = (st.gen or 0) + 1
  local gen = st.gen
  st.data.prs = { loading = true }
  stop_timer(st)
  st.frame = 0
  local timer = vim.uv.new_timer()
  if timer then
    st.timer = timer
    timer:start(100, 100, vim.schedule_wrap(function()
      if M.state ~= st or not st.timer then return end
      st.frame = st.frame + 1
      if st.tab == "prs" and not st.data.help then M.render() end
    end))
  end
  target.pr_list_async(st.home, function(groups, err)
    if M.state ~= st or st.gen ~= gen then return end
    stop_timer(st)
    st.data.prs = groups and { groups = groups } or { err = err }
    M.render()
  end)
end

--- Gather the reviews and "Here" again, and start the PR list (unless `keep_prs`). The git calls run in the
--- background, each redrawing when it lands; `st.pending` counts the ones still out.
function M.refresh(keep_prs)
  local st = M.state
  if not st then return end
  local s = purr().session
  st.lgen = (st.lgen or 0) + 1
  local gen = st.lgen
  local function landed()
    if M.state ~= st or st.lgen ~= gen then return end
    st.pending = st.pending - 1
    M.render()
  end
  local reviews, started = review_rows(st.home, landed)
  st.data.reviews, st.pending = reviews, started + 1
  here_rows(st.home, function(rows)
    if M.state == st and st.lgen == gen then st.data.here = rows end
    landed()
  end)
  st.data.current = s and s.home == st.home and s.target.key or nil
  if not keep_prs then fetch_prs(st) end
  M.render()
end

--- Close the dashboard.
function M.close()
  local st = M.state
  if not st then return end
  M.state = nil
  stop_timer(st)
  pcall(vim.api.nvim_del_augroup_by_id, st.aug)
  if valid(st) then pcall(vim.api.nvim_win_close, st.win, true) end
end

--- Show tab `tab` ("reviews" or "prs").
function M.switch(tab)
  local st = M.state
  if not st then return end
  st.tab = tab or (st.tab == "reviews" and "prs" or "reviews")
  st.data.help = false
  M.render(true)
end

--- The row under the cursor, or nil.
function M.row()
  local st = M.state
  if not valid(st) then return end
  return st.rows[vim.api.nvim_win_get_cursor(st.win)[1]]
end

--- <CR>: close the dashboard and open the row's review, changes or PR.
function M.open_row()
  local st, row = M.state, M.row()
  if not row then return notify("nothing to open on this line") end
  local home = st.home
  M.close()
  if row.kind == "review" then return purr().open(target.words(row.entry.target), home) end
  if row.kind == "pr" then return purr().open({ tostring(row.number) }, home) end
  return purr().open(row.words, home)
end

--- "pr-12 (merged): 1 unsaved buffer will be lost" for the confirms.
local function describe(home, e)
  local warn = store.risk_text(store.risks(home, e.key, e.risks and e.risks.edited))
  local state = e.target.kind == "pr" and e.target.state and e.target.state ~= "open" and (" (" .. e.target.state .. ")")
  return e.key .. (state or "") .. (warn and ": " .. warn or "")
end

--- After removing the reviews `keys`: drop their rows, nothing else changed. The float may be gone (it was
--- on the closed review's tab page): show it again, with the PR list it had.
local function after_remove(st, keys)
  local gone = {}
  for _, k in ipairs(keys) do gone[k] = true end
  if valid(st) then
    st.data.reviews = vim.tbl_filter(function(e) return not gone[e.key] end, st.data.reviews or {})
    if gone[st.data.current] then st.data.current = nil end
    return M.render()
  end
  M.state = nil
  M.open(st.tab, st.data.prs and st.data.prs.groups and st.data.prs)
end

--- dd: remove the review under the cursor, after a confirm.
function M.remove_row()
  local st, row = M.state, M.row()
  if not row or row.kind ~= "review" then return notify("dd removes a review: put the cursor on one under Reviews") end
  local e = row.entry
  local warn = store.risk_text(store.risks(st.home, e.key, e.risks and e.risks.edited))
  local msg = ("Remove the review %s (comments, chats%s)?"):format(e.key, e.worktree and ", worktree" or "")
  if vim.fn.confirm(msg .. (warn and "\n" .. warn or ""), "&Yes\n&No", 2) ~= 1 then return end
  purr().remove(st.home, e.key)
  notify("removed " .. e.key)
  after_remove(st, { e.key })
end

--- D: remove every review of a merged or closed PR, after one confirm that lists them.
function M.remove_done()
  local st = M.state
  if not st then return end
  local done = vim.tbl_filter(function(e)
    return e.target.kind == "pr" and (e.target.state == "merged" or e.target.state == "closed")
  end, st.data.reviews or {})
  if #done == 0 then return notify("no reviews of merged or closed PRs") end
  local lines = { ("Remove %s?"):format(util.plural(#done, "review") .. " of merged or closed PRs") }
  for _, e in ipairs(done) do table.insert(lines, "  " .. describe(st.home, e)) end
  if vim.fn.confirm(table.concat(lines, "\n"), "&Yes\n&No", 2) ~= 1 then return end
  for _, e in ipairs(done) do purr().remove(st.home, e.key) end
  local keys = vim.tbl_map(function(e) return e.key end, done)
  notify("removed " .. table.concat(keys, ", "))
  after_remove(st, keys)
end

--- g?: the keys in place of the tab, or back.
function M.help()
  local st = M.state
  if not st then return end
  st.data.help = not st.data.help
  M.render(true)
end

local function map(buf)
  local function set(lhs, fn) vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = #lhs == 1 or lhs:sub(1, 1) == "<" }) end
  set("R", function() M.switch("reviews") end)
  set("P", function() M.switch("prs") end)
  set("<Tab>", function() M.switch() end)
  set("<CR>", M.open_row)
  set("dd", M.remove_row)
  set("D", M.remove_done)
  set("r", M.refresh)
  set("g?", M.help)
  set("q", M.close)
  set("<Esc>", M.close)
end

--- :Purr home / reviews / prs: open the dashboard on `tab` (default "reviews"), or switch to it when open.
--- `prs`, a PR list already fetched, is shown instead of fetching it again.
function M.open(tab, prs)
  tab = tab or "reviews"
  if valid(M.state) then
    vim.api.nvim_set_current_win(M.state.win)
    return M.switch(tab)
  end
  M.close()
  local s = purr().session
  local home = s and s.home
  if not home then
    local top = git.toplevel(vim.fn.getcwd())
    if not top then return notify("not in a git checkout", vim.log.levels.ERROR) end
    home = store.home(top)
  end
  require("purr.hl").ensure()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "purr-dashboard"
  local cfg = geometry()
  cfg.style, cfg.border, cfg.title, cfg.title_pos = "minimal", "rounded", " purr ", "center"
  local win = vim.api.nvim_open_win(buf, true, cfg)
  vim.wo[win].cursorline, vim.wo[win].wrap = true, false
  local st = { buf = buf, win = win, tab = tab, home = home, data = { tab = tab }, frame = 0 }
  st.aug = vim.api.nvim_create_augroup("purr.dashboard", { clear = true })
  vim.api.nvim_create_autocmd("VimResized", { group = st.aug, callback = function()
    if not valid(st) then return end
    vim.api.nvim_win_set_config(st.win, geometry())
    M.render()
  end })
  vim.api.nvim_create_autocmd("BufWipeout", { group = st.aug, buffer = buf, callback = function()
    if M.state == st then M.close() end
  end })
  map(buf)
  M.state = st
  st.data.prs = prs
  M.refresh(prs ~= nil)
  M.render(true)
  return st
end

return M
