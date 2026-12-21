# Proposal: detect harness CLIs and Node.js installed through Windows version managers

**Status:** Proposed — a reference implementation is in progress on a branch, pending maintainer discussion in a GitHub issue.

**Area:** Windows harness detection and installation (`engine-check`, `installEngine`, `platform.ts`).

## Summary

On Windows, the app finds harness CLIs and Node.js only through the `PATH` inherited from the parent process plus a small list of known install folders. That misses Node.js version managers and their shims — notably **fnm**, which injects a per-shell temporary folder only into interactive PowerShell sessions. As a result, an OpenCode CLI (or another npm-installed harness) and even Node.js/npm can be reported as "not installed" while they work in the user's terminal.

This proposal asks to teach the Windows install-folder discovery about the common version managers (fnm, nvm-windows, the official Node installer's folder, Volta, Bun, pnpm and mise), to refresh that discovery before starting an install, and to correct the OpenCode Windows install command to the current OpenCode 2 package while keeping OpenCode 1.x fully supported.

## Problem

A Windows user with `opencode` and `node` working in PowerShell can open **Settings › Agent Models** and see OpenCode as **not installed**. Clicking **Install** then says Node.js is not installed either, even though `node -v` works in the terminal.

Why this happens:

1. **The app looks for `opencode` on its own process `PATH`.** It is not looking for a specific npm package, so the binary itself is not the issue.
2. **Version managers set up `PATH` per shell, not system-wide.** fnm, for example, adds `%LOCALAPPDATA%\fnm_multishells\<pid>_<stamp>` to the current terminal session through the PowerShell profile. A desktop app launched from the Start menu inherits the Explorer environment, which has neither that temporary folder nor the stable fnm install folder.
3. **The existing Windows fallback folders do not include version managers.** They cover the npm prefix from `.npmrc`, `%APPDATA%\npm`, Cursor, Antigravity and Gemini, but not fnm, nvm-windows, Volta, Bun, pnpm or mise.
4. **The Install button checks `npm` on the same incomplete `PATH`.** When it cannot find `npm`, it returns `needsNode: true` and shows the "install Node.js" message.
5. **The OpenCode Windows install command is outdated.** It still offers `npm install -g opencode-ai`, which serves OpenCode 1.x, while current OpenCode is 2.x and installs from `@opencode/cli`.

The same underlying discovery gap affects any harness installed globally with npm under a version manager (Codex, Pi, Cline, Copilot, OpenCode).

## Proposed change

### 1. Discover runtimes installed by common Windows version managers

Extend the Windows install-directory list used by harness detection and spawning to include, when present:

- **fnm** — the active default version folder (or highest installed version when no default alias exists);
- **nvm-windows and the official Node installer** — the active Node symlink (`NVM_SYMLINK`, default `%ProgramFiles%\nodejs`);
- **Volta** — its shim folder;
- **Bun** — its global bin folder;
- **pnpm** — its global bin folder, checking both `<root>\bin` (pnpm 12) and `<root>` (older layouts);
- **mise** — the highest installed Node version folder, and its shims folder only when it contains native `.exe` shims.

Only folders that exist are appended to the app's `PATH`, after the user's existing `PATH`, with the same case-insensitive deduplication already used today. Ephemeral per-shell folders such as `fnm_multishells` are intentionally not used.

Final order matters and is deliberate: the user's `PATH` first, then the existing folders (`npm` prefix from `.npmrc`/environment, `%APPDATA%\npm`, Cursor, Antigravity, Gemini), then the version-manager folders. The user's own `PATH` still wins when they configured a path explicitly, and legacy global installs in `%APPDATA%\npm` keep their current precedence. One consequence, accepted and documented: an older `opencode-ai` 1.x in `%APPDATA%\npm` can win over a 2.x installed under fnm when neither folder is in the user's `PATH`.

Because npm's global prefix under fnm and mise's Node points to the active Node installation, adding that folder makes both `node`/`npm` and globally installed CLIs visible to the app and to the installer terminal it opens. `mise use -g opencode` installs the tool through mise's shims, so the mise shims folder is included only when its shims are native `.exe` files; mise's `file` shim mode writes `.cmd` scripts that the app's Windows shim handling does not support yet.

### 2. Refresh discovery before installing

`installEngine` checks for `npm` before opening the PowerShell installer window. Refresh the install directories there too, so Node.js or a CLI installed while Tucano is already open is picked up without restarting the app.

### 3. Install OpenCode 2 for new installations

Change the Windows OpenCode install hint/command from `npm install -g opencode-ai` to `npm install -g @opencode/cli`.

Existing OpenCode 1.x installations remain detected and run through the existing 1.x path. Only new installations started from the app use the 2.x package. The 1.x upgrade message stays on `opencode-ai@latest` so existing 1.x users are not forced across major versions.

## Goals

- Detect `opencode` and `npm`/`node` installed through fnm on Windows.
- Make the Install button open the PowerShell installer when `npm` exists under a supported version manager, instead of claiming Node.js is missing.
- Cover the other common Windows version managers with a small, testable folder-resolution step.
- Keep full behaviour compatibility with OpenCode 1.x installations.
- Keep OS-specific behaviour in `src/core/platform.ts`, consistent with the repository conventions.

## Non-goals

- Installing or managing Node.js versions for the user.
- Changing macOS or Linux PATH discovery, which already uses the user's login shell.
- Adding new harnesses or changing how harnesses are launched.
- Automatically migrating OpenCode 1.x installations to 2.x.
- Detecting standalone archives that the user unpacked in an arbitrary folder without putting them on `PATH`.
- **asdf** — it has no native Windows support (including the Go rewrite, 0.16+). Its shims are extensionless bash scripts: the app's `which` looks for `PATHEXT` extensions and does not find them, and Windows cannot execute them. macOS and Linux already cover asdf through the login shell, so `~/.asdf/shims` is deliberately not included even "just to test".
- **mise `file` shim mode** — those shims are `.cmd` files that call `mise x -- %*`; `shimTarget` does not recognize that form and `spawnable` would send them through `cmd.exe`, which refuses multi-line arguments. Native `.exe`/`hardlink`/`symlink` shims work. A `MISE_SHIMS_DIR` moved via mise's global TOML config (rather than the environment variable) is also not read in this first version.
- Reading mise's TOML config to pick the exact globally selected tool version; the highest installed Node version is used instead.

## Known limitations

- **Volta-installed global CLIs can be found but not always run.** For a package installed globally through Volta, Volta writes a `.cmd` shim in `Volta\bin` that runs `volta run %~n0 %*`. `shimTarget` does not recognize that form, so `spawnable` falls back to `cmd.exe`, which refuses an argument with line breaks, and a harness prompt usually has some. Volta's own `node.exe`/`npm.exe` shims are native and work. This already happens today, because Volta's installer puts `Volta\bin` on the `PATH`; this change does not cause it, it only makes it visible. It is left out to keep this change small. A follow-up would teach `shimTarget` to turn `volta run <name> %*` into a direct call to `volta.exe run <name> <args>`.

## Backwards compatibility

The app already supports both OpenCode major versions: detection reads `--version` and chooses `opencode models` (1.x) or `opencode models --standalone` (2.x), and turn execution branches on the same major version. The changes here only add directories to `PATH` and update the new-install command, so existing 1.x users keep their current behaviour and are not silently upgraded.

### Effects beyond OpenCode

The discovered folders are added to the app's own `PATH`, not to a per-harness setting, so the change is general:

- **Every npm-installed harness** (Codex, Pi, Cline, GitHub Copilot, OpenCode) installed under fnm, mise, pnpm, nvm-windows or Bun is detected and run. Validation installed Pi through the app's Install button, under fnm, and saw it detected without a restart.
- **The Install button** finds `npm` for every npm harness, and the PowerShell installer it opens inherits the same `PATH`.
- **Agent commands on *This PC*** run with the app's environment (see `docs/windows.md`), so an agent running `node`, `npm` or `npx` in a project now finds the version manager's Node even when Tucano was started from the Start menu. This is intended, but it is a visible behaviour change: before, those commands only worked if Node was on the Windows `PATH`.
- Harnesses with their own installers and fixed folders (Claude Code, Cursor, Antigravity) are unaffected.

## Alternatives considered

- **Run the user's login shell/PowerShell profile to obtain `PATH`.** This would mimic the terminal, but starting a profile on every check is slow, can run arbitrary profile scripts, and does not fit the current Windows design where the app deliberately does not adopt the login shell.
- **Call `fnm env` or `fnm list` to find Node.** This requires finding `fnm` first and spawning a process during detection. Reading the known fnm folders is simpler and keeps detection filesystem-only.
- **Read mise's internal shim mode marker.** Inspecting whether the shims folder contains a `.exe` is simpler than depending on an internal `.mode` file, and naturally excludes `file` mode.
- **Only special-case OpenCode.** Detecting the runtime directories benefits every npm-installed harness and fixes the Node.js check at the same time, with no extra per-harness logic.

## Risks and trade-offs

- **Multiple Node installations:** picking the fnm default alias (or highest installed version) may differ from what a specific terminal project uses via `.node-version`. For a desktop app, the default Node is the reasonable choice.
- **mise Node version:** the highest installed version under `installs\node` may not be the version selected as global in `~/.config/mise/config.toml`; the app does not read mise's TOML config.
- **Stale shims:** if a global CLI also exists in `%APPDATA%\npm` and under fnm, one of them wins by `PATH` order. The chosen order is documented and deterministic.
- **pnpm 12 layout:** global shims moved under `<root>\bin`; adding both `<root>\bin` and `<root>` covers both layouts, and the real pnpm shim format is tested.
- **Folder assumptions:** version-manager layouts can change. Resolution failures should degrade silently to today's behaviour (CLI reported as not installed), never break detection.

## Open questions for the maintainer

1. Is the proposed Windows-only scope acceptable, or should the same discovery logic be shared with other platforms?
2. Should new OpenCode installations from the app point to `@opencode/cli` (2.x) while keeping 1.x supported, as proposed?
3. Is the proposed folder list (fnm, nvm-windows/official Node, Volta, Bun, pnpm, mise) the right set for a first change, or should it be narrowed?
4. Is filesystem inspection of version-manager folders preferred over invoking the version managers themselves?

## How we will know it works

- With fnm as the only Node installation on Windows and no Node/fnm entries in the Explorer `PATH`:
  - OpenCode is detected as installed and its models are listed.
  - Clicking Install for another npm harness opens the PowerShell installer instead of the Node.js warning.
- The other supported managers are covered by discovery tests for their default and env-overridden folders, including pnpm's `<root>\bin` and mise's native shim rule.
- A throwaway Windows CI matrix in the author's fork installs each manager for real and checks discovery and shim execution with an Explorer-like `PATH`; results are in [`validation.md`](validation.md).
- Existing OpenCode 1.x detection and execution tests keep passing.
- `withInstallDirs` unit tests cover fnm, the additional managers, deduplication and non-Windows behaviour.
- `npm run typecheck` and `npm test` pass on Windows.
