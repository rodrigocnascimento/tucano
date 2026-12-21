# Prepares one scenario of .github/workflows/windows-runtimes.yml on a real Windows runner:
# installs the Node runtime through the manager under test, installs the local echo CLI globally
# with that manager's npm/pnpm/bun, and passes the expected folders to the gated Vitest test via
# GITHUB_ENV. Phased scenarios run this script twice (TUCANO_E2E_STAGE=before then after) to prove
# a CLI installed only in a non-preferred runtime is not found until installed in the preferred one.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$scenario = $env:TUCANO_E2E_RUNTIME
if (-not $scenario) { throw 'TUCANO_E2E_RUNTIME is required' }
$stage = if ($env:TUCANO_E2E_STAGE) { $env:TUCANO_E2E_STAGE } else { 'before' }

$workspace = if ($env:GITHUB_WORKSPACE) { $env:GITHUB_WORKSPACE } else { (Get-Location).Path }
$fixture = Join-Path $workspace 'test/fixtures/echo-cli'
$node22 = '22.24.0'
$node24 = '24.24.0'
$nodeVersion = $node24
$tempBase = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
$tempRoot = Join-Path $tempBase 'tucano-runtime-matrix'
New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
# actions/setup-node / the runner image can configure a global npm prefix; this job must install
# each global CLI into the manager's Node folder instead.
foreach ($name in @('NPM_CONFIG_PREFIX', 'npm_config_prefix')) {
  Remove-Item -Path "Env:$name" -ErrorAction SilentlyContinue
}
Write-Host "Scenario: $scenario ($stage)"

function Set-CiEnv([string]$Name, [string]$Value) {
  if ($env:GITHUB_ENV) {
    [IO.File]::AppendAllText($env:GITHUB_ENV, "$Name=$Value`n", [Text.UTF8Encoding]::new($false))
  }
  Set-Item -Path "Env:$Name" -Value $Value
}

function Download-File([string]$Url, [string]$Out) {
  curl.exe -fsSL --retry 3 --retry-delay 2 -o $Out $Url
  if ($LASTEXITCODE -ne 0) { throw "download failed: $Url" }
}

function Expand-Zip([string]$Zip, [string]$Dest) {
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  New-Item -ItemType Directory -Force -Path $Dest | Out-Null
  [IO.Compression.ZipFile]::ExtractToDirectory($Zip, $Dest)
}

function New-TempDir([string]$Name) {
  $dir = Join-Path $tempRoot "$Name-$([guid]::NewGuid().ToString('N').Substring(0,8))"
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  return $dir
}

function Set-ExpectDirs([string]$CliDir, [string]$NpmDir, [string]$NodeDir) {
  Set-CiEnv 'TUCANO_E2E_EXPECT_DIR' $CliDir
  Set-CiEnv 'TUCANO_E2E_EXPECT_NPM_DIR' $NpmDir
  Set-CiEnv 'TUCANO_E2E_EXPECT_NODE_DIR' $NodeDir
}

function Set-Rule([string]$Preferred, [string]$Others, [string]$Installed, [string]$ExpectedEcho, [string]$ExpectedNode, [string]$Phase, [bool]$Fallback = $false) {
  Set-CiEnv 'TUCANO_E2E_RULE_PREFERRED' $Preferred
  Set-CiEnv 'TUCANO_E2E_RULE_OTHERS' $Others
  Set-CiEnv 'TUCANO_E2E_RULE_INSTALLED' $Installed
  Set-CiEnv 'TUCANO_E2E_EXPECT_ECHO' $ExpectedEcho
  Set-CiEnv 'TUCANO_E2E_EXPECT_NODE_VERSION' $ExpectedNode
  Set-CiEnv 'TUCANO_E2E_PHASE' $Phase
  Set-CiEnv 'TUCANO_E2E_RULE_FALLBACK' $(if ($Fallback) { '1' } else { '0' })
}

