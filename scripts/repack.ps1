param([switch]$Development, [switch]$Preflight)
$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot
$version = (Get-Content -LiteralPath (Join-Path $repo "packages/helmd/package.json") -Raw | ConvertFrom-Json).version
if (-not $Development) {
    $head = & git -C $repo rev-parse HEAD
    $clean = -not (& git -C $repo status --porcelain --untracked-files=no)
    $tagOk = $true
    if (-not $Preflight) {
        $tag = & git -C $repo rev-parse "v$version^{commit}" 2>$null
        $tagOk = ($LASTEXITCODE -eq 0 -and $head -eq $tag)
    }
    if (-not $clean -or -not $tagOk) {
        throw 'Release packaging requires a clean checkout at v<version>. Use -Development for isolated local artifacts.'
    }
}
$out = Join-Path $repo $(if ($Development) { "dist-tgz/dev" } else { "dist-tgz" })
Push-Location $repo
try {
    . (Join-Path $repo "_env.ps1") | Out-Null
    if (-not $Development -and (Test-Path $out)) { Remove-Item -LiteralPath $out -Recurse -Force }
    New-Item -ItemType Directory -Force $out | Out-Null

    # Preset anti-drift derivation (dsh >= 0.1.7): the preset is ONE composition
    # row, so the package ships its own patch file — packages/helmd/
    # preset.generated.patch.yml — generated from the installed host's OWN standard
    # preset patch and loaded through dsh.bundle.patch. The human-edited sources
    # are persona.txt and preset.yml only. Hand-copying produced incident
    # 2026-08-26 — never reintroduce a manually authored copy, and never
    # hand-edit the artifact.
    Write-Output "generating preset patch from the host standard..."
    node (Join-Path $repo "scripts\gen-preset.mjs")
    if ($LASTEXITCODE -ne 0) { throw "gen-preset failed (exit $LASTEXITCODE)" }

    # Keep the packaged generator byte-identical to the repository source (it is
    # what install-time and auto-heal regeneration runs against the local host).
    Copy-Item (Join-Path $repo "scripts\gen-preset.mjs") (Join-Path $repo "packages\helmd\scripts\gen-preset.mjs") -Force
    Write-Output "generator synced: scripts/gen-preset.mjs -> packages/helmd/scripts/gen-preset.mjs"

    # v2 chain: tsc first (build-profiles imports dist/crypt.js), then seal the
    # persona profiles into presets/profiles.dat BEFORE pnpm pack picks them up.
    Set-Location (Join-Path $repo "packages\helmd")
    pnpm build 2>&1 | Select-Object -Last 1
    if ($LASTEXITCODE -ne 0) { throw "pnpm build failed (exit $LASTEXITCODE)" }
    node (Join-Path $repo "packages\helmd\scripts\build-profiles.mjs")
    if ($LASTEXITCODE -ne 0) { throw "build-profiles failed" }
    node (Join-Path $repo "packages\helmd\scripts\build-sealed.mjs")
    if ($LASTEXITCODE -ne 0) { throw "build-sealed failed" }
    Write-Output "profiles sealed: presets/profiles.dat"

    $expectedName = "adwmc-helm-d-$version.tgz"
    if (-not $Development -and (Test-Path -LiteralPath (Join-Path $out $expectedName))) { throw "versioned archive already exists: $expectedName" }
    $line = pnpm pack --pack-destination $out 2>&1
    if ($LASTEXITCODE -ne 0) { $line | Select-Object -Last 10; throw "pnpm pack failed (exit $LASTEXITCODE)" }

    # `pnpm pack` names its output after the package. The fork publishes exactly
    # one asset, helm-d.tgz; keep the versioned file only as a local build input.
    $versioned = Join-Path $out $expectedName
    if (-not (Test-Path -LiteralPath $versioned)) { throw "expected packed file missing: $versioned" }
    node (Join-Path $repo 'scripts/verify-pack.mjs') --tarball $versioned --require-sealed
    if ($LASTEXITCODE -ne 0) { throw 'sealed package verification failed' }
    $asset = Join-Path $out "helm-d.tgz"
    Copy-Item -LiteralPath $versioned -Destination $asset -Force
    $hash = (Get-FileHash -LiteralPath $asset -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Output "published asset: $out/helm-d.tgz (v$version)"
    Write-Output "sha256: $hash"

    Write-Output "--- packed ---"
    Get-ChildItem -LiteralPath $out -Filter "*.tgz" | ForEach-Object {
        Write-Output ("{0}  {1}" -f $_.Name, $_.Length)
    }
}
finally {
    Pop-Location
}
