-- Side by side: the base version in a window left of the head, both in
-- diff mode, the virtual lines of each side padded on the other.
local M = {}

local function ov() return require("purr.overlay") end

local function valid(w) return w and vim.api.nvim_win_is_valid(w) end

--- Is file `f` shown side by side (a base and a head to compare)?
function M.split_file(f)
  return ov().state.layout == "side_by_side" and f.status ~= "added" and f.status ~= "deleted"
end

local base_whl = "DiffAdd:PurrRemoved,DiffChange:PurrRemoved,DiffText:PurrRemovedText,DiffDelete:PurrFiller"
local head_whl = "DiffAdd:PurrAdded,DiffChange:PurrAdded,DiffText:PurrAddedText,DiffDelete:PurrFiller"

--- Back to one window: close the base window, the code window out of diff mode.
function M.unsplit()
  local O = ov()
  local sp = O.state and O.state.split
  if not sp then return end
  O.state.split = nil
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) then vim.api.nvim_buf_clear_namespace(b, O.pad_ns, 0, -1) end
  end
  if valid(sp.head) then
    vim.api.nvim_win_call(sp.head, function() vim.cmd("diffoff") end)
    vim.api.nvim_set_option_value("winhighlight", sp.whl, { scope = "local", win = sp.head })
  end
  if valid(sp.base) then pcall(vim.api.nvim_win_close, sp.base, true) end
end

--- Side by side: when window `win` shows the head of a changed file, open (or
--- update) the base window on its left and put both in diff mode; otherwise,
--- if `win` was the head window, back to one window. Inline: one window.
function M.sync_split(win)
  local O = ov()
  local st = O.state
  if not (st and valid(win)) or st.syncing then return end
  local i, side = O.file_of(vim.api.nvim_win_get_buf(win))
  local f = i and st.session.files[i]
  local sp = st.split
  if not (st.on and f and side == "head" and M.split_file(f)) then
    if sp and (sp.head == win or not st.on or st.layout ~= "side_by_side") then M.unsplit() end
    return
  end
  if sp and (sp.head ~= win or not valid(sp.base)) then M.unsplit(); sp = nil end
  st.syncing = true
  local base = O.file_buf(st.session, f, "base")
  if sp then
    if vim.api.nvim_win_get_buf(sp.base) ~= base then vim.api.nvim_win_set_buf(sp.base, base) end
  else
    sp = { head = win, whl = vim.api.nvim_get_option_value("winhighlight", { scope = "local", win = win }) }
    sp.base = vim.api.nvim_open_win(base, false, { split = "left", win = win })
    vim.w[sp.base].purr_base = true
    st.split = sp
    local whl = sp.whl ~= "" and (sp.whl .. ",") or ""
    vim.api.nvim_set_option_value("winhighlight", base_whl, { scope = "local", win = sp.base })
    vim.api.nvim_set_option_value("winhighlight", whl .. head_whl, { scope = "local", win = win })
  end
  for _, w in ipairs({ sp.base, sp.head }) do
    vim.api.nvim_win_call(w, function() vim.cmd("diffthis") end)
  end
  st.syncing = false
  O.mark(base)
  O.pad()
end

--- Side by side: pad the virtual lines (boxes, summaries, the section box)
--- of each side with empty ones on the other, at the matching line, so the
--- two windows stay aligned.
function M.pad()
  local O = ov()
  local sp = O.state and O.state.split
  if not (sp and valid(sp.head) and valid(sp.base)) then return end
  local bufs = { head = vim.api.nvim_win_get_buf(sp.head), base = vim.api.nvim_win_get_buf(sp.base) }
  local i = O.file_of(bufs.head)
  if not i then return end
  local f = O.state.session.files[i]
  -- virtual line counts by head line (0-based) and above/below
  local counts = { head = {}, base = {} }
  for side, b in pairs(bufs) do
    vim.api.nvim_buf_clear_namespace(b, O.pad_ns, 0, -1)
    for _, x in ipairs(vim.api.nvim_buf_get_extmarks(b, -1, 0, -1, { details = true, type = "virt_lines" })) do
      local d = x[4]
      local row = side == "head" and x[2] or (O.map_line(f, "base", x[2] + 1) - 1)
      local k = row .. (d.virt_lines_above and "a" or "b")
      counts[side][k] = (counts[side][k] or 0) + #(d.virt_lines or {})
    end
  end
  for side, b in pairs(bufs) do
    local other = side == "head" and "base" or "head"
    local last = vim.api.nvim_buf_line_count(b) - 1
    for k, n in pairs(counts[other]) do
      local missing = n - (counts[side][k] or 0)
      if missing > 0 then
        local row, above = tonumber(k:sub(1, -2)), k:sub(-1) == "a"
        if side == "base" then row = O.map_line(f, "head", row + 1) - 1 end
        local virt = {}
        for _ = 1, missing do table.insert(virt, { { "", "Normal" } }) end
        pcall(vim.api.nvim_buf_set_extmark, b, O.pad_ns, math.max(0, math.min(row, last)), 0,
          { virt_lines = virt, virt_lines_above = above })
      end
    end
  end
end

return M
