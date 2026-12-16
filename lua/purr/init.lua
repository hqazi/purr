-- purr: setup(), session start/close, state and :Purr dispatch.
local git = require("purr.git")
local model = require("purr.model")
local store = require("purr.store")
local target = require("purr.target")

local M = {}

M.defaults = {
  -- How the diff is drawn: "inline" (added lines tinted, removed lines as
  -- virtual lines) or "side_by_side" (the base version in a window on the
  -- left). :Purr layout switches during a session.
  layout = "inline",
  -- The start of most file_keys. One setting to move them all, e.g. "," or "<leader>r".
  prefix = "<localleader>",
  -- Keys on buffers of changed files while a session is active (buffer-local:
  -- they shadow your own mappings there until :Purr close). A bare key
  -- ("v") is put after `prefix`; one that starts with `<`, `]` or `[`, or is
  -- longer than one key, is used as it is. "" turns one off. See M.resolve_keys.
  file_keys = {
    next_hunk = "]]", prev_hunk = "[[", next_comment = "]n", prev_comment = "[n",
    viewed = "v", overlay = "d", layout = "s", comment = "c", comment_file = "C",
    ask = "a", ask_strong = "A", overview = "o", panel = "<Tab>", collapse = "h", collapse_all = "H",
    help = "g?",
  },
  -- Keys in the chat.
  keys = { cancel = "<C-c>", history = "H" },
  -- Review a PR or branch that isn't checked out in a worktree of its own
  -- (.purr/<key>/wt), in a tab page of its own. false: read-only buffers.
  worktree = true,
  -- Width of the Purr panel.
  panel_width = 70,
  -- Chats: the cheap model, the stronger one (<localleader>A, :Purr ask!), the CLI.
  model = "sonnet",
  strong_model = "opus",
  claude = "claude",
  -- :Purr guide: the model that writes the guide (any name `claude --model` takes).
  guide_model = "opus",
  -- A PR opened without a guide: "ask" offers to write one, "auto" starts :Purr guide, false does nothing.
  guide = "ask",
  -- A PR's review threads and conversation on GitHub, fetched with gh when it opens and on :Purr refresh.
  github = true,
}
M.config = vim.deepcopy(M.defaults)

--- The open review: { top, home, target, files, warnings, args, review, model, from_disk } or nil.
M.session = nil

