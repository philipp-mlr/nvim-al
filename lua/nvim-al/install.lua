-- :AL extension: download the AL extension from the Visual Studio Marketplace
-- into nvim-al's own folder (toolchain.install_dir()), where discovery finds it.
-- Never runs on its own; every download is started and confirmed by the user.
local toolchain = require("nvim-al.toolchain")
local util = require("nvim-al.util")

local M = {}

local QUERY_URL = "https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery"
local PKG_URL =
  "https://marketplace.visualstudio.com/_apis/public/gallery/publishers/ms-dynamics-smb/vsextensions/al/%s/vspackage"
local QUERY_BODY =
  '{"filters":[{"criteria":[{"filterType":7,"value":"ms-dynamics-smb.al"}]}],"flags":17}'
local PRERELEASE = "Microsoft.VisualStudio.Code.PreRelease"
local PREFIX = "ms-dynamics-smb.al-"
local LICENSE_URL = "https://go.microsoft.com/fwlink/?linkid=852321"

local busy = false

---@alias nvim_al.MarketVersion {version: string, prerelease: boolean}

--- Run a process; cb(code, stdout, stderr) on the main loop. Replaced in tests.
---@param cmd string[]
---@param cb fun(code: integer, stdout: string, stderr: string)
function M._run(cmd, cb)
  local ok, err = pcall(vim.system, cmd, { text = true }, function(res)
    vim.schedule(function()
      cb(res.code, res.stdout or "", res.stderr or "")
    end)
  end)
  if not ok then
    vim.schedule(function()
      cb(-1, "", ("%s not available: %s"):format(cmd[1], tostring(err)))
    end)
  end
end

local function major(v)
  return tonumber(tostring(v):match("^(%d+)")) or 0
end

--- Newest version >= MIN_MAJOR in a decoded extensionquery response, or the
--- exact version `want` when given.
---@param response table
---@param want? string
---@return nvim_al.MarketVersion|nil
function M.pick_latest(response, want)
  local ok, versions = pcall(function()
    return response.results[1].extensions[1].versions
  end)
  if not ok or type(versions) ~= "table" then
    return nil
  end
  local best
  for _, v in ipairs(versions) do
    local usable = type(v.version) == "string"
      and major(v.version) >= toolchain.MIN_MAJOR
      and (want == nil or v.version == want)
    if usable then
      if not best or toolchain.newer(v.version, best.version) then
        local pre = false
        for _, p in ipairs(v.properties or {}) do
          if p.key == PRERELEASE and p.value == "true" then
            pre = true
          end
        end
        best = { version = v.version, prerelease = pre }
      end
    end
  end
  return best
end

--- Ask the Marketplace for the newest usable version, or for `want`.
---@param cb fun(latest: nvim_al.MarketVersion|nil, err: string|nil)
---@param want? string exact version
function M.query(cb, want)
  M._run({
    "curl",
    "--fail",
    "--silent",
    "--show-error",
    "--compressed",
    "--max-time",
    "30",
    "-X",
    "POST",
    "-H",
    "Content-Type: application/json",
    "-H",
    "Accept: application/json;api-version=3.0-preview.1",
    "--data",
    QUERY_BODY,
    QUERY_URL,
  }, function(code, out, err)
    if code ~= 0 then
      return cb(
        nil,
        "Marketplace query failed: " .. vim.trim(err ~= "" and err or ("curl exit " .. code))
      )
    end
    local ok, decoded = pcall(vim.json.decode, out)
    if not ok or type(decoded) ~= "table" then
      return cb(nil, "Marketplace answered with something that is not JSON")
    end
    local latest = M.pick_latest(decoded, want)
    if not latest and want then
      return cb(nil, ("version %s is not on the Marketplace"):format(want))
    elseif not latest then
      return cb(nil, ("no AL extension >= %d.0 on the Marketplace"):format(toolchain.MIN_MAJOR))
    end
    cb(latest, nil)
  end)
end

