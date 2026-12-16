-- Targets: parse `:Purr [target] [--base ref]` (pure), then resolve base and head with git (and `gh pr view` for PRs).
local git = require("purr.git")
local store = require("purr.store")

local M = {}

--- Parse target words into a spec:
---   { kind = "auto" | "branch" | "pr", branch?, number?, repo?, base? }
--- "auto" is the no-argument target (changes, or the current branch when the
--- tree is clean). Returns nil and an error for bad input.
function M.parse(words)
  if type(words) == "string" then words = vim.split(vim.trim(words), "%s+", { trimempty = true }) end
  local spec, rest, i = {}, {}, 1
  while i <= #words do
    local w = words[i]
    local eq = w:match("^%-%-base=(.+)$")
    if eq then
      spec.base = eq
    elseif w == "--base" then
      spec.base = words[i + 1]
      if not spec.base then return nil, "--base needs a ref" end
      i = i + 1
    elseif w:sub(1, 2) == "--" then
      return nil, "unknown option " .. w
    else
      table.insert(rest, w)
    end
    i = i + 1
  end
  if #rest > 1 then return nil, "one target at a time: " .. table.concat(rest, " ") end
  local t = rest[1]
  if not t then
    spec.kind = "auto"
    return spec
  end
  local n = t:match("^#?(%d+)$")
  local repo
  if not n then repo, n = t:match("^([%w._-]+/[%w._-]+)#(%d+)$") end
  if not n then repo, n = t:match("^https?://[^/]+/([%w._-]+/[%w._-]+)/pull/(%d+)") end
  if n then
    if spec.base then return nil, "--base does not apply to a PR (its base is the PR's)" end
    spec.kind, spec.number, spec.repo = "pr", tonumber(n), repo
    return spec
  end
  spec.kind, spec.branch = "branch", t
  return spec
end

--- The `.purr/` key for a parsed spec, with as little work as possible (no gh,
--- no fetch). `top` is the checkout's top level.
function M.key(top, spec)
  if spec.kind == "pr" then return store.key({ kind = "pr", number = spec.number }) end
  if spec.kind == "branch" then return store.key({ kind = "branch", branch = spec.branch }) end
  if not spec.base and git.dirty(top) then return "changes" end
  local b = git.current_branch(top)
  if not b then return spec.base and "changes" or nil, "detached HEAD and no changes: name a branch or a PR" end
  return store.key({ kind = "branch", branch = b })
end

local GH_MISSING = "gh is needed for PR targets: "

--- Decode a finished `gh` run: the JSON value, or nil and "gh <what>: <stderr>".
local function gh_decode(res, what)
  if res.code ~= 0 then return nil, "gh " .. what .. ": " .. vim.trim(res.stderr or "") end
  local dok, out = pcall(vim.json.decode, res.stdout)
  if not dok or type(out) ~= "table" then return nil, "gh " .. what .. ": unreadable output" end
  return out
end

