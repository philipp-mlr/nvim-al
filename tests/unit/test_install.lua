local eq = MiniTest.expect.equality

local HOST = "Microsoft.Dynamics.Nav.EditorServices.Host.dll"
local PKG_URL =
  "https://marketplace.visualstudio.com/_apis/public/gallery/publishers/ms-dynamics-smb/vsextensions/al/%s/vspackage"

local orig_data, orig_home, orig_ext

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      package.loaded["nvim-al.install"] = nil
      package.loaded["nvim-al.toolchain"] = nil
      orig_data, orig_home, orig_ext =
        vim.env.XDG_DATA_HOME, vim.env.HOME, vim.env.NVIM_AL_EXTENSION
      local tmp = vim.fn.tempname()
      vim.env.XDG_DATA_HOME = tmp .. "/data"
      vim.env.HOME = tmp .. "/home"
      vim.env.NVIM_AL_EXTENSION = nil
    end,
    post_case = function()
      vim.env.XDG_DATA_HOME, vim.env.HOME, vim.env.NVIM_AL_EXTENSION =
        orig_data, orig_home, orig_ext
    end,
  },
})

local function version(v, prerelease)
  local props = { { key = "Microsoft.VisualStudio.Services.Branding.Theme", value = "dark" } }
  if prerelease then
    props[#props + 1] = { key = "Microsoft.VisualStudio.Code.PreRelease", value = "true" }
  end
  return { version = v, properties = props }
end

local RESPONSE = {
  results = {
    {
      extensions = {
        {
          versions = {
            version("30.0.2863738", true),
            version("30.0.2813176", true),
            version("18.1.2842859"),
          },
        },
      },
    },
  },
}

--- Write a usable extension (package.json + host) into dir.
local function write_ext(dir, v, opts)
  opts = opts or {}
  vim.fn.mkdir(dir .. "/bin", "p")
  vim.fn.writefile({ ('{ "name": "al", "version": "%s" }'):format(v) }, dir .. "/package.json")
  if not opts.no_host then
    vim.fn.writefile({}, dir .. "/bin/" .. HOST)
  end
end

local function arg_after(cmd, flag)
  for i, a in ipairs(cmd) do
    if a == flag then
      return cmd[i + 1]
    end
  end
end

--- Fake process runner: curl writes a dummy archive, unzip lays out extension/.
--- opts.curl_code / opts.curl_stderr: fail curl; opts.no_host: archive lacks the host.
local function fake_run(install, opts)
  opts = opts or {}
  local calls = {}
  install._run = function(cmd, cb)
    calls[#calls + 1] = cmd
    if cmd[1] == "curl" then
      if opts.curl_code then
        return cb(opts.curl_code, "", opts.curl_stderr or "")
      end
      local out = arg_after(cmd, "-o")
      if out then
        vim.fn.writefile({ "zip" }, out)
        return cb(0, "", "")
      end
      return cb(0, opts.query_body or vim.json.encode(RESPONSE), "")
    elseif cmd[1] == "unzip" then
      local dest = arg_after(cmd, "-d")
      local url = calls[#calls - 1][#calls[#calls - 1]]
      local v = url:match("/al/([^/]+)/vspackage$")
      write_ext(dest .. "/extension", v, { no_host = opts.no_host })
      return cb(0, "", "")
    end
    cb(127, "", "unexpected command " .. cmd[1])
  end
  return calls
end

local function entries(dir)
  local names = {}
  for name in vim.fs.dir(dir) do
    names[#names + 1] = name
  end
  table.sort(names)
  return names
end

--- Run an async fn(cb) to completion and return the callback's arguments.
local function await(fn)
  local res
  fn(function(...)
    res = { ... }
  end)
  vim.wait(2000, function()
    return res ~= nil
  end, 5)
  return unpack(res or {})
end

T["pick_latest: newest >= 30, keeps the pre-release flag"] = function()
  local install = require("nvim-al.install")
  eq(install.pick_latest(RESPONSE), { version = "30.0.2863738", prerelease = true })
end

T["pick_latest: nothing >= 30 gives nil"] = function()
  local install = require("nvim-al.install")
  local old = { results = { { extensions = { { versions = { version("18.1.2842859") } } } } } }
  eq(install.pick_latest(old), nil)
  eq(install.pick_latest({}), nil)
end

T["query: asks the Marketplace and picks the newest"] = function()
  local install = require("nvim-al.install")
  local calls = fake_run(install)
  local latest, err = await(install.query)
  eq(err, nil)
  eq(latest, { version = "30.0.2863738", prerelease = true })
  local cmd = calls[1]
  eq(cmd[1], "curl")
  eq(cmd[#cmd], "https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery")
  eq(vim.tbl_contains(cmd, "Accept: application/json;api-version=3.0-preview.1"), true)
end

T["query: curl failure is reported"] = function()
  local install = require("nvim-al.install")
  fake_run(install, { curl_code = 6, curl_stderr = "Could not resolve host" })
  local latest, err = await(install.query)
  eq(latest, nil)
  eq(err:find("Could not resolve host", 1, true) ~= nil, true)
end

T["query: non-JSON body is an error"] = function()
  local install = require("nvim-al.install")
  fake_run(install, { query_body = "<html>oops</html>" })
  local latest, err = await(install.query)
  eq(latest, nil)
  eq(err:find("Marketplace", 1, true) ~= nil, true)
end

T["fetch: unpacks into the version folder via a temp folder"] = function()
  local install = require("nvim-al.install")
  local tc = require("nvim-al.toolchain")
  local calls = fake_run(install)
  local ext, err = await(function(cb)
    install.fetch("30.0.2863738", cb)
  end)
  eq(err, nil)
  eq(ext.path, tc.install_dir() .. "/ms-dynamics-smb.al-30.0.2863738")
  eq(ext.version, "30.0.2863738")
  eq(calls[1][1], "curl")
  eq(calls[1][#calls[1]], PKG_URL:format("30.0.2863738"))
  eq(vim.tbl_contains(calls[1], "--fail"), true)
  eq(vim.tbl_contains(calls[1], "--compressed"), true)
  eq(calls[2][1], "unzip")
  eq(vim.tbl_contains(calls[2], "extension/*"), true)
  eq(entries(tc.install_dir()), { "ms-dynamics-smb.al-30.0.2863738" })
  eq(vim.uv.fs_stat(ext.path .. "/bin/" .. HOST) ~= nil, true)
end

T["fetch: curl --fail error leaves nothing behind"] = function()
  local install = require("nvim-al.install")
  fake_run(install, { curl_code = 22, curl_stderr = "The requested URL returned error: 404" })
  local ext, err = await(function(cb)
    install.fetch("99.0.0", cb)
  end)
  eq(ext, nil)
  eq(err, "version 99.0.0 could not be downloaded: The requested URL returned error: 404")
  eq(entries(require("nvim-al.toolchain").install_dir()), {})
end

T["fetch: archive without the host is rejected and removed"] = function()
  local install = require("nvim-al.install")
  fake_run(install, { no_host = true })
  local ext, err = await(function(cb)
    install.fetch("30.0.2863738", cb)
  end)
  eq(ext, nil)
  eq(err:find("missing EditorServices host", 1, true) ~= nil, true)
  eq(entries(require("nvim-al.toolchain").install_dir()), {})
end

T["installed: lists usable versions newest first"] = function()
  local install = require("nvim-al.install")
  local dir = require("nvim-al.toolchain").install_dir()
  write_ext(dir .. "/ms-dynamics-smb.al-30.0.1", "30.0.1")
  write_ext(dir .. "/ms-dynamics-smb.al-30.2.0", "30.2.0")
  write_ext(dir .. "/ms-dynamics-smb.al-30.3.0", "30.3.0", { no_host = true })
  local list = install.installed()
  eq(#list, 2)
  eq(list[1].version, "30.2.0")
  eq(list[2].version, "30.0.1")
end

-- command flows ------------------------------------------------------------

--- Stub the parts of the flow that touch the user or other modules.
--- Returns a state table: notes (messages), confirms (prompts), restarted.
local function flow(install, opts)
  opts = opts or {}
  local st = { notes = {}, confirms = {}, restarted = 0 }
  st.orig_notify, st.orig_exec = vim.notify, vim.fn.executable
  vim.notify = function(m, l)
    st.notes[#st.notes + 1] = { m, l or vim.log.levels.INFO }
  end
  vim.fn.executable = function(name)
    if opts.missing == name then
      return 0
    end
    return 1
  end
  local answers = opts.answers or { true, false }
  install._confirm = function(msg)
    st.confirms[#st.confirms + 1] = msg
    return table.remove(answers, 1) or false
  end
  local lsp = require("nvim-al.lsp")
  st.orig_in_use, st.orig_restart_all = lsp.extension_paths_in_use, lsp.restart_all
  lsp.extension_paths_in_use = function()
    return opts.in_use or {}
  end
  lsp.restart_all = function()
    st.restarted = st.restarted + 1
  end
  st.lsp = lsp
  return st
end

local function restore(st)
  vim.notify, vim.fn.executable = st.orig_notify, st.orig_exec
  st.lsp.extension_paths_in_use, st.lsp.restart_all = st.orig_in_use, st.orig_restart_all
end

--- Run install.install and wait until it stops producing messages.
local function run_install(install, version, opts)
  install.install(version, opts)
  vim.wait(2000, function()
    return not install._busy()
  end, 5)
end

local function joined(st)
  local out = {}
  for _, n in ipairs(st.notes) do
    out[#out + 1] = n[1]
  end
  return table.concat(out, "\n")
end

local function has(s, needle)
  return s:find(needle, 1, true) ~= nil
end

local function package_calls(calls)
  local n = 0
  for _, c in ipairs(calls) do
    if c[1] == "curl" and has(c[#c], "vspackage") then
      n = n + 1
    end
  end
  return n
end

T["install: latest, confirmed, unpacked, older versions removed"] = function()
  local install = require("nvim-al.install")
  local dir = require("nvim-al.toolchain").install_dir()
  write_ext(dir .. "/ms-dynamics-smb.al-30.0.1", "30.0.1")
  fake_run(install)
  local st = flow(install)
  local ok, err = pcall(run_install, install)
  restore(st)
  assert(ok, err)
  local msg = st.confirms[1]
  eq(has(msg, "Install AL extension 30.0.2863738 (pre-release)?"), true)
  eq(has(msg, "https://go.microsoft.com/fwlink/?linkid=852321"), true)
  eq(has(msg, "Target: " .. dir .. "/ms-dynamics-smb.al-30.0.2863738"), true)
  eq(entries(dir), { "ms-dynamics-smb.al-30.0.2863738" })
  eq(has(joined(st), "AL extension 30.0.2863738 installed"), true)
end

T["install: declined downloads nothing"] = function()
  local install = require("nvim-al.install")
  local calls = fake_run(install)
  local st = flow(install, { answers = { false } })
  local ok, err = pcall(run_install, install)
  restore(st)
  assert(ok, err)
  eq(package_calls(calls), 0)
  eq(has(joined(st), "cancelled"), true)
end

T["install: below 30 refused before any process runs"] = function()
  local install = require("nvim-al.install")
  local calls = fake_run(install)
  local st = flow(install)
  local ok, err = pcall(run_install, install, "29.0.1")
  restore(st)
  assert(ok, err)
  eq(#calls, 0)
  eq(has(joined(st), "needs AL extension 30.0 or newer"), true)
end

T["install: missing unzip named"] = function()
  local install = require("nvim-al.install")
  local calls = fake_run(install)
  local st = flow(install, { missing = "unzip" })
  local ok, err = pcall(run_install, install)
  restore(st)
  assert(ok, err)
  eq(#calls, 0)
  eq(has(joined(st), "unzip is required to install the AL extension"), true)
  eq(st.notes[1][2], vim.log.levels.ERROR)
end

T["install: second call while running is refused"] = function()
  local install = require("nvim-al.install")
  local calls = {}
  install._run = function(cmd)
    calls[#calls + 1] = cmd -- never calls back: the first run stays busy
  end
  local st = flow(install)
  install.install()
  install.install()
  restore(st)
  eq(#calls, 1)
  eq(has(joined(st), "an extension install is already running"), true)
end

T["install: download failure reported, nothing left"] = function()
  local install = require("nvim-al.install")
  local calls = fake_run(install)
  -- query works, the package download fails
  local run = install._run
  install._run = function(cmd, cb)
    if cmd[1] == "curl" and has(cmd[#cmd], "vspackage") then
      calls[#calls + 1] = cmd
      return cb(22, "", "The requested URL returned error: 404")
    end
    run(cmd, cb)
  end
  local st = flow(install)
  local ok, err = pcall(run_install, install, "30.0.2813176")
  restore(st)
  assert(ok, err)
  eq(
    has(joined(st), "AL extension install failed: version 30.0.2813176 could not be downloaded"),
    true
  )
  eq(entries(require("nvim-al.toolchain").install_dir()), {})
end

T["update: nothing installed points to install"] = function()
  local install = require("nvim-al.install")
  local calls = fake_run(install)
  local st = flow(install)
  local ok, err = pcall(run_install, install, nil, { update = true })
  restore(st)
  assert(ok, err)
  eq(#calls, 0)
  eq(has(joined(st), "no AL extension installed by nvim-al yet; run :AL extension install"), true)
end

T["update: up to date"] = function()
  local install = require("nvim-al.install")
  local dir = require("nvim-al.toolchain").install_dir()
  write_ext(dir .. "/ms-dynamics-smb.al-30.0.2863738", "30.0.2863738")
  local calls = fake_run(install)
  local st = flow(install)
  local ok, err = pcall(run_install, install, nil, { update = true })
  restore(st)
  assert(ok, err)
  eq(package_calls(calls), 0)
  eq(#st.confirms, 0)
  eq(has(joined(st), "AL extension 30.0.2863738 is up to date"), true)
end

T["update: confirm shows old → new"] = function()
  local install = require("nvim-al.install")
  local dir = require("nvim-al.toolchain").install_dir()
  write_ext(dir .. "/ms-dynamics-smb.al-30.0.1", "30.0.1")
  fake_run(install)
  local st = flow(install)
  local ok, err = pcall(run_install, install, nil, { update = true })
  restore(st)
  assert(ok, err)
  eq(has(st.confirms[1], "Update AL extension 30.0.1 → 30.0.2863738 (pre-release)?"), true)
end

T["install: already installed version stops"] = function()
  local install = require("nvim-al.install")
  local dir = require("nvim-al.toolchain").install_dir()
  write_ext(dir .. "/ms-dynamics-smb.al-30.0.1", "30.0.1")
  local calls = fake_run(install)
  local st = flow(install)
  local ok, err = pcall(run_install, install, "30.0.1")
  restore(st)
  assert(ok, err)
  eq(#calls, 0)
  eq(has(joined(st), "AL extension 30.0.1 is already installed"), true)
end

T["cleanup keeps a version in use"] = function()
  local install = require("nvim-al.install")
  local dir = require("nvim-al.toolchain").install_dir()
  write_ext(dir .. "/ms-dynamics-smb.al-30.0.1", "30.0.1")
  write_ext(dir .. "/ms-dynamics-smb.al-30.0.2", "30.0.2")
  fake_run(install)
  local st = flow(install, { in_use = { [dir .. "/ms-dynamics-smb.al-30.0.1"] = true } })
  local ok, err = pcall(run_install, install)
  restore(st)
  assert(ok, err)
  eq(entries(dir), { "ms-dynamics-smb.al-30.0.1", "ms-dynamics-smb.al-30.0.2863738" })
end

T["install: an extension_path override is reported"] = function()
  local install = require("nvim-al.install")
  local other = vim.fn.tempname() .. "/pinned"
  write_ext(other, "30.0.5")
  require("nvim-al").setup({ extension_path = other })
  fake_run(install)
  local st = flow(install)
  local ok, err = pcall(run_install, install)
  restore(st)
  require("nvim-al").setup({})
  assert(ok, err)
  eq(has(joined(st), "note: nvim-al keeps using " .. other .. " (extension_path)"), true)
  eq(#st.confirms, 1) -- no restart prompt
end

T["install: offers a restart when servers run"] = function()
  local install = require("nvim-al.install")
  fake_run(install)
  local st = flow(install, { answers = { true, true } })
  local lsp = require("nvim-al.lsp")
  local orig = lsp.running
  lsp.running = function()
    return true
  end
  local ok, err = pcall(run_install, install)
  lsp.running = orig
  restore(st)
  assert(ok, err)
  eq(st.confirms[2], "Restart AL servers now?")
  eq(st.restarted, 1)
end

T["status: extension in use and nvim-al installs"] = function()
  local install = require("nvim-al.install")
  local dir = require("nvim-al.toolchain").install_dir()
  write_ext(dir .. "/ms-dynamics-smb.al-30.0.1", "30.0.1")
  local lines = install.status()
  eq(lines[1], "in use:    30.0.1  " .. dir .. "/ms-dynamics-smb.al-30.0.1  (nvim-al)")
  eq(lines[2], "installed by nvim-al:")
  eq(lines[3], "  30.0.1  " .. dir .. "/ms-dynamics-smb.al-30.0.1")
end

T["install: an error mid-flow does not leave it stuck busy"] = function()
  local install = require("nvim-al.install")
  fake_run(install)
  local st = flow(install)
  install._confirm = function()
    error("Keyboard interrupt")
  end
  local ok, err = pcall(run_install, install)
  assert(ok, err)
  eq(install._busy(), false)
  eq(has(joined(st), "AL extension install failed:"), true)
  install._confirm = function()
    return false
  end
  st.notes = {}
  ok, err = pcall(run_install, install)
  restore(st)
  assert(ok, err)
  eq(has(joined(st), "already running"), false)
  eq(has(joined(st), "cancelled"), true)
end

T["install: a malformed version is refused before anything runs"] = function()
  local install = require("nvim-al.install")
  local calls = fake_run(install)
  local st = flow(install)
  for _, v in ipairs({ "30.0.1/../30.0.2", "v30.0.1", "30.0", "30.0.1 x" }) do
    local ok, err = pcall(run_install, install, v)
    assert(ok, err)
  end
  restore(st)
  eq(#calls, 0)
  eq(#st.confirms, 0)
  eq(has(joined(st), "not a version: 30.0.1/../30.0.2"), true)
end

T["fetch: stale temp folders of interrupted installs are removed"] = function()
  local install = require("nvim-al.install")
  local dir = require("nvim-al.toolchain").install_dir()
  write_ext(dir .. "/.tmp-30.0.1-1/extension", "30.0.1")
  fake_run(install)
  local ext, err = await(function(cb)
    install.fetch("30.0.2863738", cb)
  end)
  eq(err, nil)
  eq(ext.version, "30.0.2863738")
  eq(entries(dir), { "ms-dynamics-smb.al-30.0.2863738" })
end

T["fetch: a stalled download is aborted by curl"] = function()
  local install = require("nvim-al.install")
  local calls = fake_run(install)
  await(function(cb)
    install.fetch("30.0.2863738", cb)
  end)
  local cmd = table.concat(calls[1], " ")
  eq(has(cmd, "--connect-timeout 30"), true)
  eq(has(cmd, "--speed-limit 1024 --speed-time 60"), true)
end

T["install <version>: labelled pre-release from the Marketplace"] = function()
  local install = require("nvim-al.install")
  fake_run(install)
  local st = flow(install, { answers = { false } })
  local ok, err = pcall(run_install, install, "30.0.2813176")
  restore(st)
  assert(ok, err)
  eq(has(st.confirms[1], "Install AL extension 30.0.2813176 (pre-release)?"), true)
end

T["install <version>: a version the Marketplace does not list is refused"] = function()
  local install = require("nvim-al.install")
  local calls = fake_run(install)
  local st = flow(install)
  local ok, err = pcall(run_install, install, "30.9.9")
  restore(st)
  assert(ok, err)
  eq(package_calls(calls), 0)
  eq(#st.confirms, 0)
  eq(has(joined(st), "version 30.9.9 is not on the Marketplace"), true)
end

return T