--- Download and unpack one version into install_dir()/ms-dynamics-smb.al-<version>.
--- Works in a temp folder that discovery ignores; failures leave nothing behind.
---@param version string
---@param cb fun(ext: nvim_al.Extension|nil, err: string|nil)
function M.fetch(version, cb)
  local root = toolchain.install_dir()
  vim.fn.mkdir(root, "p")
  -- leftovers of interrupted installs (only one install runs per session)
  for _, old in ipairs(vim.fn.glob(root .. "/.tmp-*", false, true)) do
    vim.fn.delete(old, "rf")
  end
  local tmp = ("%s/.tmp-%s-%d"):format(root, version, vim.uv.os_getpid())
  vim.fn.mkdir(tmp, "p")
  local function fail(msg)
    vim.fn.delete(tmp, "rf")
    cb(nil, msg)
  end
  local vsix = tmp .. "/al.vsix"
  M._run({
    "curl",
    "--fail",
    "--location",
    "--compressed",
    "--silent",
    "--show-error",
    -- abort a stalled transfer, not a slow one
    "--connect-timeout",
    "30",
    "--speed-limit",
    "1024",
    "--speed-time",
    "60",
    "-o",
    vsix,
    PKG_URL:format(version),
  }, function(code, _, err)
    if code ~= 0 then
      return fail(
        ("version %s could not be downloaded: %s"):format(
          version,
          vim.trim(err ~= "" and err or ("curl exit " .. code))
        )
      )
    end
    M._run({ "unzip", "-q", "-o", vsix, "extension/*", "-d", tmp }, function(ucode, _, uerr)
      if ucode ~= 0 then
        return fail(
          "unpacking failed: " .. vim.trim(uerr ~= "" and uerr or ("unzip exit " .. ucode))
        )
      end
      local ext, reason = toolchain.inspect(tmp .. "/extension")
      if not ext then
        return fail("downloaded extension is not usable: " .. tostring(reason))
      end
      local target = root .. "/" .. PREFIX .. version
      vim.fn.delete(target, "rf")
      local ok, rerr = vim.uv.fs_rename(tmp .. "/extension", target)
      if not ok then
        return fail("could not move the extension into place: " .. tostring(rerr))
      end
      vim.fn.delete(tmp, "rf")
      local final, freason = toolchain.inspect(target)
      if not final then
        return cb(nil, "installed extension is not usable: " .. tostring(freason))
      end
      final.source = "nvim-al"
      cb(final, nil)
    end)
  end)
end

