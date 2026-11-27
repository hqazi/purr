-- purr: setup(), session start/close, state and :Purr dispatch.
local git = require("purr.git")
local model = require("purr.model")
local store = require("purr.store")
local target = require("purr.target")

local M = {}

M.defaults = {
  -- Keys in the diff that jump to the real file and run there.
  code_keys = { "gd", "gD", "gI", "gr", "gy", "K" },
  -- Diff buffer keys, by action.
  keys = {
    next_hunk = "]", prev_hunk = "[", next_file = "}", prev_file = "{", viewed = "r",
    toggle = "<CR>", open_file = "gf", overview = "o", refresh = "R", help = "?", close = "q",
    comment = "c", comment_file = "C", next_comment = "]n", prev_comment = "[n", copy = "y", submit = "S",
    order = "O", layout = "s", collapse = "x", collapse_all = "X",
    ask = "a", ask_strong = "A", chat = "<Tab>", cancel = "<C-c>",
  },
  -- Keys on buffers of changed files while a session is active.
  file_keys = {
    next = "<leader>rn", prev = "<leader>rp", viewed = "<leader>rv", overlay = "<leader>rd",
    comment = "<leader>rc", comment_file = "<leader>rC", ask = "<leader>ra", ask_strong = "<leader>rA",
    overview = "<leader>ro", diff = "<leader>rD", panel = "<leader>r<Tab>",
    collapse = "<leader>rh", collapse_all = "<leader>rH",
    next_comment = "]n", prev_comment = "[n",
  },
  -- Width of the file tree window (diff tab) and of the Purr panel (real files).
  tree_width = 32,
  panel_width = 50,
  -- Chats: the cheap model, the stronger one (A, :Purr ask!), the CLI.
  model = "sonnet",
  strong_model = "opus",
  claude = "claude",
}
M.config = vim.deepcopy(M.defaults)

--- The open review: { top, target, files, warnings, args, review, model, from_disk } or nil.
M.session = nil

M.subcommands = { "next", "prev", "viewed", "overlay", "comment", "ask", "overview", "diff", "panel", "close",
  "refresh", "clean", "comments", "submit", "chat", "threads", "collapse" }

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
end

local function notify(msg, level)
  vim.notify("purr: " .. msg, level or vim.log.levels.INFO)
end
M.notify = notify

--- Resolve `words` (a target, §3) in `cwd`, add the exclude entry, write
--- target.json and compute the diff. Returns
--- { top, target, files, sections, warnings, guide, guide_result } or nil and
--- an error. `files` are in review order (guide.order); `sections` is
--- guide.sections over them (nil without guide sections; guide.steps(sections)
--- is the section-hunk reading order); `guide` is nil when absent or invalid,
--- `guide_result` its { errors, warnings }. No UI.
function M.prepare(cwd, words)
  local top, err = git.toplevel(cwd)
  if not top then return nil, "not in a git checkout" end
  local spec, perr = target.parse(words or {})
  if not spec then return nil, perr end
  local ok, xerr = store.ensure_exclude(top)
  if not ok then return nil, xerr end
  local t, warnings = target.resolve(top, spec)
  if not t then return nil, warnings end
  local files, derr = git.diff(top, t.base, t.head)
  if not files then return nil, derr end
  local wok, werr = store.write_target(top, t)
  if not wok then return nil, werr end
  local guide = require("purr.guide")
  local g, gres = guide.load(top, t, files)
  files = guide.order(g, files)
  return { top = top, target = t, files = files, sections = guide.sections(g, files), warnings = warnings,
    guide = g, guide_result = gres }
end

--- Fill in what both views share: review, model (viewed marks), from_disk.
local function load(s)
  local t = s.target
  s.review = store.read_review(s.top, t.key) or { viewed = {}, comments = {}, dismissed = {} }
  s.model = model.build(s.files, { viewed = s.review.viewed })
  s.from_disk = not t.head or git.rev_parse(s.top, "HEAD") == (t.headOid or git.rev_parse(s.top, t.head))
  require("purr.ask").load(s)
end

