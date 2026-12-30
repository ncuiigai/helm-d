# Node/pnpm environment for the helm-d fork.
#
# Resolution order:
#   1. HELMD_NODE_EXE + HELMD_PNPM_MJS when explicitly set;
#   2. the Node 24 and pnpm 11 bundled with the running DSH desktop app;
#   3. node.exe already on PATH, if it is >= 22.19.0.
#
# The old version hard-coded a Temp install of Node 22.19.0. Temp cleanup
# removed it, so every script that dot-sources this file failed before doing
# any work. Keep the lookup derived from the current environment.
#
# Dot-source from pwsh:   . .\_env.ps1
# CI uses setup-node + pnpm/action-setup; when no bundled pnpm.mjs exists the
# existing pnpm command on PATH is used as-is.

$ErrorActionPreference = 'Stop'

function Test-HelmdNode([string]$path) {
    if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    try {
        $raw = & $path --version 2>$null
        if ($LASTEXITCODE -ne 0 -or $raw -notmatch '^v(\d+)\.(\d+)\.(\d+)$') { return $false }
        return (([int]$Matches[1] -gt 22) -or ([int]$Matches[1] -eq 22 -and [int]$Matches[2] -ge 19))
    }
    catch { return $false }
}

$dependencies = $null
if ($env:DSH_NODE_EXECUTABLE) {
    $appRoot = Split-Path -Parent $env:DSH_NODE_EXECUTABLE
    $candidateDependencies = Join-Path $appRoot 'resources\runtime\primary-runtime\dependencies'
    if (Test-Path -LiteralPath $candidateDependencies) { $dependencies = $candidateDependencies }
}

$nodeCandidates = @()
if ($env:HELMD_NODE_EXE) { $nodeCandidates += $env:HELMD_NODE_EXE }
if ($dependencies) { $nodeCandidates += (Join-Path $dependencies 'node\bin\node.exe') }
$nodeCandidates += @(Get-Command node.exe -All -ErrorAction SilentlyContinue | ForEach-Object Source)
$nodeCandidates += 'C:\Program Files\nodejs\node.exe'
$NodeExe = $nodeCandidates | Where-Object { Test-HelmdNode $_ } | Select-Object -First 1
if (-not $NodeExe) {
    throw 'No Node >=22.19.0 found. Install Node 22.19+, or set HELMD_NODE_EXE to node.exe.'
}

$pnpmCandidates = @()
if ($env:HELMD_PNPM_MJS) { $pnpmCandidates += $env:HELMD_PNPM_MJS }
if ($dependencies) { $pnpmCandidates += (Join-Path $dependencies 'pnpm\bin\pnpm.mjs') }
$PnpmMjs = $pnpmCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
$PnpmOnPath = Get-Command pnpm -ErrorAction SilentlyContinue
if (-not $PnpmMjs -and -not $PnpmOnPath) {
    throw 'pnpm 11.7.0 not found. Set HELMD_PNPM_MJS to the pnpm.mjs entry point.'
}

$nodeDir = Split-Path -Parent $NodeExe
if ($PnpmMjs) {
    $shimDir = Join-Path ([System.IO.Path]::GetTempPath()) 'helmd-shim'
    New-Item -ItemType Directory -Force -Path $shimDir | Out-Null
    $pnpmCmd = Join-Path $shimDir 'pnpm.cmd'
    $body = '@echo off' + "`r`n" + '"' + $NodeExe + '" "' + $PnpmMjs + '" %*' + "`r`n"
    Set-Content -LiteralPath $pnpmCmd -Value $body -Encoding ascii -NoNewline
    $env:PATH = "$shimDir;$nodeDir;$env:PATH"
    $env:HELMD_PNPM_MJS = $PnpmMjs
} else {
    $env:PATH = "$nodeDir;$env:PATH"
    $shimDir = 'PATH'
}
$env:CI = 'true'

$nodeVersion = & $NodeExe --version
$pnpmVersion = if ($PnpmMjs) { & $NodeExe $PnpmMjs --version } else { & pnpm --version }
Write-Host "node $nodeVersion  pnpm $pnpmVersion  (shim: $shimDir)"