function Assert-Shim([string]$Dir, [string]$Command) {
  $pattern = '^' + [regex]::Escape($Command) + '(\.(exe|cmd|bat))?$'
  $shim = Get-ChildItem -LiteralPath $Dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $pattern } | Select-Object -First 1
  if (-not $shim) { throw "no $Command shim in $Dir" }
}

function Invoke-GlobalNpm([string]$Dir, [string]$Package, [string[]]$AllowScripts = @()) {
  $npm = @('npm.cmd', 'npm.exe', 'npm.bat') | ForEach-Object { Join-Path $Dir $_ } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
  if (-not $npm) { throw "npm shim not found in $Dir" }
  $before = $env:PATH
  try {
    $env:PATH = "$Dir;$before"
    Write-Host "npm shim: $npm"
    Write-Host ("npm config get prefix: " + ((& $npm config get prefix 2>$null | Out-String).Trim()))
    Write-Host ("npm prefix -g: " + ((& $npm prefix -g 2>$null | Out-String).Trim()))
    $arguments = @('install', '--global', '--prefix', $Dir)
    foreach ($pkg in $AllowScripts) { $arguments += "--allow-scripts=$pkg" }
    $arguments += $Package
    & $npm @arguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "npm install --global $Package failed ($LASTEXITCODE)" }
  } finally {
    $env:PATH = $before
  }
}

function Install-FnmNode([string]$Version = $nodeVersion, [switch]$Default) {
  $tag = "v$Version"
  $fnmRoot = if ($env:FNM_DIR) { $env:FNM_DIR } else { Join-Path $env:APPDATA 'fnm' }
  $zip = Join-Path $tempRoot 'fnm-windows.zip'
  if (-not (Test-Path -LiteralPath $zip)) {
    Download-File 'https://github.com/Schniz/fnm/releases/download/v1.39.0/fnm-windows.zip' $zip
  }
  $extract = New-TempDir 'fnm-extract'
  Expand-Zip $zip $extract
  $fnm = Get-ChildItem -LiteralPath $extract -Recurse -Filter 'fnm.exe' | Select-Object -First 1 -ExpandProperty FullName
  if (-not $fnm) { throw 'fnm.exe not found in fnm-windows.zip' }
  & $fnm install $Version | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "fnm install $Version failed ($LASTEXITCODE)" }
  $install = Join-Path $fnmRoot "node-versions\$tag\installation"
  $alias = Join-Path $fnmRoot 'aliases\default'
  if ($Default) {
    & $fnm default $Version | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "fnm default $Version failed ($LASTEXITCODE)" }
    if (-not (Test-Path -LiteralPath (Join-Path $alias 'node.exe'))) { throw "fnm default alias not found: $alias" }
  }
  if (-not (Test-Path -LiteralPath (Join-Path $install 'node.exe'))) { throw "fnm Node installation not found: $install" }
  return @{ Install = $install; Alias = $alias; Exe = $fnm }
}

function Remove-FnmDefaultAlias([string]$Alias) {
  if (-not (Test-Path -LiteralPath $Alias)) { return }
  $item = Get-Item -LiteralPath $Alias -Force
  if ($item.LinkType) {
    cmd /c rmdir "$Alias" | Out-Null
  } elseif ($item.PSIsContainer) {
    Remove-Item -LiteralPath $Alias -Recurse -Force
  } else {
    Remove-Item -LiteralPath $Alias -Force
  }
  if (Test-Path -LiteralPath $Alias) { throw "could not remove fnm default alias: $Alias" }
}

function Install-Mise {
  $version = '2026.12.14'
  $binDir = Join-Path $env:USERPROFILE '.local\bin'
  New-Item -ItemType Directory -Force -Path $binDir | Out-Null
  $zip = Join-Path $tempRoot 'mise-windows.zip'
  if (-not (Test-Path -LiteralPath $zip)) {
    Download-File "https://github.com/jdx/mise/releases/download/v$version/mise-v$version-windows-x64.zip" $zip
  }
  $extract = New-TempDir 'mise-extract'
  Expand-Zip $zip $extract
  foreach ($name in @('mise.exe', 'mise-shim.exe')) {
    $src = Join-Path $extract "mise\bin\$name"
    if (-not (Test-Path -LiteralPath $src)) { throw "missing $name in mise archive" }
    Copy-Item -LiteralPath $src -Destination (Join-Path $binDir $name) -Force
  }
  return Join-Path $binDir 'mise.exe'
}

