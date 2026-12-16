-- `purr` commands (docs/agents.md), run by bin/purr as `nvim -l lua/purr/cli.lua <cmd> ...`.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")
package.path = ("%s/lua/?.lua;%s/lua/?/init.lua;"):format(root, root) .. package.path

local git = require("purr.git")
local store = require("purr.store")
local target = require("purr.target")

local USAGE = [[
usage: purr context [target] [--json]   the target, the guide and comments, the files and hunks (path#n)
       purr guide [target] [--merge] [--check] < guide.json
                                         submit a guide: checked, then written; errors exit 1
       purr validate [target]            validate .purr/<key>/guide.json; errors exit 1
       purr comments [target] [--json] [--github]
                                         print the open comments (markdown, or JSON); --github: a PR's
                                         unresolved review threads on GitHub
       purr reply <id> <note> [--target t]    answer a comment, leaving it open
       purr resolve <id> [note] [--target t]  mark a comment resolved with a note
       purr dir [target]                 print .purr/<key> (creates nothing)
       purr clean [target] [--force]     remove .purr/<key> and its worktree; refuses (exit 1) when
                                         uncommitted edits in the worktree would be lost, unless --force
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

--- Split the flags in `names` off `args`: the other words, and { [flag] = true }.
local function flags(args, names)
  local rest, set = {}, {}
  for _, a in ipairs(args) do
    if vim.tbl_contains(names, a) then set[a] = true else table.insert(rest, a) end
  end
  return rest, set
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

--- `purr comments --github`: the PR's unresolved GitHub threads, fetched afresh (the last copy when gh fails).
local function github_comments(top, key, t, json)
  local github = require("purr.github")
  if t.kind ~= "pr" then die("--github: " .. key .. " is not a PR") end
  local gh, err = github.fetch(top, top, t)
  if not gh then
    gh = github.read(top, key)
    if not gh then die(err) end
    io.stderr:write("purr: ", err, "; showing the copy from ", gh.fetched or "earlier", "\n")
  end
  if json then return out((vim.json.encode(github.unresolved(gh)):gsub("\\/", "/"))) end
  out(table.concat(github.markdown(gh), "\n"))
end

function commands.comments(args)
  local rest, opt = flags(args, { "--json", "--github" })
  local json = opt["--json"]
  args = rest
  local top, key = locate_review(args)
  local t, review = load(top, key)
  if opt["--github"] then return github_comments(top, key, t, json) end
  local cm = require("purr.comments")
  if json then
    out(vim.json.encode(cm.open_list(review.comments)))
  else
    out(table.concat(cm.markdown(t, review.comments), "\n"))
  end
end

--- Split `--target t` off `args`: the other words, and the target words.
local function target_opt(args)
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
  return rest, tgt
end

--- resolve and reply: `fn(review, id, note)` changes comment `id`; `done` names what it did.
local function answer(args, usage, fn, done)
  local rest, tgt = target_opt(args)
  local id, note = rest[1], table.concat({ unpack(rest, 2) }, " ")
  if not id then die("usage: " .. usage, 2) end
  local top, key = locate_review(tgt)
  local t, review = load(top, key)
  local cm = require("purr.comments")
  local c, err = fn(review, id, note)
  if not c then die(err) end
  local ok, werr = cm.save(top, t, review)
  if not ok then die(werr) end
  out(("%s %s (%s)"):format(done, id, cm.location(c)))
end

function commands.resolve(args)
  answer(args, "purr resolve <id> [note] [--target t]", require("purr.comments").resolve, "resolved")
end

function commands.reply(args)
  answer(args, "purr reply <id> <note> [--target t]", require("purr.comments").reply, "replied to")
end

--- The target the words name, resolved afresh (a PR's head from gh), and its diff: top, t, files. In a review
--- worktree with no words, that review's target.
local function resolved(args)
  local top, wkey = home()
  if wkey and #args == 0 then
    local saved = store.read_target(top, wkey)
    if saved then args = target.words(saved) end
  end
  local spec, perr = target.parse(args)
  if not spec then die(perr, 2) end
  local t, warnings = target.resolve(top, spec)
  if not t then die(warnings) end
  local files, derr = git.diff(top, t.base, t.head)
  if not files then die(derr) end
  return top, t, files
end

function commands.context(args)
  local words, opt = flags(args, { "--json" })
  local top, t, files = resolved(words)
  local dir = store.dir(top, t.key)
  local xok, xerr = store.ensure_exclude(top)
  if not xok then die(xerr) end
  local text, derr = git.diff_text(top, t.base, t.head)
  if not text then die(derr) end
  vim.fn.mkdir(dir, "p")
  local diff = dir .. "/diff.patch"
  if vim.fn.writefile(vim.split(text, "\n", { plain = true }), diff) ~= 0 then die("cannot write " .. diff) end
  local code = top
  if target.needs_worktree(top, t) then
    local wt = store.worktree(top, t.key)
    code = git.rev_parse(wt, "HEAD") == t.headOid and wt or nil
  end
  local g, res = require("purr.guide").load(top, t, files)
  local review = store.read_review(top, t.key) or { comments = {} }
  local ctx = require("purr.context")
  local c = { target = t, files = files, dir = dir, diff = diff, code = code, guide = ctx.guide_state(g, res),
    open = #require("purr.comments").open_list(review.comments) }
  local gh = t.kind == "pr" and require("purr.github").read(top, t.key)
  if gh then c.github = #require("purr.github").unresolved(gh) end
  if opt["--json"] then
    out((vim.json.encode(ctx.json(c)):gsub("\\/", "/")))
  else
    out(table.concat(ctx.lines(c), "\n"))
  end
end

function commands.guide(args)
  local words, opt = flags(args, { "--merge", "--check" })
  local top, t, files = resolved(words)
  local guide = require("purr.guide")
  local path = store.dir(top, t.key) .. "/guide.json"
  local base
  if opt["--merge"] then
    local current, cres = guide.load(top, t, files)
    if not cres then die("--merge: no guide at " .. path .. " yet; submit a whole one first") end
    if not current then die("--merge: the guide at " .. path .. " is invalid (purr validate); submit a whole one") end
    base = current
  end
  local text = io.stdin:read("*a") or ""
  if vim.trim(text) == "" then die("no guide on stdin: purr guide [target] < guide.json", 2) end
  local g, res = guide.submit(top, t, files, text, { base = base })
  for _, e in ipairs(res.errors) do out("error: " .. e) end
  for _, w in ipairs(res.warnings) do out("warning: " .. w) end
  if not g then die(("%d error(s); nothing written"):format(#res.errors)) end
  local counts = ("%d sections, %d findings, %d warning%s"):format(#(g.sections or {}), #(g.findings or {}),
    #res.warnings, #res.warnings == 1 and "" or "s")
  if opt["--check"] then return out("ok, not written (--check): " .. counts) end
  local xok, xerr = store.ensure_exclude(top)
  if not xok then die(xerr) end
  local wok, werr = store.write_text(path, guide.encode(g))
  if not wok then die(werr) end
  out(("ok: %s (%s)"):format(path, counts))
end

function commands.validate(args)
  local top, t, files = resolved(args)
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
  local words, opt = flags(args, { "--force" })
  local top, key = locate(words)
  local d = store.dir(top, key)
  local warn = store.risk_text(store.risks(top, key))
  if warn and not opt["--force"] then die(("%s: %s; purr clean --force to remove it anyway"):format(d, warn)) end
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
