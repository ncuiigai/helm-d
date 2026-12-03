# Sync this fork with upstream and rebuild the fork-local persona catalog.
#
#   .\scripts\sync-upstream.ps1                 # fetch, merge upstream/main into the current branch, rebuild
#   .\scripts\sync-upstream.ps1 -DryRun         # show what a merge would bring, change nothing
#   .\scripts\sync-upstream.ps1 -Tag v0.7.0     # merge a specific upstream tag instead of main
#   .\scripts\sync-upstream.ps1 -Rebase         # opt in to rebasing instead of merging
#   .\scripts\sync-upstream.ps1 -SkipChecks     # rebuild only (fast loop while iterating)
#
# Why a script: the three sealed artifacts are committed upstream AND regenerated
# here, so a naive merge leaves conflict markers inside AES blobs. .gitattributes
# marks them `merge=ours`; this script additionally re-runs the generators after
# every merge, so the committed blobs always match the fork's own sources.
#
# Why merge by default: rebasing rewrites the fork's published commits, so every
# sync needs a force-push and detaches the released v0.* tags from the branch tip.
# A merge commit keeps history append-only and leaves existing tags reachable.
#
# Tag collision (2026-12-03): the fork and upstream have both shipped a tag named
# `v0.7.1`, pointing at DIFFERENT commits. `git fetch upstream --tags` therefore
# fails with "would clobber existing tag" before any merge starts. Upstream tags
# are fetched into their own namespace (refs/tags/upstream/*) instead, which is
# what -Tag resolves against; the fork's own tags stay untouched.
#
# Exit codes: 0 = clean, 1 = conflict or gate failure (nothing is force-pushed).

param(
    [string]$Tag,
    [switch]$DryRun,
    [switch]$Rebase,
    [switch]$SkipChecks
)

