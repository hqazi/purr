-- A PR's discussion on GitHub, read-only: the review threads on its code and the conversation, fetched with one
-- `gh api graphql` call and kept in `.purr/pr-<n>/github.json`, so a review opens with the last copy at once and
-- `purr comments --github` works offline. The views draw the threads next to your own comments (comments.lua,
-- overlay/init.lua, panel.lua, overview.lua). Pure: parse, unresolved, markdown.
local store = require("purr.store")

local M = {}

--- The first 100 review threads (50 comments each) and the last 50 conversation comments and review bodies.
M.QUERY = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviewThreads(first: 100) {
        nodes {
          isResolved isOutdated path line startLine originalLine originalStartLine diffSide
          comments(first: 50) { nodes { author { login } body createdAt url } }
        }
      }
      comments(last: 50) { nodes { author { login } body createdAt url } }
      reviews(last: 50) { nodes { author { login } body state submittedAt url } }
    }
  }
}]]

local function login(n) return type(n.author) == "table" and n.author.login or "ghost" end
local function nodes(x) return type(x) == "table" and type(x.nodes) == "table" and x.nodes or {} end
local function num(v) return type(v) == "number" and v or nil end

--- The `gh api graphql` answer as { threads, conversation } (pure). A thread:
--- { id = "G<n>", file, line, endLine?, side, resolved, outdated, comments = { { author, body, at, url } } };
--- an outdated thread's line is where it was (originalLine). The conversation: { author, body, at, url, state? }
--- in time order, review bodies included, empty ones left out. Or nil and an error.
function M.parse(data)
  local pr = type(data) == "table" and type(data.data) == "table" and type(data.data.repository) == "table"
    and data.data.repository.pullRequest
  if type(pr) ~= "table" then
    local msg = type(data) == "table" and type(data.errors) == "table" and type(data.errors[1]) == "table"
      and data.errors[1].message
    return nil, msg or "no pull request in the answer"
  end
  local threads = {}
  for _, n in ipairs(nodes(pr.reviewThreads)) do
    local comments = {}
    for _, c in ipairs(nodes(n.comments)) do
      table.insert(comments, { author = login(c), body = c.body or "", at = c.createdAt, url = c.url })
    end
    -- an outdated thread has no line in the current head, only where it was; a file comment has neither
    local outdated = n.isOutdated == true
    local line = num(n.line) or num(n.originalLine)
    local start = num(n.line) and num(n.startLine) or num(n.originalStartLine)
    if type(n.path) == "string" and #comments > 0 then
      table.insert(threads, {
        id = "G" .. (#threads + 1), file = n.path, line = start or line, endLine = (start and line ~= start) and line or nil,
        side = n.diffSide == "LEFT" and "base" or "head", resolved = n.isResolved == true, outdated = outdated,
        fileLevel = line == nil or nil, comments = comments,
      })
    end
  end
  local conversation = {}
  for _, c in ipairs(nodes(pr.comments)) do
    table.insert(conversation, { author = login(c), body = c.body or "", at = c.createdAt, url = c.url })
  end
  for _, r in ipairs(nodes(pr.reviews)) do
    if vim.trim(r.body or "") ~= "" then
      table.insert(conversation, { author = login(r), body = r.body, at = r.submittedAt, url = r.url,
        state = type(r.state) == "string" and r.state:lower() or nil })
    end
  end
  table.sort(conversation, function(a, b) return (a.at or "") < (b.at or "") end)
  return { threads = threads, conversation = conversation }
end

--- The threads that are open and on a line of the current head.
function M.unresolved(gh)
  return vim.tbl_filter(function(x) return not x.resolved end, gh and gh.threads or {})
end

--- `file:12-14`, `file:12 (base)`, with " (outdated)" for a thread whose code changed since.
function M.location(x)
  local s = x.file .. (x.line and (":" .. x.line .. (x.endLine and ("-" .. x.endLine) or "")) or "")
  if x.side == "base" then s = s .. " (base)" end
  if x.outdated then s = s .. " (outdated)" end
  return s
end

--- The unresolved threads as markdown, for `purr comments --github` (pure).
function M.markdown(gh)
  local open = M.unresolved(gh)
  local out = { ("# Unresolved review threads on GitHub (%d)"):format(#open), "" }
  if not gh then out = { "# Review threads on GitHub", "", "Not fetched: open the PR with :Purr, or run purr comments --github in its checkout." } end
  for i, x in ipairs(open) do
    if i > 1 then table.insert(out, "") end
    table.insert(out, ("%d. [%s] `%s`"):format(i, x.id, M.location(x)))
    for k, c in ipairs(x.comments) do
      local lines = vim.split(vim.trim(c.body), "\n", { plain = true })
      table.insert(out, ("   %s@%s: %s"):format(k == 1 and "" or "↳ ", c.author, lines[1] or ""))
      for j = 2, #lines do table.insert(out, lines[j] == "" and "" or ("     " .. lines[j])) end
    end
  end
  return out
end

-- gh and the cache ---------------------------------------------------------------------

function M.path(home, key) return store.dir(home, key) .. "/github.json" end

--- The last copy fetched for review `key`, or nil.
function M.read(home, key)
  local v = store.read_json(M.path(home, key))
  return type(v) == "table" and type(v.threads) == "table" and v or nil
end

--- The `gh` command that fetches PR target `t`, or nil and an error.
function M.args(t)
  local repo = require("purr.submit").repo(t)
  local owner, name = (repo or ""):match("^([^/]+)/([^/]+)$")
  if not owner or not t.number then return nil, "no GitHub repository for this PR" end
  return { "gh", "api", "graphql", "-f", "query=" .. M.QUERY, "-F", "owner=" .. owner, "-F", "name=" .. name,
    "-F", "number=" .. t.number }
end

--- gh's output (and exit code, stderr) as { threads, conversation, fetched }, or nil and an error.
local function decode(code, stdout, stderr)
  if code ~= 0 then return nil, "gh api graphql: " .. vim.trim(stderr or "") end
  local ok, data = pcall(vim.json.decode, stdout or "", { luanil = { object = true, array = true } })
  if not ok then return nil, "gh api graphql: unreadable output" end
  local gh, err = M.parse(data)
  if not gh then return nil, err end
  gh.fetched = os.date("!%Y-%m-%dT%H:%M:%SZ")
  return gh
end

--- Fetch PR target `t`'s threads in `top` and save them for review `key` in `home`. With `cb`, in the
--- background: cb(gh) or cb(nil, err), on the main loop. Without, waits and returns the same.
function M.fetch(top, home, t, cb)
  local args, aerr = M.args(t)
  local function done(code, stdout, stderr)
    local gh, err = decode(code, stdout, stderr)
    if gh then store.write_json(M.path(home, t.key), gh) end
    return gh, err
  end
  if not args then
    if cb then return cb(nil, aerr) end
    return nil, aerr
  end
  local ok, proc = pcall(vim.system, args, { cwd = top, text = true }, cb and function(r)
    vim.schedule(function() cb(done(r.code, r.stdout, r.stderr)) end)
  end or nil)
  if not ok then
    local err = "gh is needed for GitHub threads: " .. tostring(proc)
    if cb then return cb(nil, err) end
    return nil, err
  end
  if cb then return proc end
  local r = proc:wait()
  return done(r.code, r.stdout, r.stderr)
end

return M
