# Proposal: detect harness CLIs and Node.js installed through Windows version managers

**Status:** Proposed — reference implementation on a branch, pending discussion in a GitHub issue. Details in [`design.md`](design.md), evidence in [`validation.md`](validation.md).

## Problem

A Windows user with `opencode` and `node` working in PowerShell opens **Settings › Agent Models** and sees OpenCode as **not installed**. **Install** then says Node.js is missing, although `node -v` works in the terminal.

Node version managers set up `PATH` per terminal, not system-wide. fnm, for example, adds a temporary folder through the PowerShell profile. An app started from the Start menu gets Explorer's `PATH`, which has no Node at all. On macOS and Linux the app reads the login shell's `PATH`, so this only happens on Windows. The app's Windows fallback folders (`withInstallDirs`) cover npm's prefix, Cursor, Antigravity and Gemini, but no version manager.

Every harness installed with npm under a version manager is affected (OpenCode, Codex, Pi, Cline, Copilot). Separately, the Windows install command for OpenCode still installs 1.x (`opencode-ai`).

## Proposed change

1. **Add the version managers' folders on Windows**, when they exist, after the user's own `PATH` and the existing fallback folders:
   - **fnm:** the default version (`aliases\default`), or the highest installed one when there's no default;
   - **nvm-windows and the official Node installer:** the active version (`NVM_SYMLINK`, or `%ProgramFiles%\nodejs`);
   - **mise:** the global version, asked from mise (`mise where node`), or the highest installed one when mise can't answer; plus mise's shims folder when its shims are `.exe`;
   - **Bun and pnpm:** their global bin folders (pnpm 12's `<root>\bin` and older layouts' `<root>`).
2. **Refresh those folders before Install**, so Node or a CLI installed while the app is open is found without a restart.
3. **Install OpenCode 2** from the Windows Install button: `npm install -g @opencode/cli`. OpenCode 1.x installations keep being detected and run as today, and aren't upgraded.

### The rule: the Node the terminal would use

Each manager adds **one** Node version: the one a new terminal uses by default, the same rule macOS and Linux follow through the login shell. A harness installed only under a version that isn't the default isn't found, as in the terminal. Example: with fnm's default on Node 26 and Pi installed while Node 24 was active, neither a new terminal nor the app finds `pi`; `fnm default 24` fixes both.

### Effects beyond OpenCode

The folders go into the app's own `PATH`, so the change is general: every npm harness is found and run, the setup wizard and the Install button see the same harnesses, and the PowerShell installer inherits that `PATH`. **Agent commands on *This PC*** also find the version manager's `node`/`npm`/`npx` now, which is intended but visible. Claude Code, Cursor and Antigravity, which have their own installers, are unaffected.

## Not included

- **Volta.** Behaviour unchanged from today. Its global CLIs are `.cmd` shims (`volta run %~n0 %*`) that run through `cmd.exe`, which refuses line breaks. A fix was explored on a separate branch: calling `volta.exe` directly doesn't help, because Volta itself starts tools through `cmd.exe /C`. CI showed prompts cut at the first line and `&`/`%` interpreted. A real fix would bypass `volta run` and depends on Volta's internal layout, so it's left for discussion.
- **asdf:** no native Windows support.
- **mise `file` shim mode:** `.cmd` shims, which would go through `cmd.exe`.
- **macOS and Linux:** unchanged; they already use the login shell's `PATH`.

## Trade-offs

- **The default Node, not a project's:** a version pinned by a project (`.node-version`, a project `mise.toml`) isn't used. For a desktop app the default is the reasonable choice.
- **One process during detection:** `mise where node` (3 s timeout, cached for 60 s). Reading mise's config ourselves would mean reimplementing its version resolution (`"lts"`, prefixes, several config files).
- **`PATH` order:** the existing folders stay first, so an old `opencode-ai` 1.x in `%APPDATA%\npm` can win over a 2.x under fnm when neither is on the user's `PATH`.
- **Folder layouts can change:** a failure falls back to today's behaviour (not installed), never breaks detection.

## Future work

**Harnesses under a Node version that isn't the default.** The app could add the other installed versions after the default one, only to find harnesses. Each would still run with the `node.exe` in its own folder, and the default version would win for duplicates. It's left out because it goes beyond what the terminal does, and would only make sense on every OS at once.

## Open questions for the maintainer

1. Should new OpenCode installations from the app use `@opencode/cli` (2.x), keeping 1.x supported?
2. Should the first change cover all five managers (fnm, nvm-windows, mise, Bun, pnpm), or start with fewer (e.g. fnm and nvm-windows) and add the rest later?
3. Is calling `mise where node` acceptable, given that everything else only reads folders?
4. Is Volta worth a follow-up that bypasses `volta run`?
5. Is the future work above worth doing? It would change behaviour on every OS, since macOS and Linux also only see the default version today.

## Related work

- [#24](https://github.com/eduwxyz/tucano/pull/24) introduced `withInstallDirs`; this change adds the version managers to it.
- [#924](https://github.com/eduwxyz/tucano/pull/924) added user-level npm prefixes to the same helper; those stay ahead of the new folders.
- [#707](https://github.com/eduwxyz/tucano/pull/707) moved the Docker image to OpenCode 2.

## How we know it works

See [`validation.md`](validation.md):

- **Unit tests** for every folder rule, the order and mise's fallback;
- **CI on real Windows**, 16 scenarios, each manager installed for real. It proves the rule above for fnm, nvm-windows and mise, and that prompts with line breaks and `cmd.exe` characters reach the harness intact;
- **The app on a Windows machine with fnm:** OpenCode detected with its models, Pi installed from the Install button, a multi-line OpenCode turn, and the setup wizard on a fresh install.