function Invoke-NvmInstall([string]$Nvm, [string]$Version) {
  Write-Host "nvm-windows: installing Node $Version in a hidden console"
  # nvm-windows refuses redirected stdout (it opens an invisible Windows alert and waits forever);
  # a hidden new console gives it a terminal stdout while keeping output out of the job log.
  $p = Start-Process -FilePath $Nvm -ArgumentList @('install', $Version, '64') -PassThru -WindowStyle Hidden
  if (-not $p.WaitForExit(180000)) {
    try { $p.Kill() } catch {}
    throw "nvm install $Version timed out after 3 minutes"
  }
  if ($p.ExitCode -ne 0) { throw "nvm install $Version failed ($($p.ExitCode))" }
}

function Set-NvmSymlink([string]$NvmHome, [string]$Symlink, [string]$Version) {
  $nodeDir = Join-Path $NvmHome "v$Version"
  if (-not (Test-Path -LiteralPath (Join-Path $nodeDir 'node.exe'))) { throw "nvm Node folder missing: $nodeDir" }
  # nvm use creates the active-version junction via an elevation helper that can block in a
  # non-interactive runner; create the same junction directly to the installed version.
  if (Test-Path -LiteralPath $Symlink) { Remove-Item -LiteralPath $Symlink -Recurse -Force }
  New-Item -ItemType Junction -Path $Symlink -Target $nodeDir | Out-Null
  if (-not (Test-Path -LiteralPath (Join-Path $Symlink 'node.exe'))) { throw "nvm symlink node missing: $Symlink" }
}

Set-CiEnv 'TUCANO_E2E_RUNTIME' $scenario
Set-CiEnv 'TUCANO_E2E_EVIDENCE' (Join-Path $workspace "evidence\$scenario.json")

$tarball = Join-Path $tempRoot 'tucano-echo-cli-1.0.0.tgz'
if (-not (Test-Path -LiteralPath $tarball)) {
  & npm.cmd pack $fixture --pack-destination $tempRoot | Out-Host
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tarball)) { throw 'npm pack of test/fixtures/echo-cli failed' }
}

