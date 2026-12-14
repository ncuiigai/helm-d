// Subject: the fork has one release channel and one immutable published asset.
// A future edit must not silently reintroduce upstream download paths, npm
// fallback, alias assets, or an overwrite path in the tag-triggered workflow.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { repoRoot } from './artifacts.mjs'
import { createReporter } from './reporter.mjs'

const read = (rel) => readFileSync(join(repoRoot, rel), 'utf8')
const pkg = JSON.parse(read('packages/helmd/package.json'))
const version = String(pkg.version)
const release = read('.github/workflows/release.yml')
const ci = read('.github/workflows/ci.yml')
const client = read('packages/helmd/client.js')
const updateTs = read('packages/helmd/src/update-check.ts')
const updatePs = read('scripts/update.ps1')
const updateSh = read('scripts/update.sh')
const report = createReporter('release-contract')

await report.check('release contract: fork repo, versioned URL, one asset, immutable publication', () => {
  const url = `https://github.com/ncuiigai/helm-d/releases/download/v${version}/helm-d.tgz`
  for (const name of ['README.md', 'README.en.md']) {
    const text = read(name)
    assert.ok(text.includes(url), `${name} does not carry the current versioned install URL`)
    assert.doesNotMatch(text, /github\.com\/ADWMC\/helm-d\/releases\/(download|latest)/, name + ' still points installs at upstream')
    assert.ok(!/releases\/download\/v[^/]+\/helmd\.tgz/.test(text), name + ' still names the removed helmd.tgz alias')
  }
  assert.match(client, /https:\/\/github\.com\/ncuiigai\/helm-d\/releases\/download\//)
  assert.doesNotMatch(client, /github\.com\/ADWMC\/helm-d\/releases\/(download|latest)/)
  assert.match(updateTs, /const REPO = 'ncuiigai\/helm-d'/)
  assert.doesNotMatch(updateTs, /registry\.npmjs\.org/)
  assert.equal(pkg.repository?.url, 'git+https://github.com/ncuiigai/helm-d.git')
  assert.equal(pkg.homepage, 'https://github.com/ncuiigai/helm-d#readme')
  assert.equal(pkg.bugs?.url, 'https://github.com/ncuiigai/helm-d/issues')
  assert.match(updatePs, /\$Repo = "ncuiigai\/helm-d"/)
  assert.match(updatePs, /\$name = "helm-d\.tgz"/)
  assert.match(updateSh, /^REPO="ncuiigai\/helm-d"$/m)
  assert.match(updateSh, /^name="helm-d\.tgz"$/m)
  assert.match(release, /tags: \['v\*'\]/)
  assert.doesNotMatch(release, /--clobber/)
  assert.match(release, /already exists; published releases are immutable/)
  assert.match(release, /Verify the published release contract/)
  assert.match(release, /\$assets\.Count -ne 1/)
  assert.match(release, /--title "helm-d \$tag \(fork\)"/)
  assert.match(ci, /branches: \[fiction-mode, main\]/)
})

report.finish()
