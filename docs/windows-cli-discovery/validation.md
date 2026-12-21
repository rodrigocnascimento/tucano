# Validation: Windows runtime and harness CLI discovery

Companion to [`proposal.md`](proposal.md) and [`design.md`](design.md). Branch `feat/windows-cli-discovery`; evidence files in [`evidence/`](evidence/).

The change is validated in three layers:

1. **Unit tests** (`test/platform.test.ts`, part of `npm test`, any OS). Fake file systems check where each manager's folders resolve, the order they're added in, deduplication, and the real shim shapes `spawnable()` reads.
2. **CI on real Windows** (a throwaway workflow in the author's fork, not part of the PR). Each version manager is installed for real, and discovery and shim execution are checked with an Explorer-like `PATH`.
3. **Manual GUI checks** on a Windows machine. These are things only the real app shows: detection on the settings screen, the Install button, a real turn with a model.

## 1. Unit tests

Covered on any OS, in `test/platform.test.ts`:

- **Folder resolution:**
  - fnm (default alias junction, newest version, `FNM_DIR`);
  - nvm-windows / official Node (`NVM_SYMLINK`, `%ProgramFiles%\nodejs`);
  - Volta, Bun;
  - pnpm (`<root>\bin` and `<root>`);
  - mise (`installs\node\<newest>`, and shims only when they are `.exe`).
- **Behaviour:** env overrides, order, case-insensitive deduplication, no leak to macOS/Linux, unreadable folders.
- **Real shim shapes read by `spawnable()`:**
  - npm `@opencode/cli` (native `.exe`);
  - npm `opencode-ai` 1.x (`node <cli.js>` with the `node.exe` beside it);
  - pnpm 12 (`%~dp0\..\global\...`).

## 2. CI on real Windows

- **Where:** fork `rodrigocnascimento/tucano`, branch `ci/windows-runtime-matrix`, workflow `.github/workflows/windows-runtimes.yml`, on a `windows-latest` runner.
- **What it runs:** `test/windows-runtimes.e2e.test.ts`, which only runs when `TUCANO_E2E_RUNTIME` is set. In the normal `npm test` it's skipped.

### Per scenario

1. **Install:** the version manager and a Node through it (fixed versions, official installers). Then a fake CLI, `tucano-echo`, installed globally, so the manager writes its real shim. It prints the arguments it receives as JSON. The OpenCode scenarios install OpenCode too.
2. **Simulate Explorer:** start from a `PATH` with only `%SystemRoot%\System32;%SystemRoot%`, then apply `withInstallDirs()`.
   - The runner image ships its own Node in `C:\Program Files\nodejs`, which is also nvm-windows' fallback folder. Outside the nvm scenarios, `ProgramFiles` points to a missing folder so that this Node can't make a scenario pass.
3. **Find:** `findOnPath('node'|'npm'|'tucano-echo'|'opencode')` must return a path **inside the manager's folder**. Being found anywhere is not enough.
4. **Run:** `spawnable(<shim>, ['line 1\nline 2', '--flag'])` must not go through `cmd.exe` (`verbatim: false`). Run for real, it must print exactly those arguments. This is the check a multi-line prompt depends on.
5. **Evidence:** a JSON file per scenario, uploaded as an artifact and copied to `evidence/ci/`.

### Results

Run: [50699251815](https://github.com/rodrigocnascimento/tucano/actions/runs/50699251815) · branch `ci/windows-runtime-matrix` at `f5703162` (on top of `feat/windows-cli-discovery` at `7d9f8fda`) · **14/14 passed** · JSON per scenario in [`evidence/ci/`](evidence/ci/).

"Runs directly" below means: `spawnable(shim, ['linha 1\nlinha 2', '--flag'])` returned `verbatim: false`, and the fake CLI printed exactly `["linha 1\nlinha 2","--flag"]`.

| Scenario | Covers | Found in (`tucano-echo` / `npm`) | Result |
|---|---|---|---|
| `fnm` | fnm default alias | `fnm\aliases\default` / same | **Pass**, runs directly |
| `fnm-no-alias` | fnm without alias (T6) | `fnm\node-versions\v24.24.0\installation` / same | **Pass**, runs directly |
| `fnm-opencode-v2` | `@opencode/cli` under fnm (T1) | `fnm\aliases\default` | **Pass**, `opencode v2.6.6` |
| `fnm-opencode-v1` | `opencode-ai@1` under fnm (T5) | `fnm\aliases\default` | **Pass**, `1.19.6` |
| `pnpm` | pnpm 12 global CLI (T4) | `%LOCALAPPDATA%\pnpm\bin` / Node from fnm | **Pass**, runs directly |
| `mise-node` | mise Node | `mise\installs\node\24.24.0` / same | **Pass**, runs directly |
| `mise-shims-exe` | mise native shims | `mise\installs\node\24.24.0`, plus `mise\shims` added | **Pass** (`shims` present, as expected) |
| `mise-shims-file` | mise `file` mode | `mise\installs\node\24.24.0` | **Pass** (`shims` **not** added, as expected) |
| `nvm-windows-with-path` | nvm-windows as installed | `NVM_SYMLINK` (`C:\nvm-ci-node`) | **Pass**, runs directly |
| `nvm-windows-without-path` | nvm-windows fallback | `NVM_SYMLINK` (`C:\nvm-ci-node`) | **Pass**, runs directly |
| `volta-with-path` | Volta as installed | `%LOCALAPPDATA%\Volta\bin\tucano-echo.cmd` / `C:\Program Files\Volta` | **Pass with known limitation:** found; runs through `cmd.exe` (`verbatim: true`), multi-line argument refused |
| `volta-without-path` | Volta fallback for `Volta\bin` | same | **Same as above** |
| `bun-with-path` | Bun as installed | `.bun\bin\tucano-echo.exe` / Node from fnm | **Pass**, runs directly |
| `bun-without-path` | Bun fallback | same | **Pass**, runs directly |

Notes:

- **Volta:** the MSI installs `volta.exe` and its `node.exe`/`npm.exe` shims in `C:\Program Files\Volta` and puts that folder on the **machine** `PATH`, which Explorer always has. "Without path" therefore removes only the user entry, `%LOCALAPPDATA%\Volta\bin`, where the global CLI shims live. The new fallback finds those shims. They are `.cmd` files that run `volta run %~n0 %*`, which the app runs through `cmd.exe`. That's the known limitation in [`proposal.md`](proposal.md#known-limitations), recorded under `knownLimitation` in the JSON and out of scope for this change.
- **pnpm and Bun** keep Node from fnm, because they need a Node or provide their own runtime. Each scenario checks the global CLI inside that manager's own folder.
- **nvm-windows 1.1.12** blocks on an invisible message box when its output is redirected ("should be run from a terminal"). CI runs it in a hidden console of its own and creates the `NVM_SYMLINK` junction directly.

## 3. Manual GUI checks

On Windows 11 with fnm as the only Node installation: no Node or fnm in the Explorer `PATH`, and fnm only loaded by the PowerShell profile. OpenCode 2.4.5 is installed globally under fnm (`@opencode/cli`).

### Setup

- **The test build:** `dist\win-unpacked\Tucano.exe`, built from the branch, without an installer. It's opened by `dist\Tucano Test.cmd`, which sets `TUCANO_DATA=%LOCALAPPDATA%\Tucano Test`. With its own data folder and its own single-instance lock, it runs next to an installed Tucano without touching it.
- **Start it from Explorer** (`explorer.exe "dist\Tucano Test.cmd"`, or a double click), never from a terminal where the fnm profile has already run.
- **Check the Explorer environment:** `Win+R` → `cmd`, then `where node` / `where npm`. Both should find nothing (`evidence/env-explorer.txt`).
- **The OpenCode version** doesn't show on the settings screen; it's recorded separately. Run `opencode --version` through the `PATH` that `withInstallDirs()` builds from the Explorer `PATH` (`evidence/opencode-version.txt`).

### Checks

Run on 2026-12-20, Windows 11 Home, fnm 1.39.0, Node 26.13.1, OpenCode 2.4.5, test build from `7d9f8fda`. The GUI was driven in the background through Orca's computer use. The app was started with `--force-renderer-accessibility` so its accessibility tree could be read; that doesn't change detection.

| # | Check | Expected | Result | Evidence |
|---|---|---|---|---|
| — | Explorer environment | `node`, `npm`, `opencode` not found | **Pass.** Not found. Only `fnm.exe` itself (its WinGet folder) is on the `PATH` | [`env-explorer.txt`](evidence/env-explorer.txt) |
| — | Discovery from that `PATH` | `withInstallDirs()` finds `opencode`/`npm` in fnm; `spawnable()` runs the native exe | **Pass.** `fnm\aliases\default\opencode.cmd` → `…\@opencode\cli\bin\opencode.exe` (`verbatim: false`), `opencode v2.4.5` | [`opencode-version.txt`](evidence/opencode-version.txt) |
| T1 | **Settings › Models › Harnesses**, after **Check again** | OpenCode shows as installed with its models (before: "not installed") | **Pass.** OpenCode: "inception, OpenCode Go, OpenCode · 46 models", **providers** status | [`t1-harnesses.png`](evidence/t1-harnesses.png) |
| T2 | **Install** on Pi (not installed, npm package) | The PowerShell installer opens; no "install Node.js" warning; Pi lands in the fnm folder and is detected without restarting | **Pass.** The app wrote `install.ps1` with `npm install -g @earendil-works/pi-coding-agent` and ran it in `powershell.exe -NoProfile -NoExit`. PowerShell does not echo a script's commands, so the screenshot shows the window and npm's output ("added 121 packages", no errors) but not the package; the script and the timestamps prove which package landed where. `pi.cmd` is in `fnm\aliases\default` (not in `%APPDATA%\npm`), the fnm npm lists `@earendil-works/pi-coding-agent@1.10.0`, `pi --version` 1.10.0. After **Check again**, Pi shows "needs login" | [`t2-installer-window.png`](evidence/t2-installer-window.png), [`t2-install-script.txt`](evidence/t2-install-script.txt), [`t2-pi-location.txt`](evidence/t2-pi-location.txt), [`t2-pi-detected-after-recheck.png`](evidence/t2-pi-detected-after-recheck.png) |
| T3 | A turn with an OpenCode agent (Iris, `inception/mercury-3`), 3-line message | The reply arrives (`opencode.exe` runs directly, not through `cmd.exe`, which would refuse line breaks) | **Pass.** The reply was "recebi 3 linhas" ("got 3 lines") | [`t3-opencode-multiline-turn.png`](evidence/t3-opencode-multiline-turn.png) |

**Pitfall found while testing: `cmd.exe` AutoRun.** On the test machine, `HKCU\Software\Microsoft\Command Processor\AutoRun` runs an fnm init script, so **any** `.cmd` started from Explorer gets fnm's `PATH` before it runs. A `.cmd` launcher for the test build would therefore hand Node to the app and hide the bug. The test build is launched instead from a shortcut that runs `powershell.exe -NoProfile` directly. That skips both `cmd.exe`'s AutoRun and the PowerShell profile, and `env-explorer.txt` was recorded through the same path. The app is unaffected: it runs `.cmd` shims with `cmd.exe /d`, which skips AutoRun, and opens its installer with `-NoProfile`.

Pi was left installed (under fnm) and unconfigured. npm skipped `protobufjs`'s postinstall script, because of its new `allowScripts` policy. If Pi ever needs it: `npm install -g --allow-scripts=protobufjs @earendil-works/pi-coding-agent`.

T4–T6 are covered by CI on clean machines, so the author's own setup stays untouched (no global installs, no change to `fnm default`). T7 was only about the test build sitting next to the installed Tucano. It was checked when the build was first opened, and it doesn't matter for the change itself.

### Cleanup

- Close the test app and delete `%LOCALAPPDATA%\Tucano Test`.
- A packaged build registers the `tucano://` links to itself. Open the installed Tucano once to take them back.