--- Run `gh <args>` in `top` and decode its JSON: the value, or nil and an error
--- ("gh is needed …" when it can't run, else "gh <what>: <stderr>").
local function gh_json(top, args, what)
  local ok, res = pcall(function() return vim.system(vim.list_extend({ "gh" }, args), { cwd = top, text = true }):wait() end)
  if not ok then return nil, GH_MISSING .. tostring(res) end
  return gh_decode(res, what)
end

--- `gh_json` in the background: `cb(value)` or `cb(nil, err)`, on the main loop.
local function gh_json_async(top, args, what, cb)
  local ok, err = pcall(vim.system, vim.list_extend({ "gh" }, args), { cwd = top, text = true }, function(res)
    vim.schedule(function() cb(gh_decode(res, what)) end)
  end)
  if not ok then vim.schedule(function() cb(nil, GH_MISSING .. tostring(err)) end) end
end

local function pr_view_args(spec)
  local args = { "pr", "view", tostring(spec.number), "--json",
    "number,title,body,url,author,baseRefName,headRefName,headRefOid,state" }
  if spec.repo then vim.list_extend(args, { "--repo", spec.repo }) end
  return args
end

local PR_FIELDS = "number,title,author,headRefName,isDraft,updatedAt,reviewDecision"

--- The `pr list` groups: the ones that wait for your review first, then your own.
local PR_GROUPS = { { "review requested", "--search", "review-requested:@me" }, { "yours", "--author", "@me" } }

local function pr_list_args(g)
  return vim.list_extend({ "pr", "list", "--json", PR_FIELDS }, { unpack(g, 2) })
end

--- The open PRs to pick from, in `top`'s repository: { { label, prs }, … } with
--- the ones that wait for your review first, then your own. Or nil and an error.
function M.pr_list(top)
  local groups = {}
  for _, g in ipairs(PR_GROUPS) do
    local prs, err = gh_json(top, pr_list_args(g), "pr list")
    if not prs then return nil, err end
    table.insert(groups, { label = g[1], prs = prs })
  end
  return groups
end

--- `pr_list` without blocking: both `gh pr list` calls run at once, and
--- `cb(groups)` or `cb(nil, err)` is called once, on the main loop, when both are done.
function M.pr_list_async(top, cb)
  local groups, errs, left = {}, {}, #PR_GROUPS
  for i, g in ipairs(PR_GROUPS) do
    gh_json_async(top, pr_list_args(g), "pr list", function(prs, err)
      groups[i], errs[i] = prs and { label = g[1], prs = prs }, err
      left = left - 1
      if left > 0 then return end
      for j = 1, #PR_GROUPS do
        if errs[j] then return cb(nil, errs[j]) end
      end
      cb(groups)
    end)
  end
end

--- Days since 1970-01-01 of a civil date (no time zones involved).
local function days(y, m, d)
  y = m <= 2 and y - 1 or y
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
  return era * 146097 + yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy - 719468
end

--- "2d" for an ISO 8601 UTC time `iso` seen at epoch second `now` (pure).
function M.age(iso, now)
  local y, mo, d, h, mi, sec = tostring(iso or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then return "" end
  local t = days(tonumber(y), tonumber(mo), tonumber(d)) * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(sec)
  local secs = math.max(0, now - t)
  if secs < 3600 then return math.max(1, math.floor(secs / 60)) .. "m" end
  if secs < 86400 then return math.floor(secs / 3600) .. "h" end
  if secs < 86400 * 60 then return math.floor(secs / 86400) .. "d" end
  return math.floor(secs / (86400 * 30)) .. "mo"
end

--- Picker rows for `groups` (from `pr_list`), pure: { { number, text }, … } in
--- group order, a PR in two groups once. `opts.now` is the epoch second (default now)
--- and `opts.open` maps a PR number to its open comments in `.purr/`.
function M.pr_rows(groups, opts)
  opts = opts or {}
  local now = opts.now or os.time()
  local rows, seen = {}, {}
  for _, g in ipairs(groups) do
    for _, pr in ipairs(g.prs) do
      if pr.number and not seen[pr.number] then
        seen[pr.number] = true
        local author = type(pr.author) == "table" and pr.author.login or pr.author
        local parts = { author, M.age(pr.updatedAt, now) }
        if pr.isDraft then table.insert(parts, 2, "draft") end
        local open = opts.open and opts.open[pr.number]
        if open then table.insert(parts, ("%d open comment%s"):format(open, open == 1 and "" or "s")) end
        parts = vim.tbl_filter(function(p) return p and p ~= "" end, parts)
        table.insert(rows, { number = pr.number,
          text = ("#%d  %s  · %s"):format(pr.number, pr.title or "", table.concat(parts, " · ")) })
      end
    end
  end
  return rows
end

local function merge_base(top, base_ref, head)
  if not git.rev_parse(top, base_ref) then return nil, "unknown base " .. base_ref end
  return git.merge_base(top, base_ref, head)
end

--- The `git fetch` arguments that bring PR `pr`'s base and head (from `gh pr
--- view`) into `top`, for the ones that are not here yet.
local function pr_fetches(top, pr)
  local list = {}
  local base_ref = "origin/" .. pr.baseRefName
  if not git.rev_parse(top, base_ref) then
    table.insert(list, { "fetch", "--quiet", "origin", ("+refs/heads/%s:refs/remotes/%s"):format(pr.baseRefName, base_ref) })
  end
  if not git.rev_parse(top, pr.headRefOid) then
    table.insert(list, { "fetch", "--quiet", "origin", ("refs/pull/%d/head"):format(pr.number) })
  end
  return list
end

--- The network part of resolving a PR spec, in the background: `gh pr view`,
--- then a fetch of its base or head when missing. `cb(pr)` (gh's answer) or
--- `cb(nil, err)`, on the main loop. `resolve_pr` does the rest.
function M.fetch_pr(top, spec, cb)
  gh_json_async(top, pr_view_args(spec), "pr view", function(pr, err)
    if not pr then return cb(nil, err) end
    local fetches = pr_fetches(top, pr)
    local function step(i)
      if i > #fetches then return cb(pr) end
      local cmd = vim.list_extend({ "git" }, fetches[i])
      local ok = pcall(vim.system, cmd, { cwd = top, text = true }, function()
        vim.schedule(function() step(i + 1) end)
      end)
      if not ok then step(i + 1) end
    end
    step(1)
  end)
end

--- The local part of resolving a PR: `pr` is `gh pr view`'s answer, its
--- commits fetched. Returns the target and warnings, or nil and an error (see `resolve`).
function M.resolve_pr(top, pr)
  local base_ref = "origin/" .. pr.baseRefName
  if not git.rev_parse(top, base_ref) then return nil, "base " .. base_ref .. " is missing and could not be fetched" end
  if not git.rev_parse(top, pr.headRefOid) then
    return nil, ("PR #%d head %s is not here and could not be fetched from origin"):format(pr.number,
      pr.headRefOid:sub(1, 7))
  end
  local base, err = merge_base(top, base_ref, pr.headRefOid)
  if not base then return nil, err end
  local author = type(pr.author) == "table" and pr.author.login or pr.author
  return {
    kind = "pr", key = store.key({ kind = "pr", number = pr.number }), number = pr.number,
    base = base, baseRef = base_ref, head = pr.headRefOid, headOid = pr.headRefOid,
    branch = pr.headRefName, title = pr.title, body = pr.body, url = pr.url, author = author,
    state = type(pr.state) == "string" and pr.state:lower() or nil,
  }, {}
end

--- Resolve a parsed spec in `top` to the target written to target.json:
---   { kind, key, base, baseRef, head?, number?, branch?, title?, body?,
---     url?, author?, headOid?, state? }
--- `head` is a commit; without it the head is the working tree. Also returns
--- a list of warnings. On failure: nil and an error. Blocks on `gh` and
--- `git fetch` for a PR; `fetch_pr` and `resolve_pr` are the non-blocking way.
function M.resolve(top, spec)
  local warnings = {}
  if spec.kind == "pr" then
    local pr, err = gh_json(top, pr_view_args(spec), "pr view")
    if not pr then return nil, err end
    for _, args in ipairs(pr_fetches(top, pr)) do git.run(args, top) end
    return M.resolve_pr(top, pr)
  end

  local default = spec.base or git.default_branch(top)
  if spec.kind == "branch" then
    local oid = git.rev_parse(top, spec.branch)
    if not oid then return nil, "unknown branch " .. spec.branch end
    if not default then return nil, "no default branch (origin/HEAD, main or master); use --base" end
    local base, err = merge_base(top, default, oid)
    if not base then return nil, err end
    return { kind = "branch", key = store.key({ kind = "branch", branch = spec.branch }), branch = spec.branch,
      base = base, baseRef = default, head = spec.branch, headOid = oid }, warnings
  end

  -- no argument: the uncommitted changes, or the current branch so far
  local branch = git.current_branch(top)
  if not spec.base and git.dirty(top) then
    local head = git.rev_parse(top, "HEAD")
    if not head then return nil, "no commits yet" end
    return { kind = "changes", key = "changes", base = head, baseRef = "HEAD", branch = branch }, warnings
  end
  if not branch and not spec.base then return nil, "detached HEAD and no changes: name a branch or a PR" end
  if not default then return nil, "no default branch (origin/HEAD, main or master); use --base" end
  local base, err = merge_base(top, default, "HEAD")
  if not base then return nil, err end
  return { kind = branch and "branch" or "changes", key = branch and store.key({ kind = "branch", branch = branch }) or "changes",
    branch = branch, base = base, baseRef = default }, warnings
end

--- Whether target `t` is reviewed in a worktree: it names a commit and that
--- commit is not the one checked out in `top`.
function M.needs_worktree(top, t)
  return t.headOid ~= nil and git.rev_parse(top, "HEAD") ~= t.headOid
end

--- The `:Purr` words that open saved target `t` again (pure).
function M.words(t)
  if t.kind == "pr" then return { t.url or tostring(t.number) } end
  if t.kind == "branch" and t.head then return { t.branch, "--base", t.baseRef } end
  return {}
end

return M
