-- Colour helpers shared by the overlay (diff tints) and the comment boxes.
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

return M