$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
Push-Location $repo
try {
    . (Join-Path $repo "_env.ps1") | Out-Null

    $branch = git rev-parse --abbrev-ref HEAD
    if ($branch -eq "HEAD") { throw "detached HEAD — check out a branch first" }

    Write-Output "fetch upstream..."
    # NOT `--tags`: the fork and upstream both ship v0.7.1 with different targets,
    # so a blanket tag fetch is rejected and the whole run dies before merging.
    # Branch refs arrive without tags; upstream tags land in their own namespace.
    git fetch upstream --prune
    if ($LASTEXITCODE -ne 0) { throw "git fetch upstream failed" }
    git fetch upstream --force "+refs/tags/*:refs/tags/upstream/*" 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "git fetch upstream tags failed" }

    $target = if ($Tag) { "refs/tags/upstream/$Tag" } else { "upstream/main" }
    git rev-parse --verify $target | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "target $target not found" }

    $behind = git rev-list --count "HEAD..$target"
    $ahead = git rev-list --count "$target..HEAD"
    Write-Output "branch '$branch': ahead $ahead, behind $behind ($target)"

    if ($DryRun) {
        if ($behind -eq 0) {
            Write-Output ""
            Write-Output "already up to date with $target — nothing to merge"
            Write-Output "[dry run — nothing changed]"
            exit 0
        }
        Write-Output ""
        Write-Output "incoming commits:"
        git log --oneline "HEAD..$target" | Select-Object -First 40
        Write-Output ""
        # Three-dot: compare the target against the MERGE BASE, so the listing is
        # what the sync would actually import. Two-dot (HEAD..target) also reports
        # the fork's own commits as deletions, which reads like the merge would
        # delete the fork's work.
        Write-Output "files the merge would bring in:"
        git diff --stat "HEAD...$target" | Select-Object -Last 25
        Write-Output ""
        Write-Output "[dry run — nothing changed]"
        exit 0
    }

    # Refuse to merge on a dirty tree: the sealed blobs regenerate below, and a
    # half-applied merge would be indistinguishable from a local edit.
    if ((git status --porcelain | Measure-Object).Count -gt 0) {
        throw "working tree is dirty — commit or stash first (git status)"
    }

    # The three sealed blobs are committed upstream but gitignored here, so every
    # sync presents them as a modify/delete conflict — a shape `merge=ours` does
    # not cover. The fork's policy is to keep them deleted; they are regenerated
    # from source below. Returns $true only when THOSE are the sole conflicts.
    $sealed = @(
        "packages/helmd/payload.dat",
        "packages/helmd/references.dat",
        "packages/helmd/presets/profiles.dat"
    )
    function Resolve-SealedConflicts {
        # Must return exactly ONE value: callers use it as a boolean, and a stray
        # Write-Output here turns the result into an array that makes `-not` and
        # `if` disagree. Progress therefore goes to Write-Host.
        $unmerged = @(git diff --name-only --diff-filter=U)
        if ($unmerged.Count -eq 0) { return $true }
        foreach ($f in $unmerged) {
            if ($sealed -notcontains ($f -replace '\\', '/')) { return $false }
        }
        Write-Host "  keeping the sealed artifacts out of git (fork policy)..."
        foreach ($f in $unmerged) { git rm -f --ignore-unmatch -- $f | Out-Null }
        return $true
    }

    if ($behind -gt 0) {
        if ($Rebase) {
            Write-Output "rebasing onto $target..."
            git rebase $target
            # A rebase replays the fork's own delete commit, so it hits the same
            # modify/delete conflict; resolve it and continue, bounded so a real
            # conflicting commit stops the run instead of spinning.
            #
            # Ask git where its state lives instead of assuming "$repo/.git": in a
            # linked worktree .git is a FILE pointing at .git/worktrees/<name>, so
            # a hand-built path silently reports "no rebase in progress" and the
            # run aborts claiming an unresolvable conflict it never tried to fix.
            $rebaseInProgress = git rev-parse --git-path rebase-merge
            $rebaseReplay = git rev-parse --git-path rebase-apply
            $guard = 0
            while ((Test-Path $rebaseInProgress) -or (Test-Path $rebaseReplay)) {
                $guard++
                if ($guard -gt 50) { throw "rebase did not converge after 50 resolutions" }
                if (-not (Resolve-SealedConflicts)) { break }
                git -c core.editor=true rebase --continue 2>&1 | Out-Null
            }
            if ($LASTEXITCODE -ne 0) {
                Write-Output ""
                Write-Output "REBASE CONFLICT outside the sealed artifacts. Resolve, then:"
                Write-Output "  git add -A ; git rebase --continue ; .\scripts\sync-upstream.ps1 -SkipChecks"
                Write-Output "To bail out:  git rebase --abort"
                throw "rebase stopped with conflicts (exit $LASTEXITCODE)"
            }
        }
        else {
            Write-Output "merging $target..."
            git merge --no-ff --no-edit $target
            $mergeExit = $LASTEXITCODE
            if ($mergeExit -ne 0) {
                if (Resolve-SealedConflicts) {
                    git -c core.editor=true commit --no-edit | Out-Null
                    if ($LASTEXITCODE -ne 0) { throw "could not complete the merge commit" }
                }
                else {
                    Write-Output ""
                    Write-Output "MERGE CONFLICT outside the sealed artifacts. Resolve, then:"
                    Write-Output "  git add -A ; git commit --no-edit ; .\scripts\sync-upstream.ps1 -SkipChecks"
                    Write-Output "To bail out:  git merge --abort"
                    throw "merge stopped with conflicts (exit $mergeExit)"
                }
            }
        }
    }
    else {
        Write-Output "already up to date with $target"
    }

    # Regenerate every fork-owned generated artifact from the fork's sources.
    # This is what makes `merge=ours` safe: the committed blob is derivable.
    Write-Output ""
    Write-Output "rebuilding sealed artifacts..."
    pnpm build 2>&1 | Select-Object -Last 2
    if ($LASTEXITCODE -ne 0) { throw "pnpm build failed" }
    node (Join-Path $repo "packages\helmd\scripts\build-profiles.mjs")
    if ($LASTEXITCODE -ne 0) { throw "build-profiles failed" }

    if (-not $SkipChecks) {
        Write-Output ""
        Write-Output "running the completion gate..."
        pnpm typecheck 2>&1 | Select-Object -Last 2
        if ($LASTEXITCODE -ne 0) { throw "pnpm typecheck failed" }
        node (Join-Path $repo "scripts\checks\run-all.mjs") 2>&1 | Select-Object -Last 3
        if ($LASTEXITCODE -ne 0) { throw "check suite failed" }
    }

    $changed = git status --porcelain
    if ($changed) {
        Write-Output ""
        Write-Output "regenerated artifacts changed; commit them:"
        $changed | Select-Object -First 20
        $stamp = Get-Date -Format "yyyy-MM-dd"
        Write-Output ""
        Write-Output "  git add -A ; git commit -m `"chore: regenerate sealed catalog after upstream sync ($stamp)`""
    }
    else {
        Write-Output ""
        Write-Output "regenerated artifacts are already current"
    }

    Write-Output ""
    Write-Output "install into the running profile:"
    Write-Output "  .\scripts\install-local.ps1"
}
finally {
    Pop-Location
}
