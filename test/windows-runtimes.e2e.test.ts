// Opt-in checks against real Windows version-manager installs, run by
// .github/workflows/windows-runtimes.yml:
//
//   TUCANO_E2E_RUNTIME=fnm TUCANO_E2E_EXPECT_DIR=<dir> npx vitest run test/windows-runtimes.e2e.test.ts
//
// The workflow prepares one manager per job and passes the folder each command must be found in,
// so the Node preinstalled on the runner (C:\Program Files\nodejs, also the nvm-windows fallback)
// cannot make a check pass by accident.
import { execFileSync, execSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import { basename, delimiter, dirname, extname, isAbsolute, join, relative, resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import { opencodeMajor } from '../src/core/engines/opencode-v2'
import { findOnPath, spawnable, withInstallDirs } from '../src/core/platform'

const scenario = (process.env['TUCANO_E2E_RUNTIME'] ?? '').trim()
const enabled = scenario !== '' && process.platform === 'win32'

const envValue = (name: string): string => (process.env[name] ?? '').trim()
const requiredDir = (name: string): string => {
  const value = envValue(name)
  if (!value) throw new Error(`${name} is required for TUCANO_E2E_RUNTIME=${scenario}`)
  return value
}

const inside = (file: string, dir: string): boolean => {
  const rel = relative(resolve(dir).toLowerCase(), resolve(file).toLowerCase())
  return rel === '' || (!rel.startsWith('..') && !isAbsolute(rel))
}

const run = (bin: string, args: string[]): { spawn: ReturnType<typeof spawnable>; stdout: string } => {
  const spawn = spawnable(bin, args)
  expect(spawn.verbatim, `${bin} must not go through cmd.exe`).toBe(false)
  const stdout = execFileSync(spawn.file, spawn.args, { encoding: 'utf8', windowsHide: true }).trim()
  return { spawn, stdout }
}

const runCaptured = (bin: string, args: string[]): { spawn: ReturnType<typeof spawnable>; stdout: string; stderr: string; status?: number; error?: string } => {
  const spawn = spawnable(bin, args)
  expect(spawn.verbatim, `${bin} must not go through cmd.exe`).toBe(false)
  try {
    const stdout = execFileSync(spawn.file, spawn.args, { encoding: 'utf8', windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] }).trim()
    return { spawn, stdout, stderr: '' }
  } catch (e) {
    const err = e as { stdout?: string; stderr?: string; status?: number; message?: string }
    return { spawn, stdout: String(err.stdout ?? '').trim(), stderr: String(err.stderr ?? '').trim(), status: err.status, error: err.message }
  }
}

const parseEcho = (stdout: string): unknown => {
  try {
    return JSON.parse(stdout)
  } catch {
    return null
  }
}

const CANARY_ARG = 'x & echo INJECTED> "%TEMP%\\tucano-canary.txt"'
const CANARY_PATH = join(process.env['TEMP'] || tmpdir(), 'tucano-canary.txt')
const ECHO_ARGS = [
  'linha 1\nlinha 2\r\nlinha 3',
  'diz "olá"',
  'dois espaços',
  'ação',
  '%PATH%',
  '^',
  '&',
  '|',
  '<>',
  '--version',
  '--node',
  '--help',
  '--',
  CANARY_ARG
]

describe.runIf(enabled)(`Windows runtime: ${scenario}`, () => {
  it('finds node, npm, the CLI and runs its shim without cmd.exe', () => {
    const evidencePath = envValue('TUCANO_E2E_EVIDENCE') || join(tmpdir(), 'tucano-e2e', `${scenario}.json`)
    const evidence: Record<string, unknown> = {
      scenario,
      startedAt: new Date().toISOString(),
      platform: process.platform,
      evidencePath: resolve(evidencePath),
      env: Object.fromEntries(
        [
          'TUCANO_E2E_EXPECT_DIR',
          'TUCANO_E2E_EXPECT_NPM_DIR',
          'TUCANO_E2E_EXPECT_NODE_DIR',
          'TUCANO_E2E_EXPECT_OPENCODE_DIR',
          'TUCANO_E2E_OPENCODE_MAJOR',
          'TUCANO_E2E_SHIMS_DIR',
          'TUCANO_E2E_EXPECT_SHIMS',
          'TUCANO_E2E_PATH_ENTRY',
          'TUCANO_E2E_INSTALLER_PATH'
        ].map((name) => [name, envValue(name)])
      )
    }
    try {
      const home = process.env['USERPROFILE'] || homedir()
      const systemRoot = process.env['SystemRoot'] || 'C:\\Windows'
      const minimalPath = [join(systemRoot, 'System32'), systemRoot].join(delimiter)
      // windows-latest has Node in C:\Program Files\nodejs, which is also the discovery fallback
      // for the official installer / nvm-windows. Mask it for every scenario except nvm-windows.
      const env: NodeJS.ProcessEnv = { ...process.env }
      if (!scenario.startsWith('nvm-windows')) env['ProgramFiles'] = join(tmpdir(), 'tucano-e2e-no-program-files')
      // npx/npm export the prefix of the tool that launched Vitest; not a user-configured npm prefix.
      delete env['NPM_CONFIG_PREFIX']
      delete env['npm_config_prefix']
      const withPath = scenario.endsWith('-with-path')
      const pathEntry = withPath ? requiredDir('TUCANO_E2E_PATH_ENTRY') : ''
      // The installer's own bin folder (e.g. C:\Program Files\Volta for its default shims), which
      // Windows gives every Explorer process; it is not the version-manager folder under test.
      const installerPath = envValue('TUCANO_E2E_INSTALLER_PATH')
      const initialPath = [...(installerPath ? [installerPath] : []), ...(withPath ? [pathEntry] : []), minimalPath].join(delimiter)
      const finalPath = withInstallDirs(initialPath, 'windows', home, env)
      process.env['PATH'] = finalPath
      evidence['initialPath'] = initialPath
      evidence['finalPath'] = finalPath
      evidence['pathEntries'] = finalPath.split(delimiter).filter(Boolean)

      const expectDir = requiredDir('TUCANO_E2E_EXPECT_DIR')
      const expectNpmDir = envValue('TUCANO_E2E_EXPECT_NPM_DIR') || expectDir
      const expectNodeDir = envValue('TUCANO_E2E_EXPECT_NODE_DIR') || expectNpmDir
      const found: Record<string, string> = {}
      const findIn = (cmd: string, expectedDir: string): string => {
        const path = findOnPath(cmd)
        found[cmd] = path ?? ''
        expect(path, `${cmd} was not found on PATH`).toBeTruthy()
        expect(inside(path!, expectedDir), `${cmd} at ${path} is not inside ${expectedDir}`).toBe(true)
        return path!
      }

      const node = findIn('node', expectNodeDir)
      const npm = findIn('npm', expectNpmDir)
      const echo = findIn('tucano-echo', expectDir)
      evidence['found'] = found
      evidence['versions'] = {
        node: run(node, ['--version']).stdout,
        // npm's own Windows launcher uses variables that spawnable doesn't parse; this is just
        // evidence, not the shim path under test.
        npm: execSync(`"${npm}" --version`, { encoding: 'utf8', windowsHide: true, stdio: ['ignore', 'pipe', 'ignore'] }).trim()
      }

      rmSync(CANARY_PATH, { force: true })
      if (scenario.startsWith('volta-')) {
        const spawn = spawnable(echo, ['--flag'])
        expect(spawn.verbatim, 'Volta shim must run volta.exe directly').toBe(false)
        expect(spawn.file.toLowerCase(), 'Volta shim must run volta.exe directly').toMatch(/\\volta\.exe$/)
        expect(spawn.args).toEqual(['run', basename(echo, extname(echo)), '--flag'])
        // Volta 2.0.2 on Windows runs every target through `cmd.exe /C`; the Volta shim path
        // must either pass each argument intact or refuse it before spawning.
        const perArg = ECHO_ARGS.map((arg) => {
          try {
            const r = runCaptured(echo, [arg])
            const parsed = parseEcho(r.stdout)
            expect(parsed, `Volta shim must pass ${JSON.stringify(arg)} intact or refuse it: ${r.stdout} ${r.stderr}`).toEqual([arg])
            return { arg, outcome: 'intact', stdout: r.stdout, stderr: r.stderr, status: r.status, parsed }
          } catch (e) {
            const message = e instanceof Error ? e.message : String(e)
            if (/Volta's cmd\.exe|line breaks/.test(message)) return { arg, outcome: 'refused', error: message }
            throw e
          }
        })
        evidence['voltaShim'] = { shim: echo, text: readFileSync(echo, 'utf8'), spawn, perArg }
        evidence['echo'] = { shim: echo, expectedArgs: ECHO_ARGS, perArg }
      } else {
        const echoRun = run(echo, ECHO_ARGS)
        expect(JSON.parse(echoRun.stdout)).toEqual(ECHO_ARGS)
        evidence['echo'] = { shim: echo, spawn: echoRun.spawn, stdout: echoRun.stdout, expectedArgs: ECHO_ARGS }
      }
      const canaryExists = existsSync(CANARY_PATH)
      expect(canaryExists, `canary file ${CANARY_PATH} must not exist`).toBe(false)
      evidence['canary'] = { arg: CANARY_ARG, path: CANARY_PATH, exists: canaryExists }

      const opencodeMajorExpected = envValue('TUCANO_E2E_OPENCODE_MAJOR')
      if (opencodeMajorExpected) {
        const opencodeDir = envValue('TUCANO_E2E_EXPECT_OPENCODE_DIR') || expectDir
        const opencode = findIn('opencode', opencodeDir)
        const version = run(opencode, ['--version'])
        const semver = version.stdout.match(/\d+\.\d+\.\d+/)?.[0] ?? version.stdout
        expect(opencodeMajor(semver), `opencode --version said: ${version.stdout}`).toBe(Number(opencodeMajorExpected))
        evidence['opencode'] = { shim: opencode, version: version.stdout, major: opencodeMajor(semver), spawn: version.spawn }
      }

      const shimsDir = envValue('TUCANO_E2E_SHIMS_DIR')
      if (shimsDir) {
        const entries = finalPath.split(delimiter).filter(Boolean).map((p) => p.replace(/[\\/]+$/, '').toLowerCase())
        const present = entries.includes(shimsDir.replace(/[\\/]+$/, '').toLowerCase())
        const expected = envValue('TUCANO_E2E_EXPECT_SHIMS')
        expect(present, `mise shims folder ${shimsDir} presence`).toBe(expected === 'present')
        evidence['miseShims'] = { dir: shimsDir, present, expected }
      }

      if (withPath) {
        const normalized = pathEntry.replace(/[\\/]+$/, '').toLowerCase()
        const count = finalPath.split(delimiter).filter(Boolean).filter((p) => p.replace(/[\\/]+$/, '').toLowerCase() === normalized).length
        expect(count, `${pathEntry} must appear once on PATH`).toBe(1)
        evidence['withPath'] = { entry: pathEntry, count }
      }
      evidence['ok'] = true
    } finally {
      mkdirSync(dirname(evidencePath), { recursive: true })
      writeFileSync(evidencePath, JSON.stringify(evidence, null, 2))
    }
  })
})
