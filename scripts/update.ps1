# scripts/update.ps1 -- self-update the installed helm-d bundle.
# Compares the profile's installed version against the latest GitHub release;
# if newer, downloads the prebuilt tarball and reinstalls into the profile.
#
# Usage:
#   .\scripts\update.ps1                  # update profile "web" if newer exists
#   .\scripts\update.ps1 -Profile headless
#   .\scripts\update.ps1 -CheckOnly       # print versions, change nothing
#   .\scripts\update.ps1 -Force           # reinstall even when versions match

param(
    [string]$Profile = "web",
    [switch]$CheckOnly,
    [switch]$Force,
    [switch]$AllowDowngrade
)
$ErrorActionPreference = "Stop"

$Repo = "ncuiigai/helm-d"
$Bundle = "@adwmc/helm-d"
$DSH_HOME = if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $env:USERPROFILE ".dsh" }

function Get-InstalledVersion {
    $pkg = Join-Path $DSH_HOME ("profiles\" + $Profile + "\node_modules\@adwmc\helm-d\package.json")
    if (-not (Test-Path -LiteralPath $pkg)) { return $null }
    try { return ((Get-Content -LiteralPath $pkg -Raw | ConvertFrom-Json).version) } catch { return $null }
}

function Normalize([string]$v) {
    if (-not $v) { return $null }
    return ($v.TrimStart("v") -replace '\s', '')
}

# Uninstall legacy @dsh-security/* bundles (superseded by the @adwmc/helm-d package):
# strips stale dependency entries from the profile package.json AND deletes
# their node_modules directories (incl. pnpm tmp leftovers). Safe to run often.
function Remove-LegacyBundles {
    $profDir = Join-Path $DSH_HOME ("profiles\" + $Profile)
    $pkgPath = Join-Path $profDir "package.json"
    if (Test-Path -LiteralPath $pkgPath -PathType Leaf) {
        $strip = @'
const fs = require("fs");
const p = process.argv[1];
if (!p || !fs.existsSync(p)) { console.log("bad-path"); process.exit(1); }
const pkg = JSON.parse(fs.readFileSync(p, "utf8"));
let changed = false;
for (const sec of ["dependencies", "devDependencies", "optionalDependencies"]) {
  const m = pkg[sec];
  if (!m || typeof m !== "object") continue;
  for (const k of Object.keys(m)) {
    if (k.startsWith("@dsh-security/")) { delete m[k]; changed = true; }
  }
}
if (changed) fs.writeFileSync(p, JSON.stringify(pkg, null, 2) + "\n");
console.log(changed ? "deps-stripped" : "deps-clean");
'@
        try {
            $out = & node -e $strip $pkgPath
            if ($LASTEXITCODE -ne 0) { $out = "node-exit-$LASTEXITCODE" }
            Write-Host ("  [deps] " + $(if ($out) { $out } else { "skipped (no output)" }))
        } catch { Write-Host "  [deps] skipped ($($_.Exception.Message))" }
    }
    $sec = Join-Path $profDir "node_modules\@dsh-security"
    if (Test-Path $sec) {
        Get-ChildItem $sec -Directory | ForEach-Object {
            Remove-Item $_.FullName -Recurse -Force
            Write-Host ("  [removed] " + $_.Name)
        }
    }
}

$installed = Normalize (Get-InstalledVersion)
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$headers = @{ "User-Agent" = "helmd-updater" }
$ghToken = if ($env:GH_TOKEN) { $env:GH_TOKEN } elseif ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN }
if ($ghToken) { $headers["Authorization"] = "Bearer $ghToken" }

try {
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers $headers
    $latestTag = $release.tag_name
} catch {
    Write-Host "[!] cannot reach GitHub releases: $($_.Exception.Message)"
    exit 1
}
$latest = Normalize $latestTag

Write-Host ("installed : {0}" -f ($(if ($installed) { "$Bundle $installed" } else { "not installed" })))
Write-Host ("latest    : {0} ({1})" -f $latest, $latestTag)

# always sweep legacy bundles, even on the check/up-to-date paths
Remove-LegacyBundles

if ($CheckOnly) { exit 0 }

# Compare as SemVer, not System.Version: fork builds carry a prerelease suffix
# (0.7.2-fork.1), which [version] cannot parse at all. The old catch fell back
# to "any string difference is newer", so a fork build ahead of the published
# release still looked like an upgrade -- the exact downgrade this script
# promises not to do.
function Compare-SemVer([string]$a, [string]$b) {
    # Returns -1/0/1 for $a vs $b; $null when either side is unparseable.
    # A version WITH a prerelease tail sorts BEFORE the same core without one
    # (SemVer 2.0.0 rule 11), so 0.7.2-fork.1 < 0.7.2.
    $parse = {
        param($v)
        $m = [regex]::Match($v, '^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.\-]+))?')
        if (-not $m.Success) { return $null }
        [pscustomobject]@{
            Core = @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
            Pre  = if ($m.Groups[4].Success) { $m.Groups[4].Value } else { $null }
        }
    }
    $pa = & $parse $a
    $pb = & $parse $b
    if (-not $pa -or -not $pb) { return $null }
    for ($i = 0; $i -lt 3; $i++) {
        if ($pa.Core[$i] -ne $pb.Core[$i]) { return $(if ($pa.Core[$i] -gt $pb.Core[$i]) { 1 } else { -1 }) }
    }
    if ($null -eq $pa.Pre -and $null -eq $pb.Pre) { return 0 }
    if ($null -eq $pa.Pre) { return 1 }
    if ($null -eq $pb.Pre) { return -1 }
    $ida = $pa.Pre.Split('.')
    $idb = $pb.Pre.Split('.')
    for ($i = 0; $i -lt [Math]::Min($ida.Length, $idb.Length); $i++) {
        $x = $ida[$i]; $y = $idb[$i]
        $xn = $x -match '^\d+$'; $yn = $y -match '^\d+$'
        if ($xn -and $yn) {
            if ([int]$x -ne [int]$y) { return $(if ([int]$x -gt [int]$y) { 1 } else { -1 }) }
        } elseif ($xn) { return -1 }
        elseif ($yn) { return 1 }
        elseif ($x -ne $y) { return $(if ([string]::CompareOrdinal($x, $y) -gt 0) { 1 } else { -1 }) }
    }
    if ($ida.Length -ne $idb.Length) { return $(if ($ida.Length -gt $idb.Length) { 1 } else { -1 }) }
    return 0
}

$newer = $false
if ($installed -and $latest) {
    $cmp = Compare-SemVer $latest $installed
    $newer = if ($null -ne $cmp) { $cmp -gt 0 } else { $latest -ne $installed }
} elseif (-not $installed -and $latest) {
    $newer = $true
}

if (-not $newer -and -not $Force) {
    Write-Host "[OK] already up to date."
    exit 0
}

# never silently downgrade: a local/dev build can be newer than the last release
if ($installed -and $latest) {
    $older = $false
    $cmpGuard = Compare-SemVer $latest $installed
    if ($null -ne $cmpGuard) { $older = $cmpGuard -lt 0 }
    if ($older -and -not $AllowDowngrade) {
        Write-Host "[!] installed $installed is NEWER than latest release $latest (local build?)."
        Write-Host "    refusing to downgrade. Publish a new release or pass -AllowDowngrade."
        exit 1
    }
}

$name = "helm-d.tgz"
$url = "https://github.com/$Repo/releases/download/$latestTag/$name"
$cacheDir = Join-Path $DSH_HOME ".tgz-cache"
New-Item -ItemType Directory -Force $cacheDir | Out-Null
$tgz = Join-Path $cacheDir $name

Write-Host "[1/2] downloading $name ..."
Invoke-WebRequest -Uri $url -OutFile $tgz -UseBasicParsing

Write-Host "[2/2] installing into profile '$Profile' ..."
if (Get-Command dsh -ErrorAction SilentlyContinue) {
    & dsh plugin --profile $Profile add $tgz
} else {
    & npx --yes @deepseek-ai/dsh plugin --profile $Profile add $tgz
}
if ($LASTEXITCODE -ne 0) { throw "plugin add failed (exit $LASTEXITCODE)" }

# pnpm's atomic swap can leave tmp dirs behind; sweep once more post-install
Remove-LegacyBundles

Write-Host "[done] $Bundle -> $latest"
Write-Host "NOTE: bundle updated. If the release changed the agent preset, run"
Write-Host "  & `"$DSH_HOME\profiles\$Profile\node_modules\@adwmc\helm-d\scripts\setup-preset.ps1`""
Write-Host "to regenerate/refresh .agent-presets/helmd, then restart dsh if it is running."