--- The keys of `config.file_keys` as mapped (pure): bare ones after `config.prefix`, "" for one that is
--- off. A value is a full key when it starts with `<`, `]` or `[` or is longer than one key, so
--- "<localleader>v", "]]" and "gd" are used as written. The exception is a value equal to the action's
--- default (the panel's "<Tab>"): that one stays after the prefix, so a bare <Tab> is never mapped.
function M.resolve_keys(config)
  local prefix = config.prefix or ""
  local out = {}
  for action, key in pairs(config.file_keys or {}) do
    if not key or key == "" then
      out[action] = ""
    else
      local full = key:match("^[<%[%]]") or vim.fn.strchars(key) > 1
      if key == M.defaults.file_keys[action] and key:match("^<") then full = false end
      out[action] = full and key or prefix .. key
    end
  end
  return out
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
end

local function notify(msg, level)
  vim.notify("purr: " .. msg, level or vim.log.levels.INFO)
end
M.notify = notify

--- The first, local step of `prepare`: the checkout that holds `.purr/` and
--- the parsed spec, or nil and an error.
local function parse_target(cwd, words)
  local here = git.toplevel(cwd)
  if not here then return nil, "not in a git checkout" end
  local home, wkey = store.home(here)
  -- `:Purr` in a review's worktree reopens that review
  if wkey and #(words or {}) == 0 then
    local saved = store.read_target(home, wkey)
    if saved then words = target.words(saved) end
  end
  local spec, perr = target.parse(words or {})
  if not spec then return nil, perr end
  local ok, xerr = store.ensure_exclude(home)
  if not ok then return nil, xerr end
  return home, spec
end

--- The last step of `prepare`, once target `t` is resolved: the worktree, the diff, target.json and the guide.
local function finish_prepare(home, t, warnings)
  local top = home
  if M.config.worktree and target.needs_worktree(home, t) then
    top = store.worktree(home, t.key)
    local wok, werr = git.worktree(home, top, t.headOid)
    if not wok then return nil, werr end
    if werr then table.insert(warnings, werr) end
    t.worktree = top
  end
  local files, derr = git.diff(top, t.base, t.head)
  if not files then return nil, derr end
  local wok, werr = store.write_target(home, t)
  if not wok then return nil, werr end
  local guide = require("purr.guide")
  local g, gres = guide.load(home, t, files)
  files = guide.order(g, files)
  return { top = top, home = home, target = t, files = files, sections = guide.sections(g, files), warnings = warnings,
    guide = g, guide_result = gres }
end

--- Resolve `words` (a target, §3) in `cwd`, add the exclude entry, write
--- target.json and compute the diff. Returns
--- { top, home, target, files, sections, warnings, guide, guide_result } or nil and
--- an error. `top` is where the code is, `home` the checkout that holds
--- `.purr/` (the same unless the review has a worktree). `files` are in review order (guide.order); `sections` is
--- guide.sections over them (nil without guide sections; guide.steps(sections)
--- is the section-hunk reading order); `guide` is nil when absent or invalid,
--- `guide_result` its { errors, warnings }. No UI.
function M.prepare(cwd, words)
  local home, spec = parse_target(cwd, words)
  if not home then return nil, spec end
  local t, warnings = target.resolve(home, spec)
  if not t then return nil, warnings end
  return finish_prepare(home, t, warnings)
end

--- `prepare` with the network part of a PR (`gh pr view`, a fetch) in the
--- background: `cb(s)` or `cb(nil, err)`. For a PR it returns the PR's number
--- and calls `cb` later, on the main loop; for anything else `cb` has been called when it returns.
function M.prepare_async(cwd, words, cb)
  local home, spec = parse_target(cwd, words)
  if not home then return cb(nil, spec) end
  if spec.kind ~= "pr" then
    local t, warnings = target.resolve(home, spec)
    if not t then return cb(nil, warnings) end
    return cb(finish_prepare(home, t, warnings))
  end
  target.fetch_pr(home, spec, function(pr, err)
    if not pr then return cb(nil, err) end
    local t, warnings = target.resolve_pr(home, pr)
    if not t then return cb(nil, warnings) end
    cb(finish_prepare(home, t, warnings))
  end)
  return spec.number
end

--- Fill in the review, the viewed marks (model), from_disk and the chats.
local function load(s)
  local t = s.target
  s.review = store.read_review(s.home, t.key) or { viewed = {}, comments = {}, dismissed = {} }
  s.model = model.build(s.files, s.review.viewed)
  s.from_disk = not t.head or git.rev_parse(s.top, "HEAD") == (t.headOid or git.rev_parse(s.top, t.head))
  -- the last copy of the PR's GitHub threads, until a fetch brings new ones
  s.github = t.kind == "pr" and M.config.github and require("purr.github").read(s.home, t.key) or nil
  require("purr.ask").load(s)
end

--- Fetch the open PR's GitHub threads in the background and redraw when they land.
function M.fetch_github()
  local s = M.session
  if not (s and s.target.kind == "pr" and M.config.github) then return end
  require("purr.github").fetch(s.top, s.home, s.target, function(gh, err)
    if M.session ~= s then return end
    if not gh then return M.notify("GitHub threads: " .. err, vim.log.levels.WARN) end
    s.github = gh
    require("purr.overlay").refresh()
    require("purr.panel").render()
  end)
end

--- The PR `:Purr` is fetching in the background, if any.
local fetching

--- Start session `s` from `prepare` (or report `err`): the UI, the watcher, the GitHub threads.
local function start(s, err, words)
  local ov = require("purr.overlay")
  if not s then return notify(err, vim.log.levels.ERROR) end
  s.args = words
  for _, w in ipairs(s.warnings) do notify(w, vim.log.levels.WARN) end
  M.report_guide(s.guide_result)
  if #s.files == 0 then return notify(("no changes for %s"):format(s.target.key)) end
  M.close()
  M.session = s
  if s.top ~= s.home then
    -- a worktree review gets a tab page whose directory is the worktree, so
    -- pickers, :grep and the LSP see the reviewed code
    vim.cmd("tabnew")
    vim.cmd("tcd " .. vim.fn.fnameescape(s.top))
    s.tab = vim.api.nvim_get_current_tabpage()
  end
  load(s)
  M.watch(s)
  ov.start(s)
  require("purr.panel").open(s, "files")
  if s.sections then ov.open_step(1) else ov.open_file(1) end
  if s.target.kind == "pr" then require("purr.overview").show() end
  M.fetch_github()
  M.offer_guide(s)
  return s
end

--- :Purr [target]: resolve (in `cwd`, default the current directory) and start
--- the session: overlay on, the panel on the right, the first file in review
--- order in the current window; for a PR, the overview in its tab on top. `:Purr` with a session open goes back to the
--- current file. A PR's `gh pr view` and fetch run in the background: then it
--- returns at once and the session starts when they are done.
function M.open(words, cwd)
  words = words or {}
  local ov = require("purr.overlay")
  if M.session and #words == 0 and not cwd then
    local tab = M.session.tab
    if tab and vim.api.nvim_tabpage_is_valid(tab) then vim.api.nvim_set_current_tabpage(tab) end
    ov.open_file(ov.current() or 1)
    return M.session
  end
  local spec = fetching and target.parse(words)
  if spec and spec.kind == "pr" then
    return M.notify(("already fetching PR #%d…"):format(fetching), vim.log.levels.WARN)
  end
  local before, async, result = M.session, false, nil
  local number = M.prepare_async(cwd or vim.fn.getcwd(), words, function(s, err)
    if async then
      fetching = nil
      -- another session opened while this one was fetching: it wins
      if M.session and M.session ~= before then return end
    end
    result = start(s, err, words)
  end)
  if number then
    async, fetching = true, number
    M.notify(("fetching PR #%d…"):format(number))
  end
  return result
end

--- The PRs whose guide was already offered this Neovim session, by key.
local offered = {}

--- A PR opened without a guide: per `config.guide`, offer once to write one ("ask") or write it ("auto").
function M.offer_guide(s)
  local mode = M.config.guide
  if not mode or s.target.kind ~= "pr" or offered[s.target.key] then return end
  local gen = require("purr.guidegen")
  if vim.fn.filereadable(gen.path(s)) == 1 then return end
  offered[s.target.key] = true
  vim.schedule(function()
    if M.session ~= s then return end
    if mode == "auto" then return gen.start() end
    -- one item per model, the configured one first
    local items, models = {}, { M.config.guide_model }
    for _, m in ipairs(gen.MODELS) do
      if m ~= M.config.guide_model then table.insert(models, m) end
    end
    for _, m in ipairs(models) do table.insert(items, "Write a guide with " .. m) end
    table.insert(items, "Not now")
    vim.ui.select(items, { prompt = "purr: no guide for this PR" }, function(choice, i)
      if choice and models[i] and M.session == s then gen.start(models[i]) end
    end)
  end)
end

--- :Purr prs: pick one of your open PRs, or one that waits for your review, and open it.
function M.prs()
  local top = git.toplevel(vim.fn.getcwd())
  if not top then return notify("not in a git checkout", vim.log.levels.ERROR) end
  local home = store.home(top)
  target.pr_list_async(top, function(groups, err)
    if not groups then return notify(err, vim.log.levels.ERROR) end
    local open = {}
    for _, e in ipairs(store.reviews(home)) do
      if e.target.kind == "pr" then open[e.target.number] = e.open end
    end
    local rows = target.pr_rows(groups, { open = open })
    if #rows == 0 then return notify("no open PRs for you here") end
    vim.ui.select(rows, { prompt = "purr PRs (review requested first)", format_item = function(r) return r.text end },
      function(row)
        if row then M.open({ tostring(row.number) }) end
      end)
  end)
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

--- :Purr refresh: re-diff, reload the review, redraw.
function M.refresh()
  local s = M.session
  if not s then return M.open({}) end
  local n, err = M.prepare(s.top, s.args)
  if not n then return notify(err, vim.log.levels.ERROR) end
  for k, v in pairs(n) do s[k] = v end
  load(s)
  -- what is on disk now is seen: the watcher only reacts to what comes after
  for name in pairs(s.seen or {}) do s.seen[name] = store.read_text(store.dir(s.home, s.target.key) .. "/" .. name) end
  local ov = require("purr.overlay")
  ov.refresh()
  ov.sync_split(ov.code_win())
  require("purr.panel").render()
end

--- The files in `.purr/<key>/` an agent writes through the CLI (`purr guide`, `purr resolve`, `purr reply`).
M.WATCHED = { "guide.json", "review.json" }

local watcher

local function unwatch()
  if watcher then
    watcher:stop()
    if not watcher:is_closing() then watcher:close() end
    watcher = nil
  end
end

--- Watch session `s`'s `.purr/<key>/` so a guide or a reply an agent writes shows up without :Purr refresh.
--- Changes to a file come in bursts (the temporary file, the rename): one check after they settle.
function M.watch(s)
  unwatch()
  local dir = store.dir(s.home, s.target.key)
  vim.fn.mkdir(dir, "p")
  s.seen = {}
  for _, name in ipairs(M.WATCHED) do s.seen[name] = store.read_text(dir .. "/" .. name) end
  local w = vim.uv.new_fs_event()
  if not w then return end
  local pending = false
  local ok = pcall(w.start, w, dir, {}, function(err, name)
    if err or pending or not vim.tbl_contains(M.WATCHED, name) then return end
    pending = true
    vim.defer_fn(function()
      pending = false
      M.on_disk(s)
    end, 150)
  end)
  if ok then watcher = w else w:close() end
end

--- A watched file of session `s` may have changed: when one differs from what the session last saw and from
--- what this Neovim wrote, it came from outside; refresh and say so.
function M.on_disk(s)
  if M.session ~= s or not s.seen then return end
  local dir, changed = store.dir(s.home, s.target.key), {}
  for _, name in ipairs(M.WATCHED) do
    local path = dir .. "/" .. name
    local text = store.read_text(path)
    if text ~= s.seen[name] then
      s.seen[name] = text
      if text ~= store.written[path] then table.insert(changed, name) end
    end
  end
  if #changed == 0 then return end
  M.refresh()
  local what = vim.tbl_map(function(n) return n == "guide.json" and "the guide" or "the comments" end, changed)
  M.notify(table.concat(what, " and ") .. " changed outside Neovim: review refreshed")
  if vim.tbl_contains(changed, "guide.json") then M.report_guide(s.guide_result) end
end

--- After review.json changed: redraw everything from `review`.
function M.review_changed(review)
  local s = M.session
  if not s then return end
  s.review = review
  s.model = model.build(s.files, review.viewed)
  require("purr.overlay").refresh()
  require("purr.panel").render()
end

--- Toggle file `i` (index into session.files) viewed. Returns true when it is now viewed.
function M.set_viewed(i)
  local s = M.session
  local review = store.read_review(s.home, s.target.key) or s.review
  local e = s.model.files[i]
  local mark = e.viewed ~= "viewed"
  review.viewed[e.file.path] = mark and e.hash or nil
  local ok, err = store.write_review(s.home, s.target.key, review)
  if not ok then notify(err, vim.log.levels.ERROR) end
  M.review_changed(review)
  return mark
end

--- :Purr close: end the session (overlays, file keys, side-by-side window,
--- panel, and a worktree review's tab page).
function M.close()
  local tab = M.session and M.session.tab
  require("purr.ask").stop()
  require("purr.guidegen").close()
  require("purr.overlay").stop()
  require("purr.panel").close()
  unwatch()
  M.session = nil
  if tab and vim.api.nvim_tabpage_is_valid(tab) then
    if #vim.api.nvim_list_tabpages() == 1 then vim.cmd("tabnew") end
    vim.cmd("tabclose " .. vim.api.nvim_tabpage_get_number(tab))
  end
end

--- The review `:Purr clean` / `:Purr comments` act on: the open one, else the
--- worktree's own review, else what `:Purr` would open here. Returns home,
--- key, top (where the code is), or nil and an error.
local function here()
  local s = M.session
  if s then return s.home, s.target.key, s.top end
  local top = git.toplevel(vim.fn.getcwd())
  if not top then return nil, "not in a git checkout" end
  local home, key = store.home(top)
  if not key then
    local kerr
    key, kerr = target.key(home, { kind = "auto" })
    if not key then return nil, kerr or "no target here" end
  end
  return home, key, top
end

function M.clean()
  local home, key = here()
  if not home then return notify(key, vim.log.levels.ERROR) end
  local d = store.dir(home, key)
  if vim.fn.isdirectory(d) == 0 then return notify("nothing at " .. d) end
  local warn = store.risk_text(store.risks(home, key))
  local msg = "Delete " .. d .. "?" .. (warn and "\n" .. warn or "")
  if vim.fn.confirm(msg, "&Yes\n&No", 2) ~= 1 then return end
  M.remove(home, key)
  notify("removed " .. d)
end

--- Remove review `key` of `home`: its worktree (with the buffers of its files)
--- and its `.purr/<key>/`. Closes it first when it is the open one. Unsaved
--- buffers and uncommitted edits go too: callers confirm first, with
--- `store.risk_text(store.risks(home, key))` in the message.
function M.remove(home, key)
  local s = M.session
  if s and s.home == home and s.target.key == key then M.close() end
  local wt = store.worktree(home, key) .. "/"
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b):sub(1, #wt) == wt then pcall(vim.api.nvim_buf_delete, b, { force = true }) end
  end
  return store.clean(home, key)
end

--- :Purr reviews: pick a review in `.purr/` and open it; `:Purr reviews!` (`remove`) removes the one you pick
--- instead, after a confirm.
function M.reviews(remove)
  local home
  if M.session then
    home = M.session.home
  else
    local top = git.toplevel(vim.fn.getcwd())
    if not top then return notify("not in a git checkout", vim.log.levels.ERROR) end
    home = store.home(top)
  end
  local list = store.reviews(home)
  if #list == 0 then return notify("no reviews in " .. store.root(home)) end
  vim.ui.select(list, { prompt = remove and "purr reviews: remove" or "purr reviews", format_item = store.label },
    function(e)
      if not e then return end
      if not remove then return M.open(target.words(e.target), home) end
      local warn = store.risk_text(store.risks(home, e.key))
      local msg = ("Remove the review %s (comments, chats%s)?"):format(e.key, e.worktree and ", worktree" or "")
      if vim.fn.confirm(msg .. (warn and "\n" .. warn or ""), "&Yes\n&No", 2) ~= 1 then return end
      M.remove(home, e.key)
      M.notify("removed " .. e.key)
    end)
end

--- :Purr comments: the open comments in the quickfix list.
function M.comments()
  local home, key, top = here()
  if not home then return notify(key, vim.log.levels.ERROR) end
  local review = store.read_review(home, key)
  if not review then return notify("no review here", vim.log.levels.ERROR) end
  local items = require("purr.comments").quickfix(top, review)
  if #items == 0 then return notify("no open comments") end
  vim.cmd("copen")
end

local function ov() return require("purr.overlay") end

--- The :Purr subcommands: `run(words, o)` gets the command's words (the subcommand first) and the user
--- command's opts; `session`: it needs an open review.
M.commands = {
  next = { session = true, desc = "next change in review order", run = function() return ov().step_hunk(1) end },
  prev = { session = true, desc = "previous change in review order", run = function() return ov().step_hunk(-1) end },
  viewed = { session = true, desc = "toggle viewed, open the next unviewed", run = function() return ov().viewed() end },
  overlay = { session = true, desc = "show / hide the diff", run = function() return ov().toggle() end },
  layout = { session = true, desc = "inline or side by side",
    run = function(words) return ov().set_layout(words[2]) end },
  comment = { session = true, desc = "comment on the line, range or file", run = function(_, o)
    local ranged = (o.range or 0) > 0
    if o.bang then return ov().comment(nil, nil, true) end
    return ranged and ov().comment(o.line1, o.line2) or ov().comment()
  end },
  ask = { session = true, desc = "ask Claude about the line or range",
    run = function(words, o) return require("purr.ask").ask(o, table.concat(words, " ", 2)) end },
  overview = { session = true, desc = "the overview, or back to the review",
    run = function() return require("purr.overview").toggle() end },
  panel = { session = true, desc = "show a panel view, or show / hide the panel",
    run = function(words) return require("purr.panel").toggle(words[2]) end },
  chat = { session = true, desc = "show / hide the chat", run = function() return require("purr.ask").toggle() end },
  threads = { session = true, desc = "the chats in the quickfix list", run = function() return require("purr.ask").list() end },
  collapse = { session = true, desc = "fold the box under the cursor, or all",
    run = function(_, o) return ov().collapse(o.bang) end },
  guide = { session = true, desc = "write the guide with Claude",
    run = function(words) return require("purr.guidegen").start(words[2]) end },
  close = { desc = "end the session", run = function() return M.close() end },
  refresh = { desc = "re-diff and reload", run = function()
    M.refresh()
    return M.fetch_github()
  end },
  clean = { desc = "delete this review's .purr/<key>/", run = function() return M.clean() end },
  comments = { desc = "the open comments in the quickfix list", run = function() return M.comments() end },
  reviews = { desc = "pick a review in .purr/ (! removes it)", run = function(_, o) return M.reviews(o.bang) end },
  prs = { desc = "pick a PR", run = function() return M.prs() end },
  submit = { desc = "post the review to GitHub", run = function() return require("purr.submit").open() end },
}

--- The subcommands' names, sorted.
M.subcommands = vim.tbl_keys(M.commands)
table.sort(M.subcommands)

--- :Purr dispatch on its words; `o` = the user command's opts (range, bang). An unknown first word is a target.
function M.command(words, o)
  o = o or {}
  local sub = words[1]
  -- `:Purr comment!` means `:Purr! comment`
  if sub and #sub > 1 and sub:sub(-1) == "!" and M.commands[sub:sub(1, -2)] then
    sub = sub:sub(1, -2)
    words = vim.list_extend({ sub }, words, 2)
    o = vim.tbl_extend("force", o, { bang = true })
  end
  local c = sub and M.commands[sub]
  if not c then return M.open(words) end
  if c.session and not M.session then return notify("no review open: :Purr [target]", vim.log.levels.WARN) end
  return c.run(words, o)
end

--- Completion: subcommands, --base, local branches; panel views after
--- `panel`, layouts after `layout`, models after `guide`.
function M.complete(lead, line)
  local function starting(items) return vim.tbl_filter(function(i) return i:find(lead, 1, true) == 1 end, items) end
  if line and line:match("Purr!?%s+panel%s+%S*$") then return starting(require("purr.panel").views) end
  if line and line:match("Purr!?%s+layout%s+%S*$") then return starting(require("purr.overlay").layouts) end
  if line and line:match("Purr!?%s+guide%s+%S*$") then return starting(require("purr.guidegen").MODELS) end
  local items = vim.list_extend({ "--base" }, M.subcommands)
  local out = git.run({ "for-each-ref", "--format=%(refname:short)", "refs/heads" }, vim.fn.getcwd())
  for b in (out or ""):gmatch("[^\n]+") do table.insert(items, b) end
  return vim.tbl_filter(function(i) return i:find(lead, 1, true) == 1 end, items)
end

return M
