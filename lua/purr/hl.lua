-- Every Purr* highlight group (setup) and the colour helpers behind the
-- tints: the diff lines, the comment boxes, the chat's questions.
local M = {}

--- Mix RGB colour `a` into `b`: `alpha` of `a`, the rest `b`.
function M.blend(a, b, alpha)
  local out = 0
  for _, shift in ipairs({ 65536, 256, 1 }) do
    local ca, cb = math.floor(a / shift) % 256, math.floor(b / shift) % 256
    out = out + math.floor(ca * alpha + cb * (1 - alpha) + 0.5) * shift
  end
  return out
end

--- The resolved definition of highlight group `name` (links followed).
function M.get(name) return vim.api.nvim_get_hl(0, { name = name, link = false }) end

--- The first defined `attr` ("fg" or "bg") among `groups`, or nil.
function M.first(attr, groups)
  for _, g in ipairs(groups) do
    local c = M.get(g)[attr]
    if c then return c end
  end
end

--- Normal's background, or black / white by 'background' when it is unset.
function M.normal_bg()
  return M.get("Normal").bg or (vim.o.background == "light" and 0xffffff or 0x000000)
end

--- `color` mixed into the background `bg` (default Normal's), or nil without
--- 'termguicolors' or a colour.
function M.tint(color, alpha, bg)
  if not (vim.o.termguicolors and color) then return nil end
  return M.blend(color, bg or M.normal_bg(), alpha)
end

--- The backgrounds of the diff tints from the theme's own colours:
--- `colors` = { normal = Normal's bg, add / del / change = the colour of an
--- added / removed / changed line, termguicolors = bool }. A colour that is
--- nil leaves its groups out (they link to the Diff* groups); without
--- 'termguicolors' there is nothing to mix.
function M.tint_spec(colors)
  if not colors.termguicolors then return {} end
  local function mix(c, alpha)
    return c and M.blend(c, colors.normal, alpha) or nil
  end
  local out = {}
  local function put(name, c, alpha) out[name] = mix(c, alpha) end
  put("PurrAdded", colors.add, 0.18)
  put("PurrAddedText", colors.add, 0.35)
  put("PurrAddedNr", colors.add, 0.30)
  put("PurrRemoved", colors.del, 0.18)
  put("PurrRemovedText", colors.del, 0.35)
  put("PurrRemovedNr", colors.del, 0.30)
  put("PurrChanged", colors.change, 0.18)
  put("PurrChangedNr", colors.change, 0.30)
  return out
end

--- The theme colours `tint_spec` mixes: foregrounds that every theme defines
--- strongly, then the Diff groups, then the diagnostic colours.
function M.theme_colors()
  return {
    normal = M.normal_bg(),
    termguicolors = vim.o.termguicolors,
    add = M.first("fg", { "Added", "DiffAdd" }) or M.first("bg", { "DiffAdd" }) or M.first("fg", { "DiagnosticOk" }),
    del = M.first("fg", { "Removed", "DiffDelete" }) or M.first("bg", { "DiffDelete" }) or M.first("fg", { "DiagnosticError" }),
    change = M.first("fg", { "Changed", "DiffChange" }) or M.first("bg", { "DiffChange" }) or M.first("fg", { "DiagnosticWarn" }),
  }
end

-- Groups that only link, by area. All are set with `default`, so a theme's or the user's own win.
local LINKS = {
  -- the diff (overlay)
  { "PurrSectionWhy", "Normal" },
  { "PurrSectionCheck", "DiagnosticInfo" },
  -- comment, finding, section and GitHub boxes (comments)
  { "PurrCommentBody", "Normal" },
  { "PurrCommentDim", "Comment" },
  { "PurrCommentReply", "Comment" },
  { "PurrCommentType_issue", "DiagnosticError" },
  { "PurrCommentType_suggestion", "DiagnosticWarn" },
  { "PurrCommentType_question", "DiagnosticInfo" },
  { "PurrCommentType_note", "DiagnosticHint" },
  { "PurrCommentType_praise", "DiagnosticOk" },
  { "PurrFindingTitle", "Bold" },
  { "PurrFindingSuggestion", "DiagnosticOk" },
  { "PurrFindingDim", "Comment" },
  { "PurrFinding_required", "DiagnosticError" },
  { "PurrFinding_optional", "DiagnosticWarn" },
  { "PurrFinding_nit", "DiagnosticHint" },
  { "PurrGuideBar", "DiagnosticInfo" },
  { "PurrGuideSummary", "Comment" },
  { "PurrGuideCheck", "DiagnosticInfo" },
  { "PurrSectionBorder", "DiagnosticInfo" },
  { "PurrSectionTitle", "Title" },
  { "PurrGithub", "Special" },
  -- the chat (ask)
  { "PurrThread", "DiagnosticHint" },
  { "PurrChatTitle", "Title" },
  { "PurrChatYou", "DiagnosticInfo" },
  { "PurrChatClaude", "DiagnosticHint" }, -- the colour of the thread signs
  { "PurrChatDim", "Comment" },
  { "PurrChatCode", "Normal" },
  { "PurrChatNote", "DiagnosticWarn" },
  { "PurrChatKey", "Special" },
  -- the overview
  { "PurrOverviewTitle", "Title" },
  { "PurrOverviewSection", "Statement" },
  { "PurrOverviewUrl", "Underlined" },
  { "PurrOverviewDim", "Comment" },
  { "PurrOverviewDiagram", "Special" },
  -- the panel
  { "PurrPanelNormal", "NormalFloat" },
  { "PurrPanelCurrent", "Visual" },
  { "PurrPanelTab", "StatusLineNC" },
  { "PurrPanelTabActive", "TabLineSel" },
  { "PurrPanelTitle", "Title" },
  { "PurrPanelDim", "Comment" },
  -- the dashboard
  { "PurrDashTab", "StatusLineNC" },
  { "PurrDashTabActive", "TabLineSel" },
  { "PurrDashTitle", "Statement" },
  { "PurrDashDim", "Comment" },
  { "PurrDashWarn", "DiagnosticWarn" },
  -- the files view (tree)
  { "PurrTreeOverview", "Title" },
  { "PurrTreeDir", "Directory" },
  { "PurrTreeStatusA", "Added" },
  { "PurrTreeStatusU", "Added" },
  { "PurrTreeStatusM", "Changed" },
  { "PurrTreeStatusR", "Changed" },
  { "PurrTreeStatusD", "Removed" },
  { "PurrTreeTarget", "Title" },
  { "PurrTreeCurrent", "DiagnosticInfo" },
  { "PurrTreeViewed", "DiagnosticOk" },
  { "PurrTreeChanged", "DiagnosticWarn" },
  { "PurrTreeCount", "DiagnosticInfo" },
  { "PurrTreeDim", "Comment" },
  { "PurrTreeGroup", "Statement" },
  { "PurrTreeSection", "Title" },
}

local done = false

--- Define every Purr* group (with `default`), and on the first call the
--- ColorScheme autocmd that defines them again after a theme loads.
function M.setup()
  local function set(name, spec, link)
    spec = (next(spec) or not link) and spec or { link = link }
    spec.default = true
    vim.api.nvim_set_hl(0, name, spec)
  end
  for _, l in ipairs(LINKS) do vim.api.nvim_set_hl(0, l[1], { link = l[2], default = true }) end
  -- the diff tints, mixed from the theme's colours
  local t = M.tint_spec(M.theme_colors())
  set("PurrAdded", { bg = t.PurrAdded }, "DiffAdd")
  set("PurrChanged", { bg = t.PurrChanged }, "DiffChange")
  set("PurrDeletedSign", { fg = M.get("DiagnosticError").fg }, "DiffDelete")
  set("PurrRemoved", { bg = t.PurrRemoved }, "DiffDelete")
  set("PurrAddedText", { bg = t.PurrAddedText }, "DiffText")
  set("PurrRemovedText", { bg = t.PurrRemovedText }, "DiffText")
  -- number column of a tinted line
  set("PurrAddedNr", { bg = t.PurrAddedNr }, "LineNr")
  set("PurrRemovedNr", { bg = t.PurrRemovedNr }, "LineNr")
  set("PurrChangedNr", { bg = t.PurrChangedNr }, "LineNr")
  local fill = M.tint(M.get("Normal").fg, 0.04)
  set("PurrFiller", fill and { fg = M.get("NonText").fg, bg = fill } or {}, "NonText")
  -- the background of each box: its colour mixed into Normal (about 10%)
  local function bg(name, from)
    vim.api.nvim_set_hl(0, name, { bg = M.tint(M.first("fg", { from }), 0.10), default = true })
  end
  for _, ty in ipairs(require("purr.comments").types) do bg("PurrCommentBg_" .. ty, "PurrCommentType_" .. ty) end
  for _, sev in ipairs({ "required", "optional", "nit" }) do bg("PurrFindingBg_" .. sev, "PurrFinding_" .. sev) end
  bg("PurrSectionBg", "PurrSectionBorder")
  bg("PurrGithubBg", "PurrGithub")
  -- a question's rows in the chat: the "you" colour mixed into the background
  local you = M.tint(M.first("fg", { "PurrChatYou" }), 0.12)
  vim.api.nvim_set_hl(0, "PurrChatYouBg", you and { bg = you, default = true } or { link = "CursorLine", default = true })
  if not done then
    done = true
    vim.api.nvim_create_autocmd("ColorScheme", {
      group = vim.api.nvim_create_augroup("purr.hl", {}),
      callback = function() M.setup() end,
    })
  end
end

--- `setup()` once: for a UI that may show before any session started.
function M.ensure()
  if not done then M.setup() end
end

return M
