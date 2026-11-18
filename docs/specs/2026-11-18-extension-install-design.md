# `:AL extension`: install and update the AL extension

Status: draft, 2026-11-18

## Intent

A colleague wants to use nvim-al on Ubuntu under WSL, with no VS Code and no
Windows drive mounted. Today nvim-al only finds an AL extension that VS Code
installed, or one the user unzipped by hand and pointed `extension_path` at.
`:AL extension install` gets such a user running without the manual step, and
`:AL extension update` keeps them current.

The extension has one build for all platforms. Its language server is a `.dll`
that runs on `dotnet`, so a Marketplace download works on Linux as long as
.NET 10 with ASP.NET Core is installed.

## Goals

- Install the newest AL extension (30 or newer), or a given version, from
  inside Neovim.
- An obvious update path.
- Nothing changes for users who set `extension_path` (the Nix setup) or who
  have VS Code installed.

## Non-goals

- Automatic installs or updates, or update checks at startup. nvim-al never
  contacts the Marketplace unless the user runs a command.
- Installing .NET or `unzip`.
- Searching a mounted Windows VS Code folder from WSL (`/mnt/c/...`).
- Bundling, mirroring or redistributing Microsoft binaries.

## Anti-goals

- Downloading without the user seeing the licence and agreeing.
- A failed or interrupted download leaving a broken extension that discovery
  then picks up.

## Licence

The Visual Studio Marketplace terms allow installing offerings only "with
In-Scope Products and Services". Fetching the extension for Neovim is a grey
area, the same one the flake's `mkAlExtension` is in. To keep it as clean as
we can: the user starts every download, sees the licence link and confirms
before anything is fetched, and the binaries come straight from the
Marketplace to the user's machine.

## Approaches

1. **`:AL extension install`, download from the Marketplace** (chosen). Works
   on any machine with network access and `curl`/`unzip`.
2. **Also search the Windows VS Code folder from WSL.** Smallest change and
   nothing is downloaded, but only helps people with VS Code on Windows, and
   loading through `/mnt/c` is slow. The colleague has no Windows mount, so
   it does not help here.
3. **Docs only** (unzip the `.vsix`, set `extension_path`). No code, but
   manual work on every update.

Naming: a subcommand group, `:AL extension install|update`, fits the existing
`symbols global` / `test file` style better than two hyphenated top-level
commands (`install-extension`, `update-extension`).

## Design

### Commands

```text
:AL extension                     installed version and where it came from
:AL extension install [version]   download and install (newest 30+ if no version)
:AL extension update              install the newest 30+ if it is newer
```

Tab completion offers `install` and `update`.

- **`:AL extension`** shows the extension discovery currently resolves (path,
  version, source: `extension_path`, `$NVIM_AL_EXTENSION`, VS Code folder or
  nvim-al install), plus the versions in nvim-al's own folder.
- **`install`** without a version asks the Marketplace for the newest
  version of `ms-dynamics-smb.al` with major version 30 or higher. As of
  2026-11-18 every 30.x release is flagged pre-release
  (`Microsoft.VisualStudio.Code.PreRelease`) and the newest stable one is
  18.1, so the pre-release flag does not exclude a version; the
  confirmation shows it as `(pre-release)`. With a version, it uses that
  one. If that exact version is already installed, it says so and stops.
- **`update`** works like `install` without a version, but:
  - if nvim-al's folder has no extension yet, it says so and points to
    `install`. It does not install anything;
  - if the latest version is already installed, it says
    `AL extension <version> is up to date`;
  - otherwise the confirmation shows `<old> → <new>`.

### Confirmation

Before downloading, a `vim.ui.select`/confirm prompt shows:

- the version (and `old → new` for updates),
- that it comes from the Visual Studio Marketplace and is Microsoft's
  software under Microsoft's licence terms, with the licence link
  (`https://go.microsoft.com/fwlink/?linkid=852321`),
- the target directory.

Anything but a yes cancels.

### Download and unpack

- Location: `stdpath("data") .. "/nvim-al/extensions/ms-dynamics-smb.al-<version>"`.
- Download with `curl --compressed` from the Marketplace package endpoint
  (`.../publishers/ms-dynamics-smb/vsextensions/al/<version>/vspackage`, the
  URL the flake uses; it answers with a gzip-encoded `.vsix` of about 25 MB).
- Unpack only `extension/` with `unzip` into a temporary directory next to
  the target, check it is a usable extension (the same check discovery uses:
  `package.json` version and the EditorServices host), then rename it to
  the final name. A failure at any step removes the temp files and reports
  the error; nothing half-installed stays behind.
- Everything runs asynchronously (`vim.system`) with progress notifications;
  Neovim stays usable.

### Discovery

nvim-al's folder becomes one more search location, after the VS Code
folders:

`extension_path` → `$NVIM_AL_EXTENSION` → VS Code folders and nvim-al's
folder, newest usable version wins (as today among VS Code folders).

An explicit `extension_path` still wins over everything, so the Nix setup is
unaffected.

### After installing

- If AL servers are running, ask "Restart AL servers now?". Yes does what
  `:AL restart` does.
- Delete older versions in nvim-al's folder, except the one a running server
  still uses (removed on the next install). Only nvim-al's own folder is
  ever cleaned; VS Code folders are never touched.

### Health check

- No extension found: suggest `:AL extension install`.
- Report whether `unzip` is available (only needed for install).
- Show the source of the resolved extension (as `:AL extension` does).

### Documentation

- README: a "Linux/WSL without VS Code" section:
  `apt install aspnetcore-runtime-10.0 unzip`, then `:AL extension install`;
  update with `:AL extension update`. Plus the licence note.
- vimdoc (`doc/nvim-al.txt`) and CHANGELOG entries.

### Tests

Unit tests with network, `curl` and `unzip` stubbed:

- latest-version choice from a Marketplace response (skips < 30, picks the
  newest, keeps the pre-release flag),
- install layout and the temp-then-rename step, including cleanup on failure,
- `update` with nothing installed, up to date, and newer available,
- discovery order with an nvim-al install present next to VS Code installs and
  under an explicit `extension_path`,
- cleanup keeps the version in use by a running server.

## Calls made without asking

- Install location under `stdpath("data")`.
- Removing older versions after a successful install.
- Requiring `unzip` instead of a Lua zip fallback.
- `update` does not do a first install.

## Left to the builder

- Module layout (a new `lua/nvim-al/install.lua` is the obvious fit).

- Exact wording of messages.
