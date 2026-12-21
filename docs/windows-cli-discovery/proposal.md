# Proposal: detect harness CLIs and Node.js installed through Windows version managers

**Status:** Proposed — a reference implementation is in progress on a branch, pending maintainer discussion in a GitHub issue.

**Area:** Windows harness detection and installation (`engine-check`, `installEngine`, `platform.ts`).

## Summary

On Windows, the app finds harness CLIs and Node.js only through the `PATH` inherited from the parent process plus a small list of known install folders. That misses Node.js version managers and their shims — notably **fnm**, which injects a per-shell temporary folder only into interactive PowerShell sessions. As a result, an OpenCode CLI (or another npm-installed harness) and even Node.js/npm can be reported as "not installed" while they work in the user's terminal.

This proposal asks to teach the Windows install-folder discovery about the common version managers (fnm, nvm-windows, the official Node installer's folder, Bun, pnpm and mise), to refresh that discovery before starting an install, and to correct the OpenCode Windows install command to the current OpenCode 2 package while keeping OpenCode 1.x fully supported.

## Problem

A Windows user with `opencode` and `node` working in PowerShell can open **Settings › Agent Models** and see OpenCode as **not installed**. Clicking **Install** then says Node.js is not installed either, even though `node -v` works in the terminal.

Why this happens:

1. **The app looks for `opencode` on its own process `PATH`.** It is not looking for a specific npm package, so the binary itself is not the issue.
2. **Version managers set up `PATH` per shell, not system-wide.** fnm, for example, adds `%LOCALAPPDATA%\fnm_multishells\<pid>_<stamp>` to the current terminal session through the PowerShell profile. A desktop app launched from the Start menu inherits the Explorer environment, which has neither that temporary folder nor the stable fnm install folder.
3. **The existing Windows fallback folders do not include version managers.** They cover the npm prefix from `.npmrc`, `%APPDATA%\npm`, Cursor, Antigravity and Gemini, but not fnm, nvm-windows, Bun, pnpm or mise.
4. **The Install button checks `npm` on the same incomplete `PATH`.** When it cannot find `npm`, it returns `needsNode: true` and shows the "install Node.js" message.
5. **The OpenCode Windows install command is outdated.** It still offers `npm install -g opencode-ai`, which serves OpenCode 1.x, while current OpenCode is 2.x and installs from `@opencode/cli`.

The same underlying discovery gap affects any harness installed globally with npm under a version manager (Codex, Pi, Cline, Copilot, OpenCode).

## Proposed change

### 1. Discover runtimes installed by common Windows version managers

Extend the Windows install-directory list used by harness detection and spawning to include, when present:

- **fnm** — the active default version folder (or highest installed version when no default alias exists);
- **nvm-windows and the official Node installer** — the active Node symlink (`NVM_SYMLINK`, default `%ProgramFiles%\nodejs`);
- **Bun** — its global bin folder;
- **pnpm** — its global bin folder, checking both `<root>\bin` (pnpm 12) and `<root>` (older layouts);
- **mise** — the folder of the Node version mise uses globally, asked from mise itself (`mise where node`, run from the user's home folder), falling back to the highest installed version when mise can't answer; and its shims folder only when it contains native `.exe` shims.

#### The rule: the Node the terminal would use

For each version manager the app adds **one** Node version: the one a new terminal would use by default. That's the same rule macOS and Linux already follow, where the app takes its `PATH` from the user's login shell.

| Manager | The version the app uses | How it's found |
|---|---|---|
| fnm | the default (`fnm default <v>`) | the `aliases\default` junction; the highest installed version when there's no default |
| nvm-windows | the active one (`nvm use <v>`) | the `NVM_SYMLINK` folder |
| mise | the global one (`mise use -g node@<v>`) | `mise where node`; the highest installed version when mise can't answer |
| official Node installer | the only one | `%ProgramFiles%\nodejs` |

A harness installed only under a version that isn't the default is **not** detected, exactly as in the user's terminal. Example: with fnm's default on Node 26 and Pi installed while Node 24 was active, `pi` isn't found in a new terminal and isn't found by the app. Making 24 the default (`fnm default 24`), or installing Pi again under 26, fixes both. Looking for harnesses in every installed version is described under [Future work](#future-work).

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
- **Harnesses installed under a Node version that isn't the default** — see [the rule](#the-rule-the-node-the-terminal-would-use) and [Future work](#future-work).
- **Volta** — see [Volta](#volta-explored-not-included).

## Volta: explored, not included

Volta is **not** part of this change. Its folders aren't added, and the app's behaviour with Volta is the same as today: if Volta's installer put `%LOCALAPPDATA%\Volta\bin` on the `PATH`, the app finds CLIs installed through Volta there. Their shims are `.cmd` files (`volta run %~n0 %*`), so the app runs them through `cmd.exe`, with each argument escaped, and refuses an argument with line breaks. A harness prompt usually has some.

A fix was explored on the author's fork (branch `feat/windows-volta`, CI branch `ci/windows-volta`), and it showed that the problem is in Volta itself:

1. Running `volta.exe run <name> <args>` directly, instead of the `.cmd`, looked like the fix. CI on real Windows showed that `volta.exe` starts the tool through `cmd.exe /C` on Windows. A three-line argument arrived as its first line only, `%PATH%` was expanded, `&` and `^` disappeared, and `|` or `<>` made `cmd.exe` fail. Silently cutting a prompt, or letting `cmd.exe` interpret what a person typed, is worse than refusing it.
2. Making that path safe meant refusing, before starting the process, any argument with a line break or with `& | < > ^ % " ' ! ( )`. CI proved it safe: every such argument was refused, and an injection canary (`x & echo INJECTED> …`) never ran. But almost every real prompt has one of those characters, so that's more restrictive than today's behaviour, not less.

A real fix would bypass `volta run`: read which Node and package Volta pinned for the tool and start that `node.exe` with the package's script, as the app already does for npm shims. That depends on Volta's internal file layout, so it's left for a discussion with the maintainer.

## Backwards compatibility

The app already supports both OpenCode major versions: detection reads `--version` and chooses `opencode models` (1.x) or `opencode models --standalone` (2.x), and turn execution branches on the same major version. The changes here only add directories to `PATH` and update the new-install command, so existing 1.x users keep their current behaviour and are not silently upgraded.

### Effects beyond OpenCode

The discovered folders are added to the app's own `PATH`, not to a per-harness setting, so the change is general:

- **Every npm-installed harness** (Codex, Pi, Cline, GitHub Copilot, OpenCode) installed under fnm, mise, pnpm, nvm-windows or Bun is detected and run. Validation installed Pi through the app's Install button, under fnm, and saw it detected without a restart.
- **The setup wizard** (first run) checks the harnesses through the same detection as Settings, so it finds the same harnesses.
- **The Install button** finds `npm` for every npm harness, and the PowerShell installer it opens inherits the same `PATH`.
- **Agent commands on *This PC*** run with the app's environment (see `docs/windows.md`), so an agent running `node`, `npm` or `npx` in a project now finds the version manager's Node even when Tucano was started from the Start menu. This is intended, but it is a visible behaviour change: before, those commands only worked if Node was on the Windows `PATH`.
- Harnesses with their own installers and fixed folders (Claude Code, Cursor, Antigravity) are unaffected.

## Alternatives considered

- **Run the user's login shell/PowerShell profile to obtain `PATH`.** This would mimic the terminal, but starting a profile on every check is slow, can run arbitrary profile scripts, and does not fit the current Windows design where the app deliberately does not adopt the login shell.
- **Call `fnm env` or `fnm list` to find Node.** This requires finding `fnm` first and spawning a process during detection. Reading the known fnm folders is simpler and keeps detection filesystem-only, and fnm's `aliases\default` folder already is the default version.
- **Read mise's config files to find its global Node version.** The value can be `"22"`, `"lts"`, `"latest"`, `"prefix:22"` or a list, and can come from `config.toml`, `MISE_GLOBAL_CONFIG_FILE`, `.tool-versions` or `MISE_NODE_VERSION`. Matching that would mean reimplementing mise's resolution. Asking `mise where node` is the one place where this change starts a process during detection; it's bounded (3 s timeout, answer cached for 60 s) and falls back to the highest installed version.
- **Look for harnesses in every installed Node version.** See [Future work](#future-work).
- **Read mise's internal shim mode marker.** Inspecting whether the shims folder contains a `.exe` is simpler than depending on an internal `.mode` file, and naturally excludes `file` mode.
- **Only special-case OpenCode.** Detecting the runtime directories benefits every npm-installed harness and fixes the Node.js check at the same time, with no extra per-harness logic.

## Risks and trade-offs

- **Multiple Node installations:** the app uses the default version (fnm's default alias, nvm-windows' active version, mise's global one), which may differ from what a project pins via `.node-version` or a project `mise.toml`. For a desktop app, the default Node is the reasonable choice, and it's what a new terminal uses.
- **mise fallback:** when `mise.exe` can't be found or doesn't answer, the highest installed version is used, which may not be the global one. `mise.exe` is looked for on `PATH` and in the PowerShell installer's default `~\.local\bin`.
- **A process during detection:** `mise where node` can block detection for up to 3 s when mise is slow, at most once a minute.
- **Stale shims:** if a global CLI also exists in `%APPDATA%\npm` and under fnm, one of them wins by `PATH` order. The chosen order is documented and deterministic.
- **pnpm 12 layout:** global shims moved under `<root>\bin`; adding both `<root>\bin` and `<root>` covers both layouts, and the real pnpm shim format is tested.
- **Folder assumptions:** version-manager layouts can change. Resolution failures should degrade silently to today's behaviour (CLI reported as not installed), never break detection.

## Open questions for the maintainer

1. Is the proposed Windows-only scope acceptable, or should the same discovery logic be shared with other platforms?
2. Should new OpenCode installations from the app point to `@opencode/cli` (2.x) while keeping 1.x supported, as proposed?
3. Is the proposed folder list (fnm, nvm-windows/official Node, Bun, pnpm, mise) the right set for a first change, or should it be narrowed?
4. Is filesystem inspection of version-manager folders preferred over invoking the version managers themselves? This change does both: filesystem only, except `mise where node`.
5. Is Volta worth a follow-up that bypasses `volta run` (see [Volta](#volta-explored-not-included))?
6. Is detecting harnesses under non-default Node versions worth designing for every OS (see [Future work](#future-work))?

## Future work

**Harnesses installed under a Node version that isn't the default.** With fnm's default on Node 26 and Pi installed under Node 24, neither the terminal nor the app finds Pi. The app could look for harnesses in every installed version:

- the default version first on `PATH`, so `node`, `npm` and the Install button keep using it;
- the other versions after it, only so harnesses that exist only there are found;
- each harness still runs with its own Node: for an npm shim the app already prefers the `node.exe` in the shim's own folder (`shimTarget` in `platform.ts`), so Pi would run on Node 24;
- if the same harness is in two versions, the one in the default version wins.

Second-order effects: commands a harness starts (`node`, `npx`, an MCP server) would use the default version, not the harness's.

It's not in this change because it goes beyond what the user's terminal does. The app would find harnesses the terminal can't, and Windows would behave differently from macOS and Linux, where the app takes the login shell's `PATH`. It's only worth doing for every OS at once.

## Related work

- [#24](https://github.com/eduwxyz/tucano/pull/24) introduced `withInstallDirs` to find CLIs in their install folders when the `PATH` lacks them, refreshed on each detection. This change adds the version managers' folders to the same list.
- [#924](https://github.com/eduwxyz/tucano/pull/924) added user-level npm prefixes (including `NPM_CONFIG_PREFIX` on Windows) to the same helper. Those folders stay ahead of the version-manager folders.
- [#707](https://github.com/eduwxyz/tucano/pull/707) moved the Docker image from `opencode-ai` 1.x to OpenCode 2, which this change does for the Windows Install button.

## How we will know it works

- With fnm as the only Node installation on Windows and no Node/fnm entries in the Explorer `PATH`:
  - OpenCode is detected as installed and its models are listed.
  - Clicking Install for another npm harness opens the PowerShell installer instead of the Node.js warning.
- The other supported managers are covered by discovery tests for their default and env-overridden folders, including pnpm's `<root>\bin` and mise's native shim rule.
- A throwaway Windows CI matrix in the author's fork installs each manager for real and checks discovery and shim execution with an Explorer-like `PATH`; results are in [`validation.md`](validation.md).
- The same CI proves [the rule](#the-rule-the-node-the-terminal-would-use) for fnm, nvm-windows and mise: with Node 22 as the default and 24 also installed, a CLI installed only under 24 is not found, and once installed under 22 it's found and runs on Node 22. For mise, the global 22 wins over the higher 24, and the highest version is used only when mise can't answer.
- Existing OpenCode 1.x detection and execution tests keep passing.
- `withInstallDirs` unit tests cover fnm, the additional managers, deduplication and non-Windows behaviour.
- `npm run typecheck` and `npm test` pass on Windows.
