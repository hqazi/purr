-- `purr open [target]`: the shell opens Neovim with a review. No UI is started: --print shows the command, and a
-- stub nvim on PATH records what the wrapper really runs.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

describe("purr open", function()
  local function purr(args, env)
    local res = vim.system(vim.list_extend({ root .. "/bin/purr" }, args), { text = true, env = env }):wait()
    return res.code, res.stdout
  end

  it("--print shows the command for a PR, a branch and no target", function()
    assert.equal({ 0, 'nvim -c "Purr 123"\n' }, { purr({ "open", "--print", "123" }) })
    assert.equal({ 0, 'nvim -c "Purr feature/x --base main"\n' }, { purr({ "open", "--print", "feature/x", "--base", "main" }) })
    assert.equal({ 0, 'nvim -c "Purr "\n' }, { purr({ "open", "--print" }) })
  end)

  it("runs nvim -c 'Purr <target>' in the current directory", function()
    local bin = vim.fn.tempname()
    vim.fn.mkdir(bin, "p")
    vim.fn.writefile({ "#!/usr/bin/env bash", 'printf "%s\\n" "$@" > "' .. bin .. '/args"' }, bin .. "/nvim")
    vim.fn.setfperm(bin .. "/nvim", "rwxr-xr-x")
    local code = purr({ "open", "#12" }, { PATH = bin .. ":" .. vim.env.PATH })
    assert.equal(0, code)
    assert.equal({ "-c", "Purr #12" }, vim.fn.readfile(bin .. "/args"))
    vim.fn.delete(bin, "rf")
  end)

  it("the other commands still reach cli.lua", function()
    local code, out = purr({ "help" })
    assert.equal(0, code)
    assert.matches("purr open %[target%]", out)
  end)
end)
