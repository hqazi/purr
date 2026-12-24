-- Git: parse `git diff` output into changed files and line ranges (pure), plus
-- thin wrappers for the git calls purr needs.
local M = {}

-- Parsing -----------------------------------------------------------------------

local escapes = { a = "\a", b = "\b", t = "\t", n = "\n", v = "\v", f = "\f", r = "\r", ['"'] = '"', ["\\"] = "\\" }

--- Undo git's C-style quoting of a path ("a/sp\303\244ce" → a/späce).
local function unquote(s)
  if s:sub(1, 1) ~= '"' then return s end
  s = s:sub(2, -2)
  s = s:gsub("\\(%d%d%d)", function(o) return string.char(tonumber(o, 8)) end)
  return (s:gsub("\\(.)", function(c) return escapes[c] or c end))
end

--- Strip the a/ or b/ prefix; nil for /dev/null.
local function strip(path)
  path = unquote((path:gsub("\t$", ""))) -- git appends a tab to names with spaces
  if path == "/dev/null" then return nil end
  return (path:gsub("^[ab]/", "", 1))
end

--- The path from a `diff --git a/P b/P` header (only reliable when both match).
local function header_path(rest)
  if rest:sub(1, 1) == '"' then
    local a = rest:match('^("[^"]*")')
    return a and strip(a)
  end
  local n = (#rest - 5) / 2 -- "a/" .. P .. " b/" .. P
  if n >= 1 and n == math.floor(n) then
    local p = rest:sub(3, 2 + n)
    if rest == "a/" .. p .. " b/" .. p then return p end
  end
  return strip(rest:match("^(%S+)") or rest)
end

--- A hunk side "12,3" → { start = 12, count = 3 } (count defaults to 1).
local function side_range(s)
  local start, count = s:match("^(%d+),(%d+)$")
  if not start then start, count = s, "1" end
  return { start = tonumber(start), count = tonumber(count) }
end

--- Parse `git diff` output (any context size) into a list of files:
---   { path, old_path, status = "added"|"deleted"|"modified"|"renamed",
---     binary, added, removed, untracked?,
---     hunks = { { base = {start,count}, head = {start,count}, header, lines, old? } } }
--- `lines` are the hunk's raw body lines (" ctx", "+add", "-del", "\\ No newline…");
--- `header` is the text after the second "@@" (the function context git shows).
--- `old` lists the text of the hunk's removed lines, when it has any.
--- `path` is the head-side name (the old name for deleted files); `old_path`
--- is the base-side name (equal to `path` unless renamed).
function M.parse_diff(text)
  local files, f = {}, nil
  local in_hunk = false
  local function new_hunk(line)
    local b, h, rest = line:match("^@@ %-(%S+) %+(%S+) @@ ?(.*)$")
    if not b then return false end
    table.insert(f.hunks, { base = side_range(b), head = side_range(h), header = rest, lines = {} })
    return true
  end
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    local rest = line:match("^diff %-%-git (.*)$")
    if rest then
      local p = header_path(rest)
      f = { path = p, old_path = p, status = "modified", binary = false, added = 0, removed = 0, hunks = {} }
      table.insert(files, f)
      in_hunk = false
    elseif f and in_hunk then
      local c = line:sub(1, 1)
      local h = f.hunks[#f.hunks]
      if c ~= "@" and c ~= "" then table.insert(h.lines, line) end
      if c == "+" then
        f.added = f.added + 1
      elseif c == "-" then
        f.removed = f.removed + 1
        -- the removed text, for the unified view (with --unified=0 a hunk's
        -- "-" lines are exactly the lines it replaces)
        h.old = h.old or {}
        table.insert(h.old, line:sub(2))
      elseif c == "@" then
        new_hunk(line)
      end
    elseif f then
      if new_hunk(line) then
        in_hunk = true
      elseif line:match("^new file mode") then
        f.status = "added"
      elseif line:match("^deleted file mode") then
        f.status = "deleted"
      elseif line:match("^rename from ") then
        f.status, f.old_path = "renamed", unquote(line:sub(13))
      elseif line:match("^rename to ") then
        f.status, f.path = "renamed", unquote(line:sub(11))
      elseif line:match("^%-%-%- ") then
        f.old_path = strip(line:sub(5)) or f.old_path
      elseif line:match("^%+%+%+ ") then
        f.path = strip(line:sub(5)) or f.path
      elseif line:match("^Binary files ") or line:match("^GIT binary patch") then
        f.binary = true
      end
    end
  end
  return files
end

--- Line ranges of the parsed hunks on one side: { { s, e }, ... } (empty sides skipped).
function M.ranges(file, side)
  local out = {}
  for _, h in ipairs(file.hunks) do
    local r = h[side == "base" and "base" or "head"]
    if r.count > 0 then table.insert(out, { r.start, r.start + r.count - 1 }) end
  end
  return out
end

--- Is the whole range [s, e] inside a single hunk of `file` on `side`?
function M.in_hunk(file, side, s, e)
  for _, r in ipairs(M.ranges(file, side)) do
    if s >= r[1] and e <= r[2] then return true end
  end
  return false
end

--- Index a parsed diff by name: { head = { path → file }, base = { old_path → file } }.
--- Added files have no base entry and deleted files no head entry.
function M.index(files)
  local idx = { head = {}, base = {} }
  for _, f in ipairs(files) do
    if f.status ~= "deleted" then idx.head[f.path] = f end
    if f.status ~= "added" then idx.base[f.old_path] = f end
  end
  return idx
end

-- Git calls ---------------------------------------------------------------------

--- Run git in `cwd`. Returns stdout, or nil and an error message. `ok_codes`
--- lists exit codes other than 0 that are not errors.
function M.run(args, cwd, ok_codes)
  local cmd = { "git", "-c", "core.quotePath=false" }
  vim.list_extend(cmd, args)
  local ok, res = pcall(function() return vim.system(cmd, { cwd = cwd, text = true }):wait() end)
  if not ok then return nil, tostring(res) end
  if res.code ~= 0 and not (ok_codes and ok_codes[res.code]) then
    return nil, ("git %s: %s"):format(table.concat(args, " "), vim.trim(res.stderr or ""))
  end
  return res.stdout
end

--- `M.run` without blocking: `cb(stdout)` or `cb(nil, err)`, on the main loop.
function M.run_async(args, cwd, cb, ok_codes)
  local cmd = { "git", "-c", "core.quotePath=false" }
  vim.list_extend(cmd, args)
  local ok, err = pcall(vim.system, cmd, { cwd = cwd, text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 and not (ok_codes and ok_codes[res.code]) then
        return cb(nil, ("git %s: %s"):format(table.concat(args, " "), vim.trim(res.stderr or "")))
      end
      cb(res.stdout)
    end)
  end)
  if not ok then vim.schedule(function() cb(nil, tostring(err)) end) end
end

local function diff_args(context)
  return { "diff", "--no-color", "--no-ext-diff", "-M", "--diff-algorithm=myers",
    "--src-prefix=a/", "--dst-prefix=b/", "--unified=" .. (context or 3) }
end

local UNTRACKED = { "ls-files", "-z", "--others", "--exclude-standard", "--", ".", ":(exclude,top).purr" }

--- Untracked files (not ignored, not under .purr/), relative to the top level.
function M.untracked(top)
  local out, err = M.run(UNTRACKED, top)
  if not out then return nil, err end
  return vim.split(out, "\0", { trimempty = true })
end

--- `git diff --no-index /dev/null f` for an untracked file: the raw text.
local function untracked_text(top, path, context)
  local args = diff_args(context)
  vim.list_extend(args, { "--no-index", "--", "/dev/null", path })
  return M.run(args, top, { [1] = true })
end

--- An untracked file as an added file.
local function untracked_diff(top, path, context)
  local out = untracked_text(top, path, context)
  if not out then return nil end
  local f = M.parse_diff(out)[1]
  if not f then return nil end
  f.path, f.old_path, f.status, f.untracked = path, path, "added", true
  return f
end

--- Parsed diff from `base` to `head`; with no `head`, to the working tree,
--- untracked files included as added. `context` defaults to 3 lines (GitHub's
--- hunks); myers (git's default, and GitHub's) even when diff.algorithm is
--- set, so "inside a hunk" matches the hunks GitHub accepts comments on.
--- `cwd` should be the top level (untracked paths are relative to it).
function M.diff(cwd, base, head, context)
  local args = diff_args(context)
  vim.list_extend(args, { base, head, "--" })
  local out, err = M.run(args, cwd)
  if not out then return nil, err end
  local files = M.parse_diff(out)
  if head then return files end
  local paths, uerr = M.untracked(cwd)
  if not paths then return nil, uerr end
  for _, p in ipairs(paths) do
    local f = untracked_diff(cwd, p, context)
    if f then table.insert(files, f) end
  end
  table.sort(files, function(a, b) return a.path < b.path end)
  return files
end

--- The raw `git diff` text from `base` to `head` (as M.diff, untracked files
--- included when there is no `head`), for the chat agent to read.
function M.diff_text(cwd, base, head, context)
  local args = diff_args(context)
  vim.list_extend(args, { base, head, "--" })
  local out, err = M.run(args, cwd)
  if not out then return nil, err end
  if head then return out end
  local paths, uerr = M.untracked(cwd)
  if not paths then return nil, uerr end
  local parts = { out }
  for _, p in ipairs(paths) do table.insert(parts, untracked_text(cwd, p, context) or "") end
  return table.concat(parts)
end

--- The paths changed from `base` to `head` (`git diff --name-only`, cheap: no
--- hunks); with no `head`, to the working tree, untracked files included. Or nil and an error.
function M.changed_paths(cwd, base, head)
  local args = { "diff", "--name-only", "--no-ext-diff", "-M", base }
  if head then table.insert(args, head) end
  table.insert(args, "--")
  local out, err = M.run(args, cwd)
  if not out then return nil, err end
  local paths = vim.split(out, "\n", { trimempty = true })
  if head then return paths end
  local untracked, uerr = M.untracked(cwd)
  if not untracked then return nil, uerr end
  return vim.list_extend(paths, untracked)
end

--- `M.changed_paths` without blocking, the diff and the untracked files at
--- once: `cb(paths)` or `cb(nil, err)`, on the main loop.
function M.changed_paths_async(cwd, base, head, cb)
  local args = { "diff", "--name-only", "--no-ext-diff", "-M", base }
  if head then table.insert(args, head) end
  table.insert(args, "--")
  local paths, untracked, err, left = nil, head and "" or nil, nil, head and 1 or 2
  local function done()
    left = left - 1
    if left > 0 then return end
    if err then return cb(nil, err) end
    cb(vim.list_extend(vim.split(paths, "\n", { trimempty = true }), vim.split(untracked, "\0", { trimempty = true })))
  end
  M.run_async(args, cwd, function(out, e) paths, err = out, err or e; done() end)
  if not head then M.run_async(UNTRACKED, cwd, function(out, e) untracked, err = out, err or e; done() end) end
end

--- Number of lines of `path` at `rev`, or nil if it does not exist there.
function M.line_count(cwd, rev, path)
  local out = M.run({ "cat-file", "blob", rev .. ":" .. path }, cwd)
  if not out then return nil end
  local _, n = out:gsub("\n", "")
  if #out > 0 and out:sub(-1) ~= "\n" then n = n + 1 end
  return n
end

function M.rev_parse(cwd, rev)
  local out, err = M.run({ "rev-parse", "--verify", "--quiet", rev .. "^{commit}" }, cwd)
  if not out then return nil, err or ("unknown revision " .. rev) end
  return vim.trim(out)
end

function M.merge_base(cwd, a, b)
  local out, err = M.run({ "merge-base", a, b }, cwd)
  return out and vim.trim(out), err
end

--- The checkout's top level, or nil and an error.
function M.toplevel(cwd)
  local out, err = M.run({ "rev-parse", "--show-toplevel" }, cwd)
  return out and vim.trim(out), err
end

--- Absolute path of a file in the git dir (`info/exclude` lands in the
--- common dir, so worktrees share it).
function M.git_path(cwd, name)
  local out, err = M.run({ "rev-parse", "--path-format=absolute", "--git-path", name }, cwd)
  return out and vim.trim(out), err
end

local STATUS = { "status", "--porcelain", "--untracked-files=normal", "--", ".", ":(exclude,top).purr" }

--- Uncommitted changes (staged, unstaged or untracked), ignoring .purr/?
function M.dirty(top)
  local out = M.run(STATUS, top)
  return out ~= nil and vim.trim(out) ~= ""
end

--- `M.dirty` without blocking: `cb(bool)`, on the main loop.
function M.dirty_async(top, cb)
  M.run_async(STATUS, top, function(out) cb(out ~= nil and vim.trim(out) ~= "") end)
end

--- The set of `paths` marked `linguist-generated` in .gitattributes:
--- { [path] = true }.
function M.generated(top, paths)
  local set = {}
  if #paths == 0 then return set end
  local args = { "check-attr", "-z", "linguist-generated", "--" }
  vim.list_extend(args, paths)
  local out = M.run(args, top) or ""
  local parts = vim.split(out, "\0", { trimempty = true })
  for k = 1, #parts - 2, 3 do
    local v = parts[k + 2]
    if v == "set" or v == "true" then set[parts[k]] = true end
  end
  return set
end

--- The file `path` at `rev` as lines, or nil and an error.
function M.show(cwd, rev, path)
  local out, err = M.run({ "show", rev .. ":" .. path }, cwd)
  if not out then return nil, err end
  local lines = vim.split(out, "\n", { plain = true })
  if lines[#lines] == "" then table.remove(lines) end
  return lines
end

--- Make `dir` a detached worktree of `home` at commit `oid`: add it, or move
--- the one already there. A worktree with local changes stays where it is.
--- Returns true and maybe a warning, or nil and an error.
function M.worktree(home, dir, oid)
  if vim.uv.fs_stat(dir .. "/.git") then
    local at = M.rev_parse(dir, "HEAD")
    if at == oid then return true end
    if M.dirty(dir) then
      return true, ("the worktree has local changes, so it stays at %s: %s"):format((at or "?"):sub(1, 7), dir)
    end
    local _, err = M.run({ "checkout", "--quiet", "--detach", oid }, dir)
    if err then return nil, err end
    return true
  end
  vim.fn.delete(dir, "rf") -- what is left of a worktree removed by hand
  M.run({ "worktree", "prune" }, home)
  vim.fn.mkdir(vim.fn.fnamemodify(dir, ":h"), "p")
  local _, err = M.run({ "worktree", "add", "--quiet", "--detach", dir, oid }, home)
  if err then return nil, err end
  return true
end

--- Remove the worktree at `dir` (local changes and all), if there is one.
function M.remove_worktree(home, dir)
  if vim.uv.fs_stat(dir) then M.run({ "worktree", "remove", "--force", dir }, home) end
  vim.fn.delete(dir, "rf")
  M.run({ "worktree", "prune" }, home)
end

--- The checked-out branch name, or nil when detached.
function M.current_branch(cwd)
  local out = M.run({ "symbolic-ref", "--quiet", "--short", "HEAD" }, cwd)
  return out and vim.trim(out)
end

--- The default branch to compare against: origin/HEAD, else main, else master.
function M.default_branch(cwd)
  local out = M.run({ "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD" }, cwd)
  if out then return vim.trim(out) end
  for _, b in ipairs({ "main", "master" }) do
    if M.rev_parse(cwd, b) then return b end
  end
end

return M
