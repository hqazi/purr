-- `.purr/<key>/` (docs/agents.md): keys and slugs (pure), the exclude entry, and
-- target.json / review.json read and write.
local M = {}

--- A branch name as a key part: characters outside [A-Za-z0-9._-] become "-".
function M.slug(name)
  return (name:gsub("[^%w._-]", "-"))
end

--- `changes` · `branch-<slug>` · `pr-<n>`.
function M.key(t)
  if t.kind == "pr" then return "pr-" .. t.number end
  if t.kind == "branch" then return "branch-" .. M.slug(t.branch) end
  return "changes"
end

function M.root(top) return top .. "/.purr" end
function M.dir(top, key) return M.root(top) .. "/" .. key end

--- A review's worktree: `.purr/<key>/wt`.
function M.worktree(top, key) return M.dir(top, key) .. "/wt" end

--- The checkout that holds `.purr/` for checkout `top`, and the review key when
--- `top` is one of purr's worktrees (`<home>/.purr/<key>/wt`). Pure.
function M.home(top)
  local home, key = top:match("^(.+)/%.purr/([^/]+)/wt$")
  if home then return home, key end
  return top
end

--- Add `/.purr/` to the repo's exclude file once. Returns true, or nil and an error.
function M.ensure_exclude(top)
  local path, err = require("purr.git").git_path(top, "info/exclude")
  if not path then return nil, err end
  local lines = vim.fn.filereadable(path) == 1 and vim.fn.readfile(path) or {}
  for _, l in ipairs(lines) do
    if vim.trim(l) == "/.purr/" then return true end
  end
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  table.insert(lines, "/.purr/")
  if vim.fn.writefile(lines, path) ~= 0 then return nil, "cannot write " .. path end
  return true
end

function M.read_json(path)
  if vim.fn.filereadable(path) == 0 then return nil end
  local ok, v = pcall(vim.json.decode, table.concat(vim.fn.readfile(path), "\n"), { luanil = { object = true, array = true } })
  if not ok then return nil, path .. ": " .. tostring(v) end
  return v
end

--- What this Neovim last wrote to each file, by path, so the session's watcher (init.lua) can tell its own
--- writes from an agent's.
M.written = {}

--- Write `text` to `path` through a temporary file, so a reader never sees half of it. Returns true or nil, err.
function M.write_text(path, text)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  local tmp = path .. ".tmp"
  if vim.fn.writefile(vim.split(text, "\n", { plain = true }), tmp) ~= 0 or not os.rename(tmp, path) then
    return nil, "cannot write " .. path
  end
  M.written[path] = text .. "\n"
  return true
end

function M.write_json(path, v)
  return M.write_text(path, vim.json.encode(v))
end

--- The text of `path`, or nil when it can't be read.
function M.read_text(path)
  local fh = io.open(path, "r")
  if not fh then return nil end
  local text = fh:read("*a")
  fh:close()
  return text
end

function M.read_target(top, key) return M.read_json(M.dir(top, key) .. "/target.json") end
function M.write_target(top, t) return M.write_json(M.dir(top, t.key) .. "/target.json", t) end

local function dict(t)
  if t == nil or next(t) == nil then return vim.empty_dict() end
  return t
end

--- review.json, with defaults for what is missing.
function M.read_review(top, key)
  local r, err = M.read_json(M.dir(top, key) .. "/review.json")
  if err then return nil, err end
  r = r or {}
  r.viewed, r.comments, r.dismissed = r.viewed or {}, r.comments or {}, r.dismissed or {}
  r.sections = r.sections or {}
  return r
end

function M.write_review(top, key, r)
  return M.write_json(M.dir(top, key) .. "/review.json",
    { viewed = dict(r.viewed), sections = dict(r.sections), comments = r.comments or {}, dismissed = dict(r.dismissed) })
end

--- Save chat thread `t` as threads/<id>.json.
function M.write_thread(top, key, t)
  return M.write_json(M.dir(top, key) .. "/threads/" .. t.id .. ".json", t)
end

--- The saved threads, ordered by number (T1, T2, … T10); unreadable files are skipped.
function M.read_threads(top, key)
  local out = {}
  for _, path in ipairs(vim.fn.glob(M.dir(top, key) .. "/threads/T*.json", false, true)) do
    local t = M.read_json(path)
    if type(t) == "table" and t.id and t.anchor then
      t.messages = t.messages or {}
      table.insert(out, t)
    end
  end
  table.sort(out, function(a, b) return tonumber(a.id:sub(2)) < tonumber(b.id:sub(2)) end)
  return out
