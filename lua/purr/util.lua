-- Small helpers the UI modules share.
local M = {}

--- Clear namespace `ns` of `buf` and highlight `hls`: { { line, start_col, end_col, group } } (0-based).
function M.apply_hls(buf, ns, hls)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, h in ipairs(hls) do
    vim.api.nvim_buf_set_extmark(buf, ns, h[1], h[2], { end_col = h[3], hl_group = h[4] })
  end
end

--- "1 comment", "2 comments" (pure).
function M.plural(n, word) return ("%d %s%s"):format(n, word, n == 1 and "" or "s") end

--- The current time as a UTC timestamp, e.g. "2026-01-02T03:04:05Z".
function M.now() return os.date("!%Y-%m-%dT%H:%M:%SZ") end

return M
