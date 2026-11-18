# `:AL extension` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `:AL extension`, `:AL extension install [version]` and `:AL extension update` download the AL extension from the VS Marketplace into nvim-al's data folder, where discovery finds it.

**Architecture:** One new module `lua/nvim-al/install.lua` (Marketplace query, download, unpack, cleanup, the three command flows). `toolchain.lua` adds nvim-al's folder to its search dirs and reports where an extension came from. `commands.lua` gets the `extension` subcommand, `health.lua` a hint. All process calls go through one stubbable function so tests never touch the network.

**Tech Stack:** Lua, Neovim ≥ 0.11 (`vim.system`, `vim.fs`, `vim.uv`, `vim.json`), `curl`, `unzip`, mini.test.

**Spec:** `docs/specs/2026-11-18-extension-install-design.md`. Read it before starting.

## Global Constraints

- Nothing is downloaded without an explicit command and a confirmation. No network access at startup, in discovery or in `:checkhealth`.
- Minimum version: major ≥ 30 (`MIN_MAJOR` in `toolchain.lua`; reuse it, don't copy it).
- Pre-release versions are allowed; the pre-release flag is the version property `Microsoft.VisualStudio.Code.PreRelease` with value `"true"`.
- Install folder: `vim.fn.stdpath("data") .. "/nvim-al/extensions"`; each version in `ms-dynamics-smb.al-<version>/` holding the contents of the vsix's `extension/` folder.
- Marketplace query: `POST https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery`, headers `Content-Type: application/json` and `Accept: application/json;api-version=3.0-preview.1`, body `{"filters":[{"criteria":[{"filterType":7,"value":"ms-dynamics-smb.al"}]}],"flags":17}`. Versions are at `results[1].extensions[1].versions[]` (`version`, `properties[]`).
- Download URL: `https://marketplace.visualstudio.com/_apis/public/gallery/publishers/ms-dynamics-smb/vsextensions/al/<version>/vspackage`, fetched with `curl --fail --location --compressed --silent --show-error -o <file>`.
- Licence link shown before every download: `https://go.microsoft.com/fwlink/?linkid=852321`.
- Only nvim-al's own folder is ever written to or cleaned. VS Code folders are read-only to us.
- `extension_path` and `$NVIM_AL_EXTENSION` keep priority over all search dirs.
- Formatting: stylua (column width 100, 2-space indent). Commit messages: Conventional Commits. Commits are deferred: Philipp commits at the end; tasks stage but do not commit.

## Review Focus

1. **No network or a Marketplace error** (curl exit ≠ 0, HTTP error, non-JSON body): one error naming the cause, nothing created on disk. Test in Task 2 (`query` error) and Task 3 (`install` reports it).
2. **A version that doesn't exist or is < 30** (`:AL extension install 29.0.1`, `install 99.0.0`): < 30 refused before any download; an unknown version fails on `curl --fail` with `version <v> could not be downloaded`, temp folder removed. Test in Task 3.
3. **`unzip` or `curl` missing**: checked before the confirmation prompt; error names the missing tool. Test in Task 3.
4. **Running the command again while one is in progress**: the second call says `an extension install is already running` and does nothing. Test in Task 3.
5. **A download interrupted halfway or an archive without the host DLL**: the temp folder never matches the discovery glob and is removed; discovery keeps using the previous version. Test in Task 2.

---

## File Structure

```text
lua/nvim-al/install.lua      new: Marketplace, download/unpack, cleanup, command flows
lua/nvim-al/toolchain.lua    search dirs + `source` field, export `inspect`
lua/nvim-al/commands.lua     `extension` subcommand
lua/nvim-al/lsp.lua          `restart_all()`, `extension_paths_in_use()`
lua/nvim-al/health.lua       hint + unzip check + source
plugin/nvim-al.lua           :AL desc string
tests/unit/test_install.lua  new
tests/unit/test_toolchain.lua, tests/unit/test_commands.lua
README.md, doc/nvim-al.txt, CHANGELOG.md
```

Tests isolate the data folder by setting `vim.env.XDG_DATA_HOME` to a temp dir in `pre_case` (Neovim's `stdpath("data")` follows it at runtime: `$XDG_DATA_HOME/nvim`).

---

### Task 1: Discovery knows nvim-al's folder

**Files:**
- Modify: `lua/nvim-al/toolchain.lua`
- Test: `tests/unit/test_toolchain.lua`

**Interfaces:**
- Produces:
  - `toolchain.install_dir() -> string` — `stdpath("data") .. "/nvim-al/extensions"` (lives in toolchain so discovery doesn't depend on install.lua).
  - `toolchain.inspect(dir: string) -> nvim_al.Extension|nil, reason|nil` — the existing local `inspect`, exported.
  - `toolchain.MIN_MAJOR` — exported constant (30).
  - `nvim_al.Extension` gains `source: "extension_path"|"env"|"vscode"|"nvim-al"`.
  - `toolchain.newer(a: string, b: string) -> boolean` — exported.

- [ ] **Step 1: Write failing tests** in `test_toolchain.lua` (reuse `fake_ext`, `with_home`; set `vim.env.XDG_DATA_HOME` to a temp dir inside the test and restore it):
  - `"nvim-al's folder is searched; newest wins across folders"`: `fake_ext(home.."/.vscode/extensions","30.0.1")`, `fake_ext(<data>/nvim/nvim-al/extensions,"30.1.0")` → `found.version == "30.1.0"`, `found.source == "nvim-al"`; with the versions swapped → `"30.0.1"`, `source == "vscode"`.
  - `"extension_path beats nvim-al's folder"`: nvim-al folder has 31.0.0, `extension_path` points at a 30.0.1 → `found.version == "30.0.1"`, `source == "extension_path"`.
  - `"$NVIM_AL_EXTENSION reports source env"`.
  - `"temp folders are ignored"`: a usable extension in `<install_dir>/.tmp-30.2.0-1` is not found.
- [ ] **Step 2: Run** `scripts/test tests/unit/test_toolchain.lua` — expect the new cases to FAIL.
- [ ] **Step 3: Implement.** Append `M.install_dir()` to `search_dirs()`; set `source` on the returned extension (`explicit` from `cfg.extension_path` → `"extension_path"`, from env → `"env"`; search dir equal to `install_dir()` → `"nvim-al"`, else `"vscode"`). Export `inspect`, `newer`, `MIN_MAJOR`.
- [ ] **Step 4: Run** `scripts/test tests/unit/test_toolchain.lua` — PASS. Then `scripts/test` — only the two known signing failures in `test_build.lua` (see Notes).
- [ ] **Step 5: Stage** `git add lua/nvim-al/toolchain.lua tests/unit/test_toolchain.lua`

---

### Task 2: Marketplace query, download and unpack

**Files:**
- Create: `lua/nvim-al/install.lua`
- Test: `tests/unit/test_install.lua`

**Interfaces:**
- Consumes: `toolchain.install_dir`, `toolchain.inspect`, `toolchain.newer`, `toolchain.MIN_MAJOR`.
- Produces:
  - `install._run(cmd: string[], cb: fun(code: integer, stdout: string, stderr: string))` — wraps `vim.system(cmd, {text=true}, ...)`, calls `cb` via `vim.schedule`; `pcall`s `vim.system` and reports `code = -1, stderr = "<cmd[1]> not available"` when the binary is missing. Tests replace it.
  - `install.pick_latest(response: table) -> {version: string, prerelease: boolean}|nil` — newest version with major ≥ `MIN_MAJOR` from a decoded query response.
  - `install.query(cb: fun(latest: {version, prerelease}|nil, err: string|nil))` — runs curl with the query from Global Constraints, decodes with `vim.json.decode` in `pcall`.
  - `install.fetch(version: string, cb: fun(ext: nvim_al.Extension|nil, err: string|nil))` — downloads and unpacks into `install_dir()/ms-dynamics-smb.al-<version>`.
  - `install.installed() -> nvim_al.Extension[]` — usable extensions in `install_dir()`, newest first.

- [ ] **Step 1: Write failing tests** in `tests/unit/test_install.lua`. Fixture: a decoded response table with versions `30.0.2863738` (pre-release), `30.0.2813176` (pre-release), `18.1.2842859` (stable).
  - `"pick_latest: newest >= 30, keeps the pre-release flag"` → `{ version = "30.0.2863738", prerelease = true }`.
  - `"pick_latest: nothing >= 30 gives nil"` (only 18.x) and malformed input (`{}`) gives nil.
  - `"query: curl failure is reported"`: `_run` stub returns `code = 7, stderr = "Could not resolve host"` → `err` contains `Could not resolve host`.
  - `"query: non-JSON body is an error"` → `err` contains `Marketplace`.
  - `"fetch: unpacks into the version folder via a temp folder"`: `_run` stub records commands; for `curl` it writes a dummy file at the `-o` path; for `unzip` it creates `<-d dir>/extension/package.json` (`version` = requested) and `<-d dir>/extension/bin/Microsoft.Dynamics.Nav.EditorServices.Host.dll`. Assert: the curl URL equals the Global Constraints URL for the version; the unzip command extracts only `extension/*`; result `ext.path == install_dir().."/ms-dynamics-smb.al-30.0.2863738"`; no `.tmp-*` entry remains in `install_dir()`.
  - `"fetch: curl --fail error leaves nothing behind"` → err `version 99.0.0 could not be downloaded: <stderr>`; `install_dir()` has no entries.
  - `"fetch: archive without the host is rejected and removed"` → err contains `missing EditorServices host`; no entries.
  - `"installed: lists usable versions newest first"`.
- [ ] **Step 2: Run** `scripts/test tests/unit/test_install.lua` — FAIL (module missing).
- [ ] **Step 3: Implement** `install.lua` with the interfaces above. `fetch`: `mkdir -p install_dir()`; temp dir `install_dir().."/.tmp-<version>-"..vim.uv.os_getpid()` (removed first if present); curl to `<tmp>/al.vsix`; `unzip -q -o <tmp>/al.vsix "extension/*" -d <tmp>`; `toolchain.inspect(<tmp>/extension)`; on success remove an existing target folder of the same version, `vim.uv.fs_rename(<tmp>/extension, target)`, then delete `<tmp>`; on any failure `vim.fn.delete(tmp, "rf")`.
- [ ] **Step 4: Run** `scripts/test tests/unit/test_install.lua` — PASS.
- [ ] **Step 5: Stage** `git add lua/nvim-al/install.lua tests/unit/test_install.lua`

---

### Task 3: Command flows, cleanup, restart

**Files:**
- Modify: `lua/nvim-al/install.lua`, `lua/nvim-al/lsp.lua`, `lua/nvim-al/commands.lua`, `plugin/nvim-al.lua`
- Test: `tests/unit/test_install.lua`, `tests/unit/test_commands.lua`

**Interfaces:**
- Consumes: Task 2's `query`, `fetch`, `installed`, `_run`; Task 1's `find_extension(...).source`.
- Produces:
  - `lsp.extension_paths_in_use() -> table<string, true>` — for each client named `lsp.NAME`, the extension root derived from `client.config.cmd[2]` (`…/bin/<HOST>` → strip two path components).
  - `lsp.restart_all()` — `M.restart(key)` for each distinct `_nvim_al_key`.
  - `install._confirm(msg: string) -> boolean` — `vim.fn.confirm(msg, "&Yes\n&No", 2) == 1`; tests replace it.
  - `install.install(version: string|nil, opts: {update: boolean}|nil)` — the install/update flow.
  - `install.status() -> string[]` — lines for `:AL extension`.
  - `install.cleanup(keep: string)` — remove every folder in `install_dir()` matching `ms-dynamics-smb.al-*` except `keep` and paths in `lsp.extension_paths_in_use()`.

Flow of `install.install(version, opts)`, in this order:
1. If a run is in progress → notify `an extension install is already running`, return.
2. `version` given and major < `MIN_MAJOR` → error `nvim-al needs AL extension 30.0 or newer`, return.
3. `curl` or `unzip` not executable (`vim.fn.executable`) → error `<tool> is required to install the AL extension`, return.
4. `opts.update` and `installed()` is empty → notify `no AL extension installed by nvim-al yet; run :AL extension install`, return.
5. No `version` → `query`; on error notify it, return.
6. Target version already in `installed()` → notify `AL extension <v> is up to date` (update) or `AL extension <v> is already installed` (install), return.
7. `_confirm` with these lines (exact copy):
   ```text
   Install AL extension <v>[ (pre-release)]?            -- update: "Update AL extension <old> → <v>[ (pre-release)]?"
   It is downloaded from the Visual Studio Marketplace and is Microsoft software under Microsoft's licence terms:
   https://go.microsoft.com/fwlink/?linkid=852321
   Target: <install_dir()>/ms-dynamics-smb.al-<v>
   ```
   No → notify `cancelled`, return.
8. Notify `downloading AL extension <v>...`; `fetch`; on error notify `AL extension install failed: <err>` (ERROR), return.
9. `cleanup(ext.path)`; notify `AL extension <v> installed`.
10. If `find_extension(cfg).path ~= ext.path` (an `extension_path`/env override or a newer VS Code copy wins) → notify `note: nvim-al keeps using <path> (<source>)`.
11. Else, if any nvim-al client runs, `_confirm("Restart AL servers now?")` → `lsp.restart_all()`.

`status()` lines: `in use:    <version>  <path>  (<source>)` or `in use:    none (<err>)`; then `installed by nvim-al:` and one `  <version>  <path>` per `installed()` entry, or `  none`.

- [ ] **Step 1: Write failing tests** (stub `_run`, `_confirm`, `vim.notify`; capture notifications):
  - `"install: latest, confirmed, unpacked, older versions removed"`: install dir holds 30.0.1; query stub returns 30.0.2863738 pre-release → confirm message contains `30.0.2863738 (pre-release)`, the licence link and the target path; afterwards only `ms-dynamics-smb.al-30.0.2863738` remains.
  - `"install: declined downloads nothing"` → no curl call for `vspackage`.
  - `"install: below 30 refused before any process runs"` (`install("29.0.1")`) → `_run` never called.
  - `"install: missing unzip named"` (stub `vim.fn.executable` to return 0 for `unzip`) → error mentions `unzip`, `_run` never called.
  - `"install: second call while running is refused"`: `_run` stub that never calls back; second `install()` notifies `already running`.
  - `"install: download failure reported, nothing left"`.
  - `"update: nothing installed points to install"`, `"update: up to date"`, `"update: confirm shows old → new"` (`30.0.1 → 30.0.2863738`).
  - `"cleanup keeps a version in use"`: stub `lsp.extension_paths_in_use` to return 30.0.1's path → 30.0.1 stays.
  - `"install: an extension_path override is reported"`.
  - `test_commands.lua`: `names()` includes `"extension"`; `c.complete("", "AL extension ", 13) == { "install", "update" }`.
- [ ] **Step 2: Run** `scripts/test tests/unit/test_install.lua tests/unit/test_commands.lua` — FAIL.
- [ ] **Step 3: Implement** the flow, `status`, `cleanup`, the two `lsp.lua` functions, and the `extension` subcommand in `commands.lua`: no argument → open `status()` lines in a scratch split like `info()` does; `install [version]` → `install.install(args[2])`; `update` → `install.install(nil, { update = true })`; anything else → error listing `install, update`. Add `extension [install [version]|update]` to the `desc` in `plugin/nvim-al.lua`.
- [ ] **Step 4: Run** `scripts/test` — all pass except the two known signing failures.
- [ ] **Step 5: Manual check** (network): `XDG_DATA_HOME=$(mktemp -d) nvim --clean -u NONE --cmd "set rtp^=$PWD" -c "runtime plugin/nvim-al.lua" -c "AL extension install"`, confirm, wait; then `:AL extension` lists `30.0.2863738 … (nvim-al)`. Run `:AL extension update` → `up to date`.
- [ ] **Step 6: Stage** the changed files.

---

### Task 4: Health check and docs

**Files:**
- Modify: `lua/nvim-al/health.lua`, `README.md`, `doc/nvim-al.txt`, `CHANGELOG.md`

**Interfaces:**
- Consumes: `find_extension(...).source`, `toolchain.install_dir()`.

- [ ] **Step 1: Health.** When found: `AL extension <v> at <path> (<source>)`. When not found: `h.error(err)` plus `h.info("install it with :AL extension install")`. Add `unzip` check: `h.ok("unzip found")`, else `h.info("unzip not found (needed only for :AL extension install)")`.
- [ ] **Step 2: Docs.**
  - README Requirements: the AL extension line gains "or installed with `:AL extension install`"; `unzip` listed as optional, for that command.
  - README: new section "Linux and WSL without VS Code" after Install: `sudo apt install aspnetcore-runtime-10.0 unzip`, then `:AL extension install`, update with `:AL extension update`, show with `:AL extension`; one paragraph on the licence (download from the Marketplace, Microsoft's terms, confirmation first, nvim-al redistributes nothing) and that `extension_path` still wins.
  - README Commands table: rows for `:AL extension`, `:AL extension install [version]`, `:AL extension update`.
  - README "setup() is optional" paragraph: discovery now also looks in `stdpath("data")/nvim-al/extensions`.
  - `doc/nvim-al.txt` COMMANDS: the three commands in the existing column style; mention the folder where discovery is described.
  - `CHANGELOG.md`: new `## Unreleased` entry at the top describing the commands for machines without VS Code.
- [ ] **Step 3: Run** `scripts/test` — as before; `nvim --headless -c "helptags doc" -c q` reports no errors.
- [ ] **Step 4: Stage** the changed files.

---

## Notes

- Two tests in `tests/unit/test_build.lua` currently fail on this machine because they run `git commit` with the global signing config and the YubiKey agent is unavailable ("Couldn't find key in agent?"). Unrelated to this plan; treat them as the baseline.
- Commits are deferred to Philipp (see Global Constraints).
