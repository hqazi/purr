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

local function gh_pr(top, spec)
  local args = { "gh", "pr", "view", tostring(spec.number), "--json",
    "number,title,body,url,author,baseRefName,headRefName,headRefOid,state" }
  if spec.repo then vim.list_extend(args, { "--repo", spec.repo }) end
  local ok, res = pcall(function() return vim.system(args, { cwd = top, text = true }):wait() end)
  if not ok then return nil, "gh is needed for PR targets: " .. tostring(res) end
  if res.code ~= 0 then return nil, "gh pr view: " .. vim.trim(res.stderr or "") end
  local dok, pr = pcall(vim.json.decode, res.stdout)
  if not dok or type(pr) ~= "table" then return nil, "gh pr view: unreadable output" end
  return pr
end

local function merge_base(top, base_ref, head)
  if not git.rev_parse(top, base_ref) then return nil, "unknown base " .. base_ref end
  return git.merge_base(top, base_ref, head)
end

--- Resolve a parsed spec in `top` to the target written to target.json:
---   { kind, key, base, baseRef, head?, number?, branch?, title?, body?,
---     url?, author?, headOid?, state? }
--- `head` is a commit; without it the head is the working tree. Also returns
--- a list of warnings. On failure: nil and an error.
function M.resolve(top, spec)
  local warnings = {}
  if spec.kind == "pr" then
    local pr, err = gh_pr(top, spec)
    if not pr then return nil, err end
    local base_ref = "origin/" .. pr.baseRefName
    if not git.rev_parse(top, base_ref) then
      git.run({ "fetch", "--quiet", "origin", ("+refs/heads/%s:refs/remotes/%s"):format(pr.baseRefName, base_ref) }, top)
      if not git.rev_parse(top, base_ref) then return nil, "base " .. base_ref .. " is missing and could not be fetched" end
    end
    if not git.rev_parse(top, pr.headRefOid) then
      git.run({ "fetch", "--quiet", "origin", ("refs/pull/%d/head"):format(pr.number) }, top)
      if not git.rev_parse(top, pr.headRefOid) then
        return nil, ("PR #%d head %s is not here and could not be fetched from origin"):format(pr.number,
          pr.headRefOid:sub(1, 7))
      end
    end
    local base, err2 = merge_base(top, base_ref, pr.headRefOid)
    if not base then return nil, err2 end
    local author = type(pr.author) == "table" and pr.author.login or pr.author
    return {
      kind = "pr", key = store.key({ kind = "pr", number = pr.number }), number = pr.number,
      base = base, baseRef = base_ref, head = pr.headRefOid, headOid = pr.headRefOid,
      branch = pr.headRefName, title = pr.title, body = pr.body, url = pr.url, author = author,
      state = type(pr.state) == "string" and pr.state:lower() or nil,
    }, warnings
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