end

--- The reviews in `.purr/` (directories with a target.json), most recently
--- opened first: { key, target, open (open comments), worktree (bool) }.
function M.reviews(top)
  local out = {}
  for _, path in ipairs(vim.fn.glob(M.root(top) .. "/*/target.json", false, true)) do
    local t = M.read_json(path)
    if type(t) == "table" then
      local key = vim.fn.fnamemodify(path, ":h:t")
      local r = M.read_review(top, key) or { comments = {} }
      table.insert(out, { key = key, target = t, when = vim.fn.getftime(path),
        open = #require("purr.comments").open_list(r.comments),
        worktree = vim.uv.fs_stat(M.worktree(top, key) .. "/.git") ~= nil })
    end
  end
  table.sort(out, function(a, b)
    if a.when ~= b.when then return a.when > b.when end
    return a.key < b.key
  end)
  return out
end

--- One line for a review in the list (pure).
function M.label(e)
  local t = e.target
  local name
  if t.kind == "pr" then
    name = ("#%s %s"):format(t.number, t.title or "")
  elseif t.kind == "branch" then
    name = t.branch or e.key
  else
    name = "uncommitted changes"
  end
  local parts = { vim.trim(name), ("%d open comment%s"):format(e.open, e.open == 1 and "" or "s") }
  if t.kind == "pr" and t.state and t.state ~= "open" then table.insert(parts, t.state) end
  if e.worktree then table.insert(parts, "worktree") end
  return table.concat(parts, " · ")
end

--- The modified buffers under review `key`'s worktree, as paths relative to it.
function M.unsaved(top, key)
  local prefix = M.worktree(top, key) .. "/"
  local unsaved = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(b)
    if name:sub(1, #prefix) == prefix and vim.bo[b].modified then table.insert(unsaved, name:sub(#prefix + 1)) end
  end
  return unsaved
end

--- What removing review `key` would lose: { unsaved = { path… }, edited = bool }.
--- `unsaved` lists the modified buffers under its worktree (`M.unsaved`);
--- `edited` is whether the worktree has uncommitted changes: a `git status`
--- there, unless the caller already knows and passes it.
function M.risks(top, key, edited)
  if edited == nil then
    local wt = M.worktree(top, key)
    edited = vim.uv.fs_stat(wt .. "/.git") ~= nil and require("purr.git").dirty(wt)
  end
  return { unsaved = M.unsaved(top, key), edited = edited }
end

--- The warning for `risks` (from `M.risks`), or nil when nothing would be lost (pure).
function M.risk_text(risks)
  local parts = {}
  local n = #(risks.unsaved or {})
  if n > 0 then table.insert(parts, ("%d unsaved buffer%s"):format(n, n == 1 and "" or "s")) end
  if risks.edited then table.insert(parts, "uncommitted edits in the worktree") end
  if #parts == 0 then return nil end
  return table.concat(parts, " and ") .. " will be lost"
end

--- Where `clean` with `background` moves a review before deleting it.
function M.trash(top) return M.root(top) .. "/.trash" end

--- Delete `.purr/<key>`, its worktree included. Returns true if there was
--- something to delete. With `background` (the editor), the directory is
--- moved to `.purr/.trash/` and git forgets the worktree at once, and an
--- `rm -rf` of the trash deletes the files without blocking: a monorepo's
--- worktree takes seconds to delete.
function M.clean(top, key, background)
  local d = M.dir(top, key)
  if vim.fn.isdirectory(d) == 0 then return false end
  local git = require("purr.git")
  if background then
    local trash = M.trash(top)
    vim.fn.mkdir(trash, "p")
    local to = ("%s/%s-%d"):format(trash, key, vim.uv.hrtime())
    if vim.uv.fs_rename(d, to) then
      git.run({ "worktree", "prune" }, top)
      -- the whole trash: what an earlier rm left behind, cut short by quitting, goes too
      local ok = pcall(vim.system, { "rm", "-rf", trash }, { detach = true })
      if not ok then vim.fn.delete(trash, "rf") end
      return true
    end
  end
  git.remove_worktree(top, M.worktree(top, key))
  vim.fn.delete(d, "rf")
  return true
end

return M
