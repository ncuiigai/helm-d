# scripts/release.ps1 -- the only local entry point for a fork release.
#
#   .\scripts\release.ps1           # preflight: gates + seal + local pack; pushes nothing
#   .\scripts\release.ps1 -Publish  # preflight again, then push fiction-mode + annotated tag
#
# Contract: version = packages/helmd/package.json -> tag v<version>; the fork
# publishes exactly one asset per tag, dist-tgz/helm-d.tgz, built by the GitHub
# Actions Release workflow. Do not upload local tarballs and do not overwrite
# an existing tag or release.
param(
    [switch]$Publish
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$expectedBranch = 'fiction-mode'
$repoSlug = 'ncuiigai/helm-d'

Push-Location $repo
try {
    . (Join-Path $repo '_env.ps1') | Out-Null

    $branch = (git rev-parse --abbrev-ref HEAD).Trim()
    if ($LASTEXITCODE -ne 0 -or $branch -ne $expectedBranch) {
        throw "release must run on $expectedBranch (current: $branch)"
    }
    $dirty = @(git status --porcelain)
    if ($dirty.Count -gt 0) {
        $dirty | Select-Object -First 20 | Write-Output
        throw 'working tree is dirty; commit the version, changelog and README changes first'
    }

    $pkg = Get-Content (Join-Path $repo 'packages\helmd\package.json') -Raw | ConvertFrom-Json
    $version = [string]$pkg.version
    if ($version -notmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$') {
        throw "package version is not SemVer: $version"
    }
    $tag = "v$version"

    git rev-parse -q --verify "refs/tags/$tag" *> $null
    if ($LASTEXITCODE -eq 0) { throw "tag $tag already exists; bump the version for a new release" }
    if (-not (Select-String -Path (Join-Path $repo 'CHANGELOG.md') -SimpleMatch "## [$version]" -Quiet)) {
        throw "CHANGELOG.md has no heading for [$version]"
    }
    $assetUrl = "https://github.com/$repoSlug/releases/download/$tag/helm-d.tgz"
    foreach ($name in @('README.md', 'README.en.md')) {
        $text = Get-Content (Join-Path $repo $name) -Raw
        if (-not $text.Contains($assetUrl)) { throw "$name does not carry the versioned install URL $assetUrl" }
    }

    # Deterministic preset generation: use the newest verified host fixture
    # unless the caller explicitly pins another host standard for this run.
    if (-not $env:DSH_HOST_STANDARD_YML) {
        $manifest = Get-Content (Join-Path $repo 'scripts\checks\fixtures\dsh-host-manifest.json') -Raw | ConvertFrom-Json
        $latestHost = @($manifest.hosts)[-1]
        $fixture = Join-Path $repo ("scripts\checks\fixtures\" + $latestHost.standard.fixture)
        if (-not (Test-Path -LiteralPath $fixture)) { throw "host standard fixture missing: $fixture" }
        $env:DSH_HOST_STANDARD_YML = $fixture
    }
    Write-Output "release: $tag (branch $branch)"
    Write-Output "host standard: $($env:DSH_HOST_STANDARD_YML)"

    Write-Output '[1/6] install --frozen-lockfile'
    pnpm install --frozen-lockfile
    if ($LASTEXITCODE -ne 0) { throw 'pnpm install failed' }

    Write-Output '[2/6] regenerate preset from the pinned host fixture'
    node scripts/gen-preset.mjs
    if ($LASTEXITCODE -ne 0) { throw 'gen-preset failed' }

    Write-Output '[3/6] build'
    pnpm build
    if ($LASTEXITCODE -ne 0) { throw 'pnpm build failed' }

    Write-Output '[4/6] profile catalog, typecheck and pre-seal checks'
    node packages/helmd/scripts/build-profiles.mjs
    if ($LASTEXITCODE -ne 0) { throw 'build-profiles failed' }
    pnpm typecheck
    if ($LASTEXITCODE -ne 0) { throw 'pnpm typecheck failed' }
    # Fork keeps sealed blobs out of git, but the pre-seal check suite also
    # exercises sealed reference resolution. Seal once, then rebuild plaintext
    # dist so the checks import the compiled modules directly.
    node packages/helmd/scripts/build-sealed.mjs
    if ($LASTEXITCODE -ne 0) { throw 'build-sealed failed' }
    pnpm build
    if ($LASTEXITCODE -ne 0) { throw 'pnpm build failed' }
    node scripts/checks/run-all.mjs
    if ($LASTEXITCODE -ne 0) { throw 'check suite failed' }

    Write-Output '[5/6] seal and pack the single canonical asset'
    & (Join-Path $repo 'scripts\repack.ps1') -Preflight
    if ($LASTEXITCODE -ne 0) { throw 'repack failed' }
    node scripts/verify-pack.mjs --require-sealed
    if ($LASTEXITCODE -ne 0) { throw 'verify-pack failed' }
    node scripts/check-tarball.mjs dist-tgz/helm-d.tgz fiction
    if ($LASTEXITCODE -ne 0) { throw 'check-tarball failed' }

    $packed = @(Get-ChildItem -LiteralPath (Join-Path $repo 'dist-tgz') -Filter '*.tgz' | ForEach-Object Name | Sort-Object)
    $expected = @("adwmc-helm-d-$version.tgz", 'helm-d.tgz') | Sort-Object
    if (Compare-Object $expected $packed) { throw "unexpected dist-tgz contents: $($packed -join ', ')" }
    $asset = Join-Path $repo 'dist-tgz\helm-d.tgz'
    $hash = (Get-FileHash -LiteralPath $asset -Algorithm SHA256).Hash.ToLowerInvariant()

    # Sealing and generation must not leave tracked changes behind. If they do,
    # the committed sources do not reproduce the build; fix that before tagging.
    $after = @(git status --porcelain)
    if ($after.Count -gt 0) {
        $after | Select-Object -First 20 | Write-Output
        throw 'the preflight changed tracked files; commit the regenerated artifacts and rerun'
    }

    Write-Output "[6/6] local artifact verified: dist-tgz/helm-d.tgz sha256 $hash"
    Write-Output 'The local hash is not expected to equal the CI hash: sealed blobs use random IVs.'
    if (-not $Publish) {
        Write-Output 'Preflight only. To release: .\scripts\release.ps1 -Publish'
        exit 0
    }

    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw 'gh is required for -Publish' }
    $remoteTag = git ls-remote --tags origin "refs/tags/$tag"
    if ($LASTEXITCODE -ne 0) { throw 'cannot query origin tags' }
    if ($remoteTag) { throw "tag $tag already exists on origin" }
    $status = Invoke-WebRequest -Uri "https://api.github.com/repos/$repoSlug/releases/tags/$tag" -Headers @{ 'User-Agent' = 'helm-d-release-preflight'; 'Accept' = 'application/vnd.github+json' } -SkipHttpErrorCheck
    if ($status.StatusCode -eq 200) { throw "release $tag already exists on GitHub; published releases are immutable" }
    if ($status.StatusCode -ne 404) { throw "cannot check GitHub release for $tag (HTTP $($status.StatusCode))" }
    git fetch origin --prune
    if ($LASTEXITCODE -ne 0) { throw 'git fetch origin failed' }
    $counts = ((git rev-list --left-right --count "origin/$expectedBranch...HEAD") -split '\s+')
    if ([int]$counts[0] -gt 0) { throw "origin/$expectedBranch has commits not in HEAD; integrate them first" }

    git tag -a $tag -m "release: $tag"
    if ($LASTEXITCODE -ne 0) { throw "could not create tag $tag" }
    git push --atomic origin "refs/heads/$expectedBranch" "refs/tags/$tag"
    if ($LASTEXITCODE -ne 0) { throw 'git push failed; nothing was released' }
    Write-Output "pushed $tag — GitHub Actions Release will build and verify the single helm-d.tgz asset."
    Write-Output "watch: gh run list --repo $repoSlug --workflow release.yml --limit 5"
}
finally {
    Pop-Location
}
