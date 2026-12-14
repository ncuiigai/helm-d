// Subject: the plugin's peer ranges must admit every published dsh host in the
// supported interval — through 0.2.2-rc.5, 0.2.3-alpha.1/.2 and 0.3.0-rc.1/.2 — under BOTH
// semver semantics,
// because the host's compatibility verdict (dsh-app-boot's
// evaluatePluginCompatibility) could not be read locally: node-semver's default
// refuses a prerelease unless a comparator shares its [major,minor,patch]
// tuple, so a range that merely looks broad can still reject 0.2.1-* or
// 0.2.2-* prereleases. The manifest (fixtures/dsh-host-manifest.json) is the
// source of truth for which versions exist and which cordis/schemastery
// versions a host tree can carry (pin floor = historical install, resolved =
// today's max-satisfying build).
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import semver from 'semver'
import { repoRoot } from './artifacts.mjs'
import { createReporter } from './reporter.mjs'

const report = createReporter('peer-range')
const manifest = JSON.parse(readFileSync(join(import.meta.dirname, 'fixtures', 'dsh-host-manifest.json'), 'utf8'))
const pkg = JSON.parse(readFileSync(join(repoRoot, 'packages', 'helmd', 'package.json'), 'utf8'))

const SEMANTICS = [
  ['plain node-semver', false],
  ['includePrerelease', true],
]

await report.check('every in-interval host version is admitted by the dsh-settings / dsh-tools peers under both semantics', () => {
  const problems = []
  for (const host of manifest.hosts) {
    for (const name of ['@deepseek-ai/dsh-settings', '@deepseek-ai/dsh-tools']) {
      const range = pkg.peerDependencies[name]
      const version = host.siblings[name]
      for (const [label, loose] of SEMANTICS) {
        if (!semver.satisfies(version, range, { includePrerelease: loose })) {
          problems.push(`${name}@${version} (host ${host.version}) rejected under ${label}: ${range}`)
        }
      }
    }
  }
  assert.equal(problems.join('\n'), '', `${problems.length} admission gap(s)`)
})

await report.check('cordis / schemastery peers admit every version a host tree can carry, under both semantics', () => {
  const problems = []
  for (const host of manifest.hosts) {
    for (const [field, name] of [['cordis', '@deepseek-ai/cordis'], ['schemastery', '@deepseek-ai/schemastery']]) {
      const range = pkg.peerDependencies[name]
      for (const version of [host[field].floor, host[field].resolved]) {
        for (const [label, loose] of SEMANTICS) {
          if (!semver.satisfies(version, range, { includePrerelease: loose })) {
            problems.push(`${name}@${version} (pin ${host[field].pin}, host ${host.version}) rejected under ${label}: ${range}`)
          }
        }
      }
    }
  }
  assert.equal(problems.join('\n'), '', `${problems.length} admission gap(s)`)
})

await report.check('versions beyond the interval stay excluded under both semantics', () => {
  const range = pkg.peerDependencies['@deepseek-ai/dsh-settings']
  // 0.3.0-rc.1/.2 are admitted by the last segment (`>=0.3.0-rc.1 <0.3.0`); the 0.3.0
  // release itself and every later tuple stay out, as does anything older than
  // the first admitted 0.3.0 prerelease.
  for (const version of ['0.2.3-alpha.3', '0.2.3-rc.1', '0.2.3-0', '0.2.3', '0.3.0-0', '0.3.0', '0.3.1-rc.1', '0.4.0']) {
    for (const [label, loose] of SEMANTICS) {
      assert.equal(semver.satisfies(version, range, { includePrerelease: loose }), false,
        `${version} must not be admitted under ${label}: ${range}`)
    }
  }
})

await report.check('newer host standards are sourced from published bytes and have distinct fingerprints', () => {
  const newer = manifest.hosts.filter((host) => host.version.startsWith('0.2.3-alpha.') || host.version.startsWith('0.3.0-rc.'))
  assert.deepEqual(newer.map((host) => host.version), ['0.2.3-alpha.1', '0.2.3-alpha.2', '0.3.0-rc.1', '0.3.0-rc.2'])
  for (const host of newer) {
    const text = readFileSync(join(import.meta.dirname, 'fixtures', host.standard.fixture), 'utf8')
    assert.equal(createHash('sha256').update(text).digest('hex'), host.standard.sha256)
  }
  assert.notEqual(newer[0].standard.sha256, manifest.hosts.find((host) => host.version === '0.2.2-rc.5').standard.sha256)
  // The 0.3.0 line ships its own standard: it must not silently reuse the 0.2.3 one.
  assert.notEqual(newer[2].standard.sha256, newer[1].standard.sha256)
})

await report.check('every newer host generation carries a committed token contract', () => {
  const newer = manifest.hosts.filter((host) => host.version.startsWith('0.2.3-alpha.') || host.version.startsWith('0.3.0-rc.'))
  for (const host of newer) {
    // `tokens.sha256` is the digest of the concatenated SOURCE files (css bundle
    // plus theme client), which cannot be re-derived from the extracted fixture;
    // the fixture itself is named by its own content digest instead.
    assert.match(host.tokens.sha256, /^[0-9a-f]{64}$/, `${host.version} tokens.sha256 must be a source digest`)
    const text = readFileSync(join(import.meta.dirname, 'fixtures', host.tokens.fixture), 'utf8')
    const declarations = text.split('\n').filter((line) => line.startsWith('--dsw-'))
    assert.ok(declarations.length > 100, `${host.tokens.fixture} looks truncated (${declarations.length} declarations)`)
    assert.deepEqual(declarations, [...new Set(declarations)].sort(), `${host.tokens.fixture} must be sorted and deduplicated`)
    if (host.version.startsWith('0.3.0-rc.')) {
      const own = createHash('sha256').update(text, 'utf8').digest('hex')
      assert.equal(host.tokens.fixture, `host-tokens-${own.slice(0, 12)}.css`, 'the token fixture is named by its own content digest')
    }
  }
})

// cordis / schemastery are NOT tuple-bounded the way the dsh-* packages are: the
// leading `^4.0.2` / `^3.18.2` segments already admit every 4.x / 3.x version, so
// the appended `>=4.2.0 <4.3.0-0` / `>=3.20.0 <3.21.0-0` only widen admission —
// the meaningful horizon is the next MAJOR, and that is what stays asserted.
await report.check('cordis / schemastery peers keep the next major out under both semantics', () => {
  for (const [name, versions] of [
    ['@deepseek-ai/cordis', ['5.0.0-0', '5.0.0']],
    ['@deepseek-ai/schemastery', ['4.0.0-0', '4.0.0']],
  ]) {
    const range = pkg.peerDependencies[name]
    for (const version of versions) {
      for (const [label, loose] of SEMANTICS) {
        assert.equal(semver.satisfies(version, range, { includePrerelease: loose }), false,
          `${name}@${version} must not be admitted under ${label}: ${range}`)
      }
    }
  }
})

await report.check('devDependencies mirror the peer ranges', () => {
  for (const name of ['@deepseek-ai/cordis', '@deepseek-ai/dsh-settings', '@deepseek-ai/dsh-tools', '@deepseek-ai/schemastery']) {
    assert.equal(pkg.devDependencies[name], pkg.peerDependencies[name],
      `${name} dev range drifted from peer range`)
  }
})

report.finish()
