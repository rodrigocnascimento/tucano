# Technical design: Windows runtime and harness CLI discovery

Companion to [`proposal.md`](proposal.md); validation results in [`validation.md`](validation.md). This document describes the reference implementation on the branch in enough detail to review it.

## Current behaviour

### Where the app looks for harnesses

- `src/core/engines/detect.ts`
  - `adoptLoginShellPath()` runs once at startup. On Windows it skips the login shell and only calls `withInstallDirs(process.env.PATH)`.
  - `which(cmd)` walks `pathDirs()` and tests `executableNames(cmd)` (`PATHEXT` variants such as `opencode.exe`, `opencode.cmd`).
  - `detectOpenCode()` uses `which('opencode')`, runs `opencode --version`, then:
    - major >= 2: `opencode models --standalone`
    - major < 2: `opencode models`
  - `opencodeMajor()` in `src/core/engines/opencode-v2.ts` defaults to `1` when the version cannot be parsed.
- `src/core/engine-check.ts`
  - `detectEngine()` refreshes `process.env.PATH = withInstallDirs(process.env.PATH)` before checking one harness.
- Callers: Settings › Agent Models and the setup wizard (`Intro.tsx` › `ConnectAi`, which refreshes every 5 s) both go through `detectEngines`/`detectEngine`, so they see the same harnesses. `src/core/apps.ts` also calls `withInstallDirs`.
- `src/core/platform.ts`
  - `withInstallDirs(path, os, home, env, exists, read, list)` appends existing folders:
    - all systems: `~/.local/bin`, `~/.grok/bin`;
    - Windows: npm prefix (from `NPM_CONFIG_PREFIX` or `~/.npmrc`), `%APPDATA%\npm`, `%LOCALAPPDATA%\cursor-agent`, `%LOCALAPPDATA%\agy\bin`, `~/.gemini/bin`, then the version-manager folders below;
    - macOS/Linux: `<npm prefix>/bin`, `~/.npm-global/bin`.
  - `findOnPath(cmd)` uses `pathDirs()` and `executableNames(cmd)` and is used by `installer()`.
  - `spawnable(bin, args)` resolves `.cmd` npm shims:
    - a shim ending in `"%dp0%\node_modules\...\cli.js" %*` becomes `node <cli.js>`;
    - a shim ending in a package `.exe` runs that `.exe` directly;
    - interpreter resolution order: `node.exe` next to the shim, then an `IF EXIST ... SET node=` path, then `node` on `PATH`.

### Where installation starts

- `src/core/index.ts`
  - `installEngine` builds the command from `ENGINES[engine].windows` on Windows and calls `installer(command)`.
  - `installer(command)`:
    - refreshes `process.env.PATH = withInstallDirs(process.env.PATH)` first, so Node or a CLI installed while the app was open is seen;
    - if the command starts with `npm ` and `findOnPath('npm')` is false, returns `{ opened: false, command, needsNode: true }`;
    - on Windows writes the command to `<dataDir>/install.ps1` and launches `powershell.exe -NoProfile -NoExit -ExecutionPolicy Bypass -File install.ps1` in a new console;
    - the console inherits the core process environment, not the user's PowerShell profile.
- `src/shared/types.ts`
  - `ENGINES.opencode.windows` is `npm install -g @opencode/cli`.
- `src/renderer/src/components/Harness.tsx`
  - shows the Node.js warning when `installEngine` returns `needsNode`, and otherwise the harness's install command (replacing a leading `npm ` with `npm.cmd ` only in the hint).

### Observed layouts on Windows

**fnm** (fnm 1.39.0, Node 26.13.1):

- `FNM_DIR`: `%APPDATA%\fnm`.
- `fnm env --json` reports `FNM_MULTISHELL_PATH=%LOCALAPPDATA%\fnm_multishells\<pid>_<stamp>`; this folder is created per shell and is not in the Explorer `PATH`.
- `%APPDATA%\fnm\aliases\default` is a **junction** to `%APPDATA%\fnm\node-versions\v26.13.1\installation`. On Windows fnm creates a junction, not a text file naming the version.
- The installation folder contains `node.exe`, `npm.cmd`, `npm.ps1` and globally installed package shims. On this machine the user and machine `PATH` had no fnm or Node entries; only `Microsoft.PowerShell_profile.ps1` called `fnm env --use-on-cd --shell powershell`.