--- Usable extensions in nvim-al's folder, newest first.
---@return nvim_al.Extension[]
function M.installed()
  local list = {}
  for _, dir in ipairs(vim.fn.glob(toolchain.install_dir() .. "/" .. PREFIX .. "*", false, true)) do
    local ext = toolchain.inspect(dir)
    if ext then
      ext.source = "nvim-al"
      list[#list + 1] = ext
    end
  end
  table.sort(list, function(a, b)
    return toolchain.newer(a.version, b.version)
  end)
  return list
end

--- Yes/no prompt. Replaced in tests.
---@param msg string
---@return boolean
function M._confirm(msg)
  return vim.fn.confirm(msg, "&Yes\n&No", 2) == 1
end

--- True while an install or update runs.
---@return boolean
function M._busy()
  return busy
end

--- Remove older versions from nvim-al's folder, except `keep` and any version
--- a running server still uses (removed on the next install).
---@param keep string
function M.cleanup(keep)
  local in_use = require("nvim-al.lsp").extension_paths_in_use()
  keep = util.normalize(keep)
  for _, dir in ipairs(vim.fn.glob(toolchain.install_dir() .. "/" .. PREFIX .. "*", false, true)) do
    dir = util.normalize(dir)
    if dir ~= keep and not in_use[dir] then
      vim.fn.delete(dir, "rf")
    end
  end
end

local function label(v)
  return v.version .. (v.prerelease and " (pre-release)" or "")
end

--- After a successful fetch: clean up, report, offer a restart.
local function finish(ext)
  M.cleanup(ext.path)
  util.notify(("AL extension %s installed"):format(ext.version))
  local used = toolchain.find_extension(require("nvim-al").config())
  if used and util.normalize(used.path) ~= util.normalize(ext.path) then
    return util.notify(("note: nvim-al keeps using %s (%s)"):format(used.path, used.source))
  end
  local lsp = require("nvim-al.lsp")
  if lsp.running() and M._confirm("Restart AL servers now?") then
    lsp.restart_all()
  end
end

--- :AL extension install [version] and :AL extension update.
---@param version string|nil exact version; nil = newest on the Marketplace
---@param opts {update: boolean}|nil
function M.install(version, opts)
  opts = opts or {}
  local function err(msg)
    util.notify(msg, vim.log.levels.ERROR)
  end
  if busy then
    return util.notify("an extension install is already running", vim.log.levels.WARN)
  end
  if version and not version:match("^%d+%.%d+%.%d+$") then
    return err(("not a version: %s (expected e.g. 30.0.2863738)"):format(version))
  end
  if version and major(version) < toolchain.MIN_MAJOR then
    return err(("nvim-al needs AL extension %d.0 or newer"):format(toolchain.MIN_MAJOR))
  end
  for _, tool in ipairs({ "curl", "unzip" }) do
    if vim.fn.executable(tool) ~= 1 then
      return err(tool .. " is required to install the AL extension")
    end
  end
  local have = M.installed()
  if opts.update and #have == 0 then
    return util.notify("no AL extension installed by nvim-al yet; run :AL extension install")
  end

  busy = true
  local function done(msg, level)
    busy = false
    if msg then
      util.notify(msg, level)
    end
  end

  -- an error anywhere in the flow must not leave `busy` set for the session
  local function guarded(fn)
    return function(...)
      local ok, e = pcall(fn, ...)
      if not ok then
        done("AL extension install failed: " .. tostring(e), vim.log.levels.ERROR)
      end
    end
  end

  local proceed = guarded(function(target)
    for _, e in ipairs(have) do
      if e.version == target.version then
        return done(
          ("AL extension %s is %s"):format(
            target.version,
            opts.update and "up to date" or "already installed"
          )
        )
      end
    end
    if opts.update and not toolchain.newer(target.version, have[1].version) then
      return done(("AL extension %s is up to date"):format(have[1].version))
    end
    local dest = toolchain.install_dir() .. "/" .. PREFIX .. target.version
    local question = opts.update
        and ("Update AL extension %s → %s?"):format(have[1].version, label(target))
      or ("Install AL extension %s?"):format(label(target))
    local msg = table.concat({
      question,
      "It is downloaded from the Visual Studio Marketplace and is Microsoft software under Microsoft's licence terms:",
      LICENSE_URL,
      "Target: " .. dest,
    }, "\n")
    if not M._confirm(msg) then
      return done("cancelled")
    end
    util.notify(("downloading AL extension %s..."):format(target.version))
    M.fetch(
      target.version,
      guarded(function(ext, ferr)
        if not ext then
          return done("AL extension install failed: " .. ferr, vim.log.levels.ERROR)
        end
        done()
        finish(ext)
      end)
    )
  end)

  -- an explicit version that is already here needs no Marketplace round trip
  for _, e in ipairs(have) do
    if version and e.version == version then
      return proceed({ version = version, prerelease = false })
    end
  end
  -- the query also tells whether an explicit version exists and is a pre-release
  M.query(
    guarded(function(latest, qerr)
      if not latest then
        return done(qerr, vim.log.levels.ERROR)
      end
      proceed(latest)
    end),
    version
  )
end

--- Lines for :AL extension.
---@return string[]
function M.status()
  local lines = {}
  local ext, ferr = toolchain.find_extension(require("nvim-al").config())
  if ext then
    lines[1] = ("in use:    %s  %s  (%s)"):format(ext.version, ext.path, ext.source)
  else
    lines[1] = ("in use:    none (%s)"):format(ferr)
  end
  lines[#lines + 1] = "installed by nvim-al:"
  local have = M.installed()
  if #have == 0 then
    lines[#lines + 1] = "  none"
  end
  for _, e in ipairs(have) do
    lines[#lines + 1] = ("  %s  %s"):format(e.version, e.path)
  end
  return lines
end

return M
