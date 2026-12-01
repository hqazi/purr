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

function M.write_json(path, v)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  local tmp = path .. ".tmp"
  if vim.fn.writefile({ vim.json.encode(v) }, tmp) ~= 0 or not os.rename(tmp, path) then
    return nil, "cannot write " .. path
  end
  return true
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

--- Delete `.purr/<key>`, its worktree included. Returns true if there was
--- something to delete.
function M.clean(top, key)
  local d = M.dir(top, key)
  if vim.fn.isdirectory(d) == 0 then return false end
  require("purr.git").remove_worktree(top, M.worktree(top, key))
  vim.fn.delete(d, "rf")
  return true
end

return M