**pnpm** (pnpm 12.28.0, generated in a temporary `PNPM_HOME`):

- Global shims go to `<root>\bin\opencode.cmd`; global packages live under `<root>\global\v11\<hash>\node_modules\...`. Older pnpm layouts put shims directly in `<root>`.
- A generated `opencode.cmd` ends with:
  `@"%~dp0\..\global\v11\<hash>\node_modules\@opencode\cli\bin\opencode.exe"  %*`
- The existing `shimTarget` regex `"%~?dp0%?\\?([^"%]+)"\s+%\*` matches that last line, resolves the relative target to an existing `.exe` and runs it directly without `cmd.exe`. This was checked against the real generated shim.

**mise**:

- `windows_shim_mode` defaults to `exe` (copies `mise-shim.exe` as `<tool>.exe`); `hardlink` and `symlink` also produce `.exe` entries. `file` writes `.cmd` scripts (`mise x -- %*`) plus extensionless scripts for Git Bash, and is used as a fallback when `mise-shim.exe` is missing.
- Data directory: `%LOCALAPPDATA%\mise`, overridden by `MISE_DATA_DIR`, or `XDG_DATA_HOME\mise`.
- Shims directory: `<data>\shims` by default, overridden by `MISE_SHIMS_DIR` (and by mise's global `shims_dir` setting, which is not read here).
- Installed tools live in `<data>\installs\<tool>\<version>`; on Windows Node has `node.exe`/`npm.cmd` in the install root. With mise's identity layout (`experimental = true`), the real folder is `<data>\i\<tool>-<hash>` and `installs\<tool>\<version>` is a junction to it, so checking `installs\node\<version>\node.exe` works in both layouts.
- `mise use -g opencode` installs OpenCode as a mise tool and exposes it only through the shims folder; `npm install -g` under mise's Node lands in that Node version's folder and `node.npm_shim` is not installed on Windows.

## Design

### 1. Windows runtime directory resolution in `platform.ts`

Internal helpers:

```ts
const isNodeVersion = (v: string): boolean => /^v?\d+\.\d+\.\d+$/.test(v)
const newestNodeVersion = (a: string, b: string): number => /* numeric semver descending */

function fnmInstallDir(root: string, exists: (p: string) => boolean, list: (p: string) => string[]): string | undefined
function miseNodeDir(data: string, exists: (p: string) => boolean, list: (p: string) => string[]): string | undefined

function windowsRuntimeDirs(
  home: string,
  env: NodeJS.ProcessEnv,
  exists: (p: string) => boolean,
  list: (p: string) => string[]
): string[]
```

`withInstallDirs` keeps its existing positional API and adds an optional final `list` parameter (defaulting to `readdirSync`). Existing tests keep working. `read` remains only for reading `~/.npmrc` (npm prefix); no version-manager file content is read.

Candidates returned only on Windows and only when they exist:

| Manager | Root / env | Folder to add | Rule |
|---|---|---|---|
| fnm | `env.FNM_DIR` or `%APPDATA%\fnm` | `<root>\aliases\default` | Add if the default alias resolves to a Node install, i.e. `<alias>\node.exe` exists (works through the junction). On Windows fnm creates a junction; there is no text-file alias branch. |
| fnm (fallback) | same | `<root>\node-versions\<highest>\installation` | If the default alias is absent, list `node-versions`, keep `^v?\d+\.\d+\.\d+$`, sort numerically descending, pick the first with `installation\node.exe`. |
| nvm-windows / official Node | `env.NVM_SYMLINK` or `%ProgramFiles%\nodejs` | that folder | Add if `node.exe` exists there. `%ProgramFiles%\nodejs` is also where the official Node installer puts Node; nvm-windows symlinks its active version there or at `NVM_SYMLINK`. `NVM_HOME` holds nvm itself, not Node, so it is not added. |
| Bun | `env.BUN_INSTALL` or `%USERPROFILE%\.bun` | `<root>\bin` | Add if it exists. |
| pnpm | `env.PNPM_HOME` or `%LOCALAPPDATA%\pnpm` | `<root>\bin`, then `<root>` | Add each that exists. pnpm 12 puts global shims in `<root>\bin`; older versions put them in `<root>` itself. |
| mise Node | `env.MISE_DATA_DIR`, else `env.XDG_DATA_HOME\mise`, else `%LOCALAPPDATA%\mise` | the folder `mise where node` prints; else the highest `<data>\installs\node\<version>` with `node.exe` | See [mise's global version](#mises-global-version) below. The fallback lists `installs\node`, keeps semver, sorts descending and picks the first with `node.exe` (works through mise's junction in the identity layout). |
| mise shims | `env.MISE_SHIMS_DIR` or `<data>\shims` | the shims folder | Add if it exists and listing it finds at least one `*.exe`. Native modes (`exe`, `hardlink`, `symlink`) produce `.exe` shims; `file` mode produces only `.cmd` and extensionless scripts and is skipped naturally. Listing errors are ignored silently. No internal `.mode` file is read. |

Resolution notes:

- Prefer the fnm default alias folder over listing versions: it follows `fnm default` changes without a restart, and the junction makes `<alias>\node.exe`, `<alias>\npm.cmd` and `<alias>\opencode.cmd` valid paths.
- Do not scan `fnm_multishells`; those folders are per-shell and disappear. (`FNM_MULTISHELL_PATH` is harmless if already on `PATH` from launching via a terminal; deduplication keeps it untouched.)
- Do not read mise's config files; ask mise (below).
- Any listing failure (`readdir`) is caught and returns no candidates instead of throwing during startup detection.
- **Final Windows order** in `withInstallDirs`:
  1. the user's existing `PATH` (untouched, first);
  2. `~/.local/bin`, `~/.grok/bin`;
  3. npm prefix from environment/`~/.npmrc`, `%APPDATA%\npm`, Cursor, Antigravity, Gemini;
  4. fnm, nvm-windows/official Node, Bun, pnpm (`bin` then root), mise Node, mise shims.

  Existing folders stay before the new version-manager folders to minimize behaviour change and preserve legacy global npm installs in `%APPDATA%\npm`. Anything explicitly placed in the user's `PATH` still wins over everything appended. An old `opencode-ai` 1.x in `%APPDATA%\npm` can therefore win over a 2.x in the fnm folder when neither is in the user's `PATH`; this is documented and accepted.
- Existing case-insensitive trailing-slash deduplication applies unchanged, so repeated calls (startup, each `detectEngine`, `installer`) are idempotent.

#### One version per manager

Each manager contributes **one** Node folder, the one a new terminal uses by default: fnm's `aliases\default`, nvm-windows' `NVM_SYMLINK`, mise's global version. Other installed versions are never added, so a harness installed only under a non-default version isn't found, as in the terminal. CI proves this for all three (see [`validation.md`](validation.md)). Adding the other versions after the default one is described as future work in the [proposal](proposal.md#future-work).

#### mise's global version

mise's global Node can't be read from one file. It can be `"22"`, `"lts"`, `"latest"`, a prefix or a list, from `config.toml`, `MISE_GLOBAL_CONFIG_FILE`, `.tool-versions` or `MISE_NODE_VERSION`. So the app asks mise:

- **`mise.exe`:** `findOnPath('mise')` (winget, Scoop, Chocolatey and manual installs put it on `PATH`), else `~\.local\bin\mise.exe`, the default of mise's PowerShell installer ([mise docs](https://mise.jdx.dev/installing-mise.html#windows)). No other folders are guessed.
- **The call:** `mise where node` with the user's home folder as `cwd` (so the global config applies, not a project's), no shell, `stdin` ignored, 3 s timeout, `spawnSync`, since `withInstallDirs` is synchronous.
- **The answer:** the last non-empty line of stdout, accepted only if it's a folder containing `node.exe`. stderr is ignored. Configs are never trusted automatically (no `--yes`).
- **Fallback:** mise not found, timeout, non-zero exit, empty or invalid answer → the highest installed version, as before. Nothing throws during detection.
- **Cache:** the answer, including a failure, is kept for 60 s per mise data folder, so repeated detection (the setup wizard refreshes every 5 s) starts mise at most once a minute.
- **Tests:** the runner is the optional eighth parameter of `withInstallDirs`, so unit tests never start a real mise.

### 2. Refresh discovery in `installer()`

In `src/core/index.ts`, before the `npm` check:

```ts
function installer(command: string) {
  process.env['PATH'] = withInstallDirs(process.env['PATH'] ?? '')
  if (/^npm\s/.test(command) && !findOnPath('npm')) return { opened: false, command, needsNode: true }
  ...
}
```

Consequences:

- If Node/OpenCode was installed after Tucano started, clicking Install re-evaluates discovered folders and finds `npm.cmd`.
- The spawned `powershell.exe` inherits the updated `process.env`, so `npm`/`node` from the fnm/mise/nvm folder are visible inside `install.ps1`, even though it runs with `-NoProfile`.
- The existing `-ExecutionPolicy Bypass` allows npm's `npm.ps1` shim to run in that window. No change to how the command is written to `install.ps1` is required.
- On failures, `needsNode` remains the user-facing result; no new error states.

### 3. OpenCode 2 install command, keeping 1.x support

- `src/shared/types.ts`: change only
  `ENGINES.opencode.windows` from `npm install -g opencode-ai` to `npm install -g @opencode/cli`.
- Do **not** change `ENGINES.opencode.install` (POSIX) in this change.
- Do **not** change `opencodeMajor` / detection / execution branching.
- Do **not** change the OpenCode 1.x "needs update" message that tells users to run `npm install -g opencode-ai@latest`; that message is for staying on the 1.x line.
- Update `docs/windows.md`:
  - the setup table's OpenCode install command;
  - the change log table entry for `src/shared/types.ts`;
  - the "How it behaves differently" row about finding harness CLIs to name the version-manager folders.

### 4. What does not change

- `which()` and `executableNames()` continue to find `opencode.exe`, `opencode.cmd`, etc. on `PATH`.
- `spawnable()` is unchanged. It already handles both shim shapes:
  - `opencode-ai` 1.x `.cmd` → `node <cli.js>` using `node.exe` beside the shim or `node` on the discovered `PATH`;
  - `@opencode/cli` 2.x `.cmd` → `node_modules\@opencode\cli\bin\opencode.exe` directly;
  - pnpm global `.cmd` → `%~dp0\..\global\v11\<hash>\node_modules\...\opencode.exe` directly (verified against a real pnpm 12 shim);
  - Pi's installer shim (`IF EXIST … SET node=…`, from [#817](https://github.com/eduwxyz/tucano/pull/817)) → the same handling, now also when the shim sits in the fnm folder.
- Renderer needs no changes; the existing `needsNode` branch starts working once `findOnPath('npm')` succeeds.
- macOS/Linux directory lists remain unchanged.

## Risks

- **mise fallback:** when `mise.exe` isn't found or doesn't answer, the highest installed version is used, which can differ from the global one.
- **A process during detection:** `mise where node` can block detection for up to 3 s, at most once a minute (cache).
- **Multiple Node installations:** the default version can differ from what a project pins via `.node-version` or a project `mise.toml`; the default is the reasonable choice for a desktop app.
- **PATH precedence:** existing folders (including `%APPDATA%\npm`) stay before version-manager folders; documented above.
- **mise file mode / custom `shims_dir`:** `.cmd` mise shims and a shims directory moved via TOML are not detected in this first version.
- **Volta (not included):** see [Volta: explored, not included](#volta-explored-not-included).
- **pnpm layouts:** newer pnpm uses `<root>\bin`; adding both `<root>\bin` and `<root>` covers old and new layouts when they exist.
- **Folder assumptions:** version-manager layouts can change. Resolution or listing failures degrade silently to today's behaviour, never break detection.

## Alternatives considered

- **Run the user's login shell or PowerShell profile to get `PATH`.** It would mimic the terminal, but starting a profile on every check is slow, runs arbitrary profile scripts, and goes against the current Windows design, where the app deliberately doesn't adopt the login shell.
- **Call `fnm env` or `fnm list`.** It needs `fnm` found first and a process during detection. fnm's `aliases\default` folder already is the default version, so reading folders is enough.
- **Read mise's config files.** The global Node can be `"22"`, `"lts"`, `"latest"`, `"prefix:22"` or a list, from `config.toml`, `MISE_GLOBAL_CONFIG_FILE`, `.tool-versions` or `MISE_NODE_VERSION`. Matching that means reimplementing mise's resolution; asking `mise where node` doesn't.
- **Read mise's internal shim-mode marker.** Checking whether the shims folder has a `.exe` is simpler than depending on an internal `.mode` file, and naturally excludes `file` mode.
- **Only special-case OpenCode.** Adding the runtime folders helps every npm harness and fixes the Node.js check at the same time, with no per-harness logic.
- **Look for harnesses in every installed Node version.** Future work; see the [proposal](proposal.md#future-work).

## Volta: explored, not included

Volta's folders aren't added, and the app's behaviour with Volta is the same as today. If Volta's installer put `%LOCALAPPDATA%\Volta\bin` on the `PATH`, the app finds CLIs installed through Volta there. Their shims are `.cmd` files (`volta run %~n0 %*`), so the app runs them through `cmd.exe`, with each argument escaped, and refuses an argument with line breaks, which a harness prompt usually has.

A fix was explored on the author's fork (branch `feat/windows-volta`, CI branch `ci/windows-volta`):

1. **Run `volta.exe run <name> <args>` directly instead of the `.cmd`.** CI on real Windows showed that `volta.exe` itself starts the tool through `cmd.exe /C`. A three-line argument arrived as its first line only, `%PATH%` was expanded, `&` and `^` disappeared, and `|` or `<>` made `cmd.exe` fail. Arguments starting with `--` did arrive intact. Silently cutting a prompt, or letting `cmd.exe` interpret what a person typed, is worse than refusing it.
2. **Make that path safe** by refusing, before starting the process, any argument with a line break or with `& | < > ^ % " ' ! ( )`. CI proved it safe: every such argument was refused, and an injection canary (`x & echo INJECTED> …`) never ran. But almost every real prompt has one of those characters, so it's more restrictive than today.

A real fix would bypass `volta run`: read which Node and package Volta pinned for the tool, and start that `node.exe` with the package's script, as the app already does for npm shims. That depends on Volta's internal file layout, so it's left for a discussion with the maintainer.

## Tests

### `test/platform.test.ts`

- **fnm:** default alias junction (and not added on macOS), `FNM_DIR` override, fallback picks numeric highest version, unreadable `node-versions` ignored, deduplication with case/trailing slash.
- **Other managers:** nvm-windows/Bun/pnpm env overrides, pnpm `<root>\bin` + `<root>` and root-only older layout, default fallbacks (`%ProgramFiles%\nodejs`, `~/.bun`, `%LOCALAPPDATA%\pnpm`).
- **mise Node:** `mise where node` wins (global 22 with 24 installed → 22); mise missing, timeout, non-zero exit, empty output or a folder without `node.exe` → highest semver with `node.exe` (skipping higher versions without `node.exe` and non-version aliases); two calls within the cache start mise once; `MISE_DATA_DIR` and `XDG_DATA_HOME` overrides.
- **mise shims:** added when folder has a `.exe`, custom `MISE_SHIMS_DIR`, skipped when only `.cmd`/extensionless scripts exist (`mise x -- %*` file mode), unreadable shims folder ignored.
- **npm discovery:** `findOnPath('npm')` finds a fake `npm.cmd` in an fnm installation folder after `withInstallDirs` updates `PATH`.
- **Shims:** real-shaped pnpm 12 shim resolving its exe target; `@opencode/cli` shim running its native exe; `opencode-ai` v1 shim using the `node.exe` beside it.
- **Install command:** `ENGINES.opencode.windows === 'npm install -g @opencode/cli'`.
- **OpenCode compatibility:** existing OpenCode tests for `opencodeMajor` and v1/v2 model listing and turn branching keep passing unchanged.

## Verification

1. `npm run typecheck`
2. `npm test` on Windows (and CI on macOS/Linux to confirm no cross-platform regression).
3. Manual check on this Windows machine, launched from Start menu / Explorer rather than a fnm-initialized shell:
   - Settings › Agent Models shows OpenCode 2.4.5 installed with its models;
   - no fnm entries in the user/machine `PATH`;
   - clicking Install for an npm-based harness opens PowerShell instead of the Node.js warning.
4. Manual check with a simulated OpenCode 1.x shim on the fnm path (or unit tests above) to confirm it is still detected and listed through the 1.x command.

## Implementation checklist

- [x] `platform.ts`: add `fnmInstallDir`, `miseNodeDir`, `windowsRuntimeDirs`; extend `withInstallDirs` with optional `list` and `run`.
- [x] `platform.ts`: ask `mise where node`, with fallback and cache.
- [x] `index.ts`: refresh `withInstallDirs` inside `installer()` before the npm check.
- [x] `types.ts`: update `ENGINES.opencode.windows`.
- [x] `docs/windows.md`: update install command and change log.
- [x] `test/platform.test.ts`: add runtime discovery and shim tests.
- [x] Run typecheck and full tests.
