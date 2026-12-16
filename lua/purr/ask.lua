-- Chats: a read-only `claude -p` session per anchor, streamed into the Purr panel's `chat` view, saved under
-- threads/, marked on their lines. The code is in lua/purr/chat/: prompt.lua (pure: the prompt, the `claude`
-- command line, the stream parser, the transcript), ui.lua (the chat buffer, the input, drawing, sending),
-- history.lua (the chat history). This module is what the rest of purr requires: it reads each name from
-- those three, so session state (`shown`, `runs`, `hist`, …) reads as it is now.
local parts = { require("purr.chat.ui"), require("purr.chat.history"), require("purr.chat.prompt") }

return setmetatable({}, {
  __index = function(_, k)
    for _, m in ipairs(parts) do
      local v = m[k]
      if v ~= nil then return v end
    end
  end,
})
