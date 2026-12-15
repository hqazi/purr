-- `purr` commands (docs/agents.md), run by bin/purr as `nvim -l lua/purr/cli.lua <cmd> ...`.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
package.path = ("%s/lua/?.lua;%s/lua/?/init.lua;"):format(root, root) .. package.path

local git = require("purr.git")
local store = require("purr.store")
local target = require("purr.target")

local USAGE = [[
usage: purr dir [target]                 print .purr/<key> (creates nothing)
       purr validate [target]            validate .purr/<key>/guide.json; errors exit 1
       purr comments [target] [--json]  print the open comments (markdown, or JSON)
       purr resolve <id> [note] [--target t]  mark a comment resolved with a note
       purr clean [target]               remove .purr/<key>
       purr open [target]                open Neovim with that review (the plugin must be installed)

[target] is what :Purr takes: nothing (uncommitted changes, or the current
branch when the tree is clean), a branch, or a PR (123, #123,
owner/repo#123, a PR URL); --base <ref> overrides the base. Run inside the
checkout. comments/resolve without a target use the review in .purr/
when there is one, else the most recently opened.]]

local function out(s) io.stdout:write(s, "\n") end
local function die(msg, code)
  io.stderr:write("purr: ", msg, "\n")
  os.exit(code or 1)
end

--- The checkout that holds .purr/ (the main one, also from inside a review
--- worktree), and the worktree's review key when run in one.
local function home()
  local top, err = git.toplevel(vim.fn.getcwd())
  if not top then die("not in a git checkout: " .. (err or "")) end
  return store.home(top)
end

--- top level and key for the target words.
local function locate(args)
  local top, wkey = home()
  if wkey and #args == 0 then return top, wkey end
  local spec, perr = target.parse(args)
  if not spec then die(perr, 2) end
  local key, kerr = target.key(top, spec)
  if not key then die(kerr) end
  return top, key
end

--- top level and key for comments/resolve: the target if given, else the
--- only review in .purr/, else the most recently opened one.
local function locate_review(args)
  if #args > 0 then return locate(args) end
  local top, wkey = home()
  if wkey then return top, wkey end
  local best, when
  for _, d in ipairs(vim.fn.glob(store.root(top) .. "/*/target.json", false, true)) do
    local t = vim.fn.getftime(d)
    if not when or t > when then best, when = vim.fn.fnamemodify(d, ":h:t"), t end
  end
  if not best then die("no review in " .. store.root(top) .. " (open one with :Purr)") end
  return top, best
end

local function load(top, key)
  local t = store.read_target(top, key)
  if not t then die("no review at " .. store.dir(top, key)) end
  local review, err = store.read_review(top, key)
  if not review then die(err) end
  return t, review
end

local commands = {}

function commands.comments(args)
  local json, rest = false, {}
  for _, a in ipairs(args) do
    if a == "--json" then json = true else table.insert(rest, a) end
  end
  args = rest
  local top, key = locate_review(args)
  local t, review = load(top, key)
  local cm = require("purr.comments")
  if json then
    out(vim.json.encode(cm.open_list(review.comments)))
  else
    out(table.concat(cm.markdown(t, review.comments), "\n"))
  end
end

function commands.resolve(args)
  local rest, tgt, k = {}, {}, 1
  while k <= #args do
    if args[k] == "--target" then
      vim.list_extend(tgt, vim.split(args[k + 1] or "", " ", { trimempty = true }))
      k = k + 2
    else
      table.insert(rest, args[k])
      k = k + 1
    end
  end
  local id, note = rest[1], table.concat({ unpack(rest, 2) }, " ")
  if not id then die("usage: purr resolve <id> [note] [--target t]", 2) end
  local top, key = locate_review(tgt)
  local t, review = load(top, key)
  local cm = require("purr.comments")
  local c, err = cm.resolve(review, id, note)
  if not c then die(err) end
  local ok, werr = cm.save(top, t, review)
  if not ok then die(werr) end
  out(("resolved %s (%s)"):format(id, cm.location(c)))
end

function commands.validate(args)
  local top = home()
  local spec, perr = target.parse(args)
  if not spec then die(perr, 2) end
  local t, warnings = target.resolve(top, spec)
  if not t then die(warnings) end
  local files, derr = git.diff(top, t.base, t.head)
  if not files then die(derr) end
  local path = store.dir(top, t.key) .. "/guide.json"
  local _, res = require("purr.guide").load(top, t, files)
  if not res then die("no guide at " .. path) end
  for _, e in ipairs(res.errors) do out("error: " .. e) end
  for _, w in ipairs(res.warnings) do out("warning: " .. w) end
  if #res.errors > 0 then die(("%s: %d error(s)"):format(path, #res.errors)) end
  out(("ok: %s (%d warning%s)"):format(path, #res.warnings, #res.warnings == 1 and "" or "s"))
end

function commands.dir(args)
  local top, key = locate(args)
  out(store.dir(top, key))
end

function commands.clean(args)
  local top, key = locate(args)
  local d = store.dir(top, key)
  out((store.clean(top, key) and "removed " or "nothing at ") .. d)
end

local cmd = table.remove(_G.arg, 1)
if cmd == nil or cmd == "-h" or cmd == "--help" or cmd == "help" then
  out(USAGE)
  os.exit(cmd == nil and 2 or 0)
end
if not commands[cmd] then die(("unknown command %q\n%s"):format(cmd, USAGE), 2) end
commands[cmd](_G.arg)
os.exit(0)