--- :Purr [target]: resolve (in `cwd`, default the current directory) and start
--- the session: overlay on, the panel on the right, the first file in review
--- order in the current window. `:Purr` with a session open goes back to the
--- current file.
function M.open(words, cwd)
  words = words or {}
  local ov = require("purr.overlay")
  if M.session and #words == 0 and not cwd then
    ov.open_file(ov.current() or ov.order(M.session)[1])
    return M.session
  end
  local s, err = M.prepare(cwd or vim.fn.getcwd(), words)
  if not s then return notify(err, vim.log.levels.ERROR) end
  s.args = words
  for _, w in ipairs(s.warnings) do notify(w, vim.log.levels.WARN) end
  M.report_guide(s.guide_result)
  if #s.files == 0 then return notify(("no changes for %s"):format(s.target.key)) end
  M.close()
  M.session = s
  load(s)
  ov.start(s)
  require("purr.panel").open(s, s.target.kind == "pr" and "overview" or "files")
  if s.sections then ov.open_step(1) else ov.open_file(ov.order(s)[1]) end
  return s
end

--- Say what is wrong with the guide, if anything.
function M.report_guide(res)
  if not res then return end
  local function first(list)
    return list[1] .. (#list > 1 and (" (+%d more; run purr validate)"):format(#list - 1) or "")
  end
  if #res.errors > 0 then
    M.notify("guide.json is invalid, opening without it: " .. first(res.errors), vim.log.levels.ERROR)
  elseif #res.warnings > 0 then
    M.notify("guide.json: " .. first(res.warnings), vim.log.levels.WARN)
  end
end

--- :Purr refresh: re-diff, reload the review, redraw both views.
function M.refresh()
  local s = M.session
  if not s then return M.open({}) end
  local n, err = M.prepare(s.top, s.args)
  if not n then return notify(err, vim.log.levels.ERROR) end
  for k, v in pairs(n) do s[k] = v end
  load(s)
  local dv = require("purr.diffview")
  if dv.state then
    local tab = vim.api.nvim_get_current_tabpage()
    dv.open(s)
    if vim.api.nvim_tabpage_is_valid(tab) then vim.api.nvim_set_current_tabpage(tab) end
  end
  require("purr.overlay").refresh()
  require("purr.panel").render()
end

--- After review.json changed (in either view): redraw everything from `review`.
function M.review_changed(review)
  local s = M.session
  if not s then return end
  s.review = review
  s.model = model.build(s.files, { viewed = review.viewed })
  local dv = require("purr.diffview")
  if dv.state and dv.state.session == s then
    dv.state.review = review
    dv.sync_viewed()
    require("purr.comments").render(dv.state)
  end
  require("purr.overlay").refresh()
  require("purr.panel").render()
end

--- Toggle file `i` (index into session.files) viewed. Returns true when it is now viewed.
function M.set_viewed(i)
  local s = M.session
  local review = store.read_review(s.top, s.target.key) or s.review
  local e = s.model.files[i]
  local mark = e.viewed ~= "viewed"
  review.viewed[e.file.path] = mark and e.hash or nil
  local ok, err = store.write_review(s.top, s.target.key, review)
  if not ok then notify(err, vim.log.levels.ERROR) end
  M.review_changed(review)
  return mark
end

--- :Purr close: end the session (overlays, file keys, panel, diff tab).
function M.close()
  require("purr.ask").stop()
  require("purr.overlay").stop()
  require("purr.panel").close()
  require("purr.diffview").close()
  M.session = nil
end

function M.clean()
  local top, key
  if M.session then
    top, key = M.session.top, M.session.target.key
  else
    top = git.toplevel(vim.fn.getcwd())
    if not top then return notify("not in a git checkout", vim.log.levels.ERROR) end
    key = target.key(top, { kind = "auto" })
    if not key then return notify("no target here", vim.log.levels.ERROR) end
  end
  local d = store.dir(top, key)
  if vim.fn.isdirectory(d) == 0 then return notify("nothing at " .. d) end
  if vim.fn.confirm("Delete " .. d .. "?", "&Yes\n&No", 2) ~= 1 then return end
  store.clean(top, key)
  notify("removed " .. d)
end

--- :Purr comments: the open comments in the quickfix list.
function M.comments()
  local top, key
  if M.session then
    top, key = M.session.top, M.session.target.key
  else
    top = git.toplevel(vim.fn.getcwd())
    if not top then return notify("not in a git checkout", vim.log.levels.ERROR) end
    key = target.key(top, { kind = "auto" })
  end
  local review = key and store.read_review(top, key)
  if not review then return notify("no review here", vim.log.levels.ERROR) end
  local items = require("purr.comments").quickfix(top, review)
  if #items == 0 then return notify("no open comments") end
  vim.cmd("copen")
end

local needs_session = { next = true, prev = true, viewed = true, overlay = true, comment = true, diff = true,
  panel = true, overview = true, ask = true, chat = true, threads = true, collapse = true }

--- :Purr dispatch on its words; `o` = the user command's opts (range, bang).
function M.command(words, o)
  o = o or {}
  local sub = words[1]
  -- `:Purr comment!` means `:Purr! comment`
  if sub and #sub > 1 and sub:sub(-1) == "!" and vim.tbl_contains(M.subcommands, sub:sub(1, -2)) then
    sub = sub:sub(1, -2)
    words = vim.list_extend({ sub }, words, 2)
    o = vim.tbl_extend("force", o, { bang = true })
  end
  if needs_session[sub] and not M.session then return notify("no review open: :Purr [target]", vim.log.levels.WARN) end
  local ov = require("purr.overlay")
  local dv = require("purr.diffview")
  local in_tab = dv.state and vim.api.nvim_get_current_tabpage() == dv.state.tab
  if sub == "refresh" then
    return M.refresh()
  elseif sub == "close" then
    return M.close()
  elseif sub == "clean" then
    return M.clean()
  elseif sub == "comments" then
    return M.comments()
  elseif sub == "submit" then
    return require("purr.submit").open()
  elseif sub == "next" or sub == "prev" then
    return ov.step(sub == "next" and 1 or -1)
  elseif sub == "viewed" then
    return ov.viewed()
  elseif sub == "overlay" then
    return ov.toggle()
  elseif sub == "diff" then
    return ov.diff()
  elseif sub == "panel" then
    return require("purr.panel").toggle(words[2])
  elseif sub == "overview" then
    if in_tab then return require("purr.overview").show(dv.state) end
    return require("purr.panel").show("overview")
  elseif sub == "comment" then
    local ranged = (o.range or 0) > 0
    if in_tab then
      local cm = require("purr.comments")
      if o.bang then return cm.comment_file() end
      return ranged and cm.comment(o.line1, o.line2) or cm.comment()
    end
    if o.bang then return ov.comment(nil, nil, true) end
    return ranged and ov.comment(o.line1, o.line2) or ov.comment()
  elseif sub == "ask" then
    return require("purr.ask").ask(o, table.concat(words, " ", 2))
  elseif sub == "chat" then
    return require("purr.ask").toggle()
  elseif sub == "threads" then
    return require("purr.ask").list()
  elseif sub == "collapse" then
    if in_tab then return require("purr.comments").collapse_here(o.bang) end
    return ov.collapse(o.bang)
  elseif vim.tbl_contains(M.subcommands, sub) then
    return notify(":Purr " .. sub .. " is not built yet", vim.log.levels.WARN)
  end
  return M.open(words)
end

--- Completion: subcommands, --base, local branches; panel views after `panel`.
function M.complete(lead, line)
  if line and line:match("Purr!?%s+panel%s+%S*$") then
    return vim.tbl_filter(function(i) return i:find(lead, 1, true) == 1 end, { "files", "overview", "chat" })
  end
  local items = vim.list_extend({ "--base" }, M.subcommands)
  local out = git.run({ "for-each-ref", "--format=%(refname:short)", "refs/heads" }, vim.fn.getcwd())
  for b in (out or ""):gmatch("[^\n]+") do table.insert(items, b) end
  return vim.tbl_filter(function(i) return i:find(lead, 1, true) == 1 end, items)
end

return M
