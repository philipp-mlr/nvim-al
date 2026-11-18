local eq = MiniTest.expect.equality

local HOST = "Microsoft.Dynamics.Nav.EditorServices.Host.dll"
local orig = {}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      for _, m in ipairs({ "nvim-al.health", "nvim-al.toolchain" }) do
        package.loaded[m] = nil
      end
      orig.data, orig.home, orig.ext =
        vim.env.XDG_DATA_HOME, vim.env.HOME, vim.env.NVIM_AL_EXTENSION
      orig.health, orig.exec = vim.health, vim.fn.executable
      local tmp = vim.fn.tempname()
      vim.env.XDG_DATA_HOME = tmp .. "/data"
      vim.env.HOME = tmp .. "/home"
      vim.env.NVIM_AL_EXTENSION = nil
    end,
    post_case = function()
      vim.env.XDG_DATA_HOME, vim.env.HOME, vim.env.NVIM_AL_EXTENSION =
        orig.data, orig.home, orig.ext
      vim.health, vim.fn.executable = orig.health, orig.exec
      require("nvim-al").setup({})
    end,
  },
})

local function write_ext(dir, v)
  vim.fn.mkdir(dir .. "/bin", "p")
  vim.fn.writefile({ ('{ "name": "al", "version": "%s" }'):format(v) }, dir .. "/package.json")
  vim.fn.writefile({}, dir .. "/bin/" .. HOST)
end

--- Run the health check with vim.health captured; `unzip` present or not.
--- Returns lines like "ok: ...", "error: ...", "info: ...".
local function check(opts)
  opts = opts or {}
  local out = {}
  local function rec(kind)
    return function(msg)
      out[#out + 1] = kind .. ": " .. msg
    end
  end
  vim.health = {
    start = rec("start"),
    ok = rec("ok"),
    error = rec("error"),
    info = rec("info"),
    warn = rec("warn"),
  }
  vim.fn.executable = function(name)
    if name == "unzip" then
      return opts.unzip and 1 or 0
    end
    return orig.exec(name)
  end
  require("nvim-al.health").check()
  vim.health, vim.fn.executable = orig.health, orig.exec
  return table.concat(out, "\n")
end

local function has(s, needle)
  return s:find(needle, 1, true) ~= nil
end

T["found extension shows where it came from"] = function()
  local dir = require("nvim-al.toolchain").install_dir() .. "/ms-dynamics-smb.al-30.0.1"
  write_ext(dir, "30.0.1")
  local out = check({ unzip = true })
  eq(has(out, "ok: AL extension 30.0.1 at " .. dir .. " (nvim-al)"), true)
  eq(has(out, "ok: unzip found"), true)
end

T["nothing found suggests :AL extension install"] = function()
  local out = check()
  eq(has(out, "error: no AL extension >= 30.0 found"), true)
  eq(has(out, "info: install it with :AL extension install"), true)
  eq(has(out, "info: unzip not found (needed only for :AL extension install)"), true)
end

T["a broken extension_path does not suggest installing"] = function()
  require("nvim-al").setup({ extension_path = vim.fn.tempname() })
  local out = check({ unzip = true })
  eq(has(out, "is not usable"), true)
  eq(has(out, ":AL extension install"), false)
end

return T