if ($scenario -in @('fnm', 'fnm-no-alias', 'fnm-opencode-v1', 'fnm-opencode-v2')) {
  $wantAlias = $scenario -ne 'fnm-no-alias'
  $fnm = Install-FnmNode -Default:$wantAlias
  if (-not $wantAlias) { Remove-FnmDefaultAlias $fnm.Alias }
  Invoke-GlobalNpm -Dir $fnm.Install -Package $tarball
  $expected = if ($wantAlias) { $fnm.Alias } else { $fnm.Install }
  if ($scenario -eq 'fnm-opencode-v1' -or $scenario -eq 'fnm-opencode-v2') {
    $package = if ($scenario -eq 'fnm-opencode-v2') { '@opencode/cli' } else { 'opencode-ai@1' }
    $scriptName = if ($scenario -eq 'fnm-opencode-v2') { '@opencode/cli' } else { 'opencode-ai' }
    Invoke-GlobalNpm -Dir $fnm.Install -Package $package -AllowScripts @($scriptName)
    Assert-Shim $expected 'opencode'
    Set-CiEnv 'TUCANO_E2E_EXPECT_OPENCODE_DIR' $expected
    Set-CiEnv 'TUCANO_E2E_OPENCODE_MAJOR' $(if ($scenario -eq 'fnm-opencode-v2') { '2' } else { '1' })
  }
  Assert-Shim $expected 'tucano-echo'
  Set-ExpectDirs $expected $expected $expected
} elseif ($scenario -eq 'fnm-non-default') {
  $fnm22 = Install-FnmNode -Version $node22 -Default
  $fnm24 = Install-FnmNode -Version $node24
  & $fnm22.Exe default $node22 | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "fnm default $node22 failed ($LASTEXITCODE)" }
  if ($stage -eq 'before') {
    Invoke-GlobalNpm -Dir $fnm24.Install -Package $tarball
    Assert-Shim $fnm24.Install 'tucano-echo'
    Set-ExpectDirs $fnm22.Alias $fnm22.Alias $fnm22.Alias
    Set-Rule $node22 $node24 $node24 'absent' $node22 'before'
  } else {
    Invoke-GlobalNpm -Dir $fnm22.Alias -Package $tarball
    Assert-Shim $fnm22.Alias 'tucano-echo'
    Set-ExpectDirs $fnm22.Alias $fnm22.Alias $fnm22.Alias
    Set-Rule $node22 $node24 $node22 'present' $node22 'after'
  }
} elseif ($scenario -eq 'pnpm') {
  $fnm = Install-FnmNode -Default
  $pnpmHome = Join-Path $env:LOCALAPPDATA 'pnpm'
  $pnpmBin = Join-Path $pnpmHome 'bin'
  New-Item -ItemType Directory -Force -Path $pnpmHome | Out-Null
  $zip = Join-Path $tempRoot 'pnpm-win32-x64.zip'
  if (-not (Test-Path -LiteralPath $zip)) {
    Download-File 'https://github.com/pnpm/pnpm/releases/download/v12.28.0/pnpm-win32-x64.zip' $zip
  }
  $extract = New-TempDir 'pnpm-extract'
  Expand-Zip $zip $extract
  $pnpmSrc = Join-Path $extract 'pnpm.exe'
  if (-not (Test-Path -LiteralPath $pnpmSrc)) { throw 'pnpm.exe not found in pnpm-win32-x64.zip' }
  $pnpm = Join-Path $pnpmHome 'pnpm.exe'
  Copy-Item -LiteralPath $pnpmSrc -Destination $pnpm -Force
  $env:PNPM_HOME = $pnpmHome
  Set-CiEnv 'PNPM_HOME' $pnpmHome
  $before = $env:PATH
  try {
    $env:PATH = "$pnpmBin;$pnpmHome;$($fnm.Install);$before"
    & $pnpm --version | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "pnpm --version failed ($LASTEXITCODE)" }
    & $pnpm add --global $tarball | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "pnpm add --global failed ($LASTEXITCODE)" }
  } finally {
    $env:PATH = $before
  }
  Assert-Shim $pnpmBin 'tucano-echo'
  Set-ExpectDirs $pnpmBin $fnm.Alias $fnm.Alias
} elseif ($scenario -in @('mise-node', 'mise-shims-exe', 'mise-shims-file')) {
  $mise = Install-Mise
  if ($scenario -eq 'mise-shims-file') { $env:MISE_WINDOWS_SHIM_MODE = 'file' }
  if ($scenario -eq 'mise-shims-exe') { $env:MISE_WINDOWS_SHIM_MODE = 'exe' }
  & $mise use -g "node@$nodeVersion" | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "mise use -g node failed ($LASTEXITCODE)" }
  $nodeDir = Join-Path $env:LOCALAPPDATA "mise\installs\node\$nodeVersion"
  if (-not (Test-Path -LiteralPath (Join-Path $nodeDir 'node.exe'))) { throw "mise Node folder missing: $nodeDir" }
  Invoke-GlobalNpm -Dir $nodeDir -Package $tarball
  & $mise reshim | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "mise reshim failed ($LASTEXITCODE)" }
  $shimsDir = if ($env:MISE_SHIMS_DIR) { $env:MISE_SHIMS_DIR } else { Join-Path $env:LOCALAPPDATA 'mise\shims' }
  $exeShims = @(Get-ChildItem -LiteralPath $shimsDir -Filter '*.exe' -File -ErrorAction SilentlyContinue)
  $cmdShims = @(Get-ChildItem -LiteralPath $shimsDir -Filter '*.cmd' -File -ErrorAction SilentlyContinue)
  if ($scenario -eq 'mise-shims-exe') {
    if ($exeShims.Count -eq 0) { throw "mise exe shims not found in $shimsDir" }
    Set-CiEnv 'TUCANO_E2E_SHIMS_DIR' $shimsDir
    Set-CiEnv 'TUCANO_E2E_EXPECT_SHIMS' 'present'
  } elseif ($scenario -eq 'mise-shims-file') {
    if ($exeShims.Count -ne 0) { throw "mise file mode left .exe shims in $shimsDir" }
    if ($cmdShims.Count -eq 0) { throw "mise file mode wrote no .cmd shims in $shimsDir" }
    Set-CiEnv 'TUCANO_E2E_SHIMS_DIR' $shimsDir
    Set-CiEnv 'TUCANO_E2E_EXPECT_SHIMS' 'absent'
  }
  Assert-Shim $nodeDir 'tucano-echo'
  Set-ExpectDirs $nodeDir $nodeDir $nodeDir
} elseif ($scenario -in @('mise-global', 'mise-global-fallback')) {
  $miseData = Join-Path $env:LOCALAPPDATA 'mise'
  $dir22 = Join-Path $miseData "installs\node\$node22"
  $dir24 = Join-Path $miseData "installs\node\$node24"
  if ($stage -eq 'before') {
    $mise = Install-Mise
    & $mise use -g "node@$node22" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "mise use -g node@$node22 failed ($LASTEXITCODE)" }
    & $mise install "node@$node24" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "mise install node@$node24 failed ($LASTEXITCODE)" }
    foreach ($dir in @($dir22, $dir24)) {
      if (-not (Test-Path -LiteralPath (Join-Path $dir 'node.exe'))) { throw "mise Node folder missing: $dir" }
    }
    Invoke-GlobalNpm -Dir $dir24 -Package $tarball
    Assert-Shim $dir24 'tucano-echo'
    if ($scenario -eq 'mise-global') {
      Set-ExpectDirs $dir22 $dir22 $dir22
      Set-Rule $node22 $node24 $node24 'absent' $node22 'before'
    } else {
      # Make mise.exe unreachable for the test so discovery falls back to the highest installed Node.
      $miseBinDir = Join-Path $env:USERPROFILE '.local\bin'
      foreach ($name in @('mise.exe', 'mise-shim.exe')) {
        $path = Join-Path $miseBinDir $name
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
      }
      Set-ExpectDirs $dir24 $dir24 $dir24
      Set-Rule $node22 $node24 $node24 'present' $node24 'single' $true
    }
  } else {
    Invoke-GlobalNpm -Dir $dir22 -Package $tarball
    Assert-Shim $dir22 'tucano-echo'
    Set-ExpectDirs $dir22 $dir22 $dir22
    Set-Rule $node22 $node24 $node22 'present' $node22 'after'
  }
} elseif ($scenario -in @('nvm-windows-with-path', 'nvm-windows-without-path', 'nvm-windows-non-active')) {
  $nvmHome = 'C:\nvm-ci'
  $nvmSymlink = 'C:\nvm-ci-node'
  $nvm = Join-Path $nvmHome 'nvm.exe'
  if ($stage -eq 'before') {
    foreach ($path in @($nvmHome, $nvmSymlink)) {
      if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
    }
    New-Item -ItemType Directory -Force -Path $nvmHome | Out-Null
    $zip = Join-Path $tempRoot 'nvm-noinstall.zip'
    if (-not (Test-Path -LiteralPath $zip)) {
      Download-File 'https://github.com/nvm-windows/nvm/releases/download/1.1.12/nvm-noinstall.zip' $zip
    }
    Write-Host 'nvm-windows: extracting noinstall zip'
    Expand-Zip $zip $nvmHome
    $settings = @("root: $nvmHome", "path: $nvmSymlink", 'proxy: none', 'arch: 64') -join "`r`n"
    Set-Content -LiteralPath (Join-Path $nvmHome 'settings.txt') -Value $settings -Encoding ASCII
    $env:NVM_HOME = $nvmHome
    $env:NVM_SYMLINK = $nvmSymlink
    Set-CiEnv 'NVM_HOME' $nvmHome
    Set-CiEnv 'NVM_SYMLINK' $nvmSymlink
    if (-not (Test-Path -LiteralPath $nvm)) { throw 'nvm.exe not found in nvm-noinstall.zip' }
    if ($scenario -eq 'nvm-windows-non-active') {
      Invoke-NvmInstall $nvm $node22
      Invoke-NvmInstall $nvm $node24
      Set-NvmSymlink $nvmHome $nvmSymlink $node22
      $dir24 = Join-Path $nvmHome "v$node24"
      Invoke-GlobalNpm -Dir $dir24 -Package $tarball
      Assert-Shim $dir24 'tucano-echo'
      Set-ExpectDirs $nvmSymlink $nvmSymlink $nvmSymlink
      Set-Rule $node22 $node24 $node24 'absent' $node22 'before'
    } else {
      Invoke-NvmInstall $nvm $nodeVersion
      Set-NvmSymlink $nvmHome $nvmSymlink $nodeVersion
      Invoke-GlobalNpm -Dir $nvmSymlink -Package $tarball
      Assert-Shim $nvmSymlink 'tucano-echo'
      Set-ExpectDirs $nvmSymlink $nvmSymlink $nvmSymlink
      if ($scenario -eq 'nvm-windows-with-path') { Set-CiEnv 'TUCANO_E2E_PATH_ENTRY' $nvmSymlink }
    }
  } else {
    $env:NVM_HOME = $nvmHome
    $env:NVM_SYMLINK = $nvmSymlink
    Set-CiEnv 'NVM_HOME' $nvmHome
    Set-CiEnv 'NVM_SYMLINK' $nvmSymlink
    if (-not (Test-Path -LiteralPath (Join-Path $nvmSymlink 'node.exe'))) { Set-NvmSymlink $nvmHome $nvmSymlink $node22 }
    Invoke-GlobalNpm -Dir $nvmSymlink -Package $tarball
    Assert-Shim $nvmSymlink 'tucano-echo'
    Set-ExpectDirs $nvmSymlink $nvmSymlink $nvmSymlink
    Set-Rule $node22 $node24 $node22 'present' $node22 'after'
  }
} elseif ($scenario -like 'bun-*') {
  $fnm = Install-FnmNode -Default
  $bunHome = Join-Path $env:USERPROFILE '.bun'
  $bunBin = Join-Path $bunHome 'bin'
  if (Test-Path -LiteralPath $bunHome) { Remove-Item -LiteralPath $bunHome -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $bunBin | Out-Null
  $zip = Join-Path $tempRoot 'bun-windows.zip'
  if (-not (Test-Path -LiteralPath $zip)) {
    Download-File 'https://github.com/oven-sh/bun/releases/download/bun-v1.5.0/bun-windows-x64.zip' $zip
  }
  $extract = New-TempDir 'bun-extract'
  Expand-Zip $zip $extract
  $bunSrc = Get-ChildItem -LiteralPath $extract -Recurse -Filter 'bun.exe' | Select-Object -First 1 -ExpandProperty FullName
  if (-not $bunSrc) { throw 'bun.exe not found in bun-windows-x64.zip' }
  $bunExe = Join-Path $bunBin 'bun.exe'
  Copy-Item -LiteralPath $bunSrc -Destination $bunExe -Force
  $env:BUN_INSTALL = $bunHome
  & $bunExe add --global $tarball | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "bun add --global failed ($LASTEXITCODE)" }
  Assert-Shim $bunBin 'tucano-echo'
  Set-ExpectDirs $bunBin $fnm.Alias $fnm.Alias
  if ($scenario -eq 'bun-with-path') { Set-CiEnv 'TUCANO_E2E_PATH_ENTRY' $bunBin }
} else {
  throw "unknown scenario: $scenario"
}

Write-Host "Prepared runtime matrix scenario: $scenario ($stage)"
