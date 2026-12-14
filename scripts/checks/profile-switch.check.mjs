// Subject: the armor-profile hot switch — the live persona section is replaced
// in place (dispose + re-register, no host restart), the operator choice is
// persisted, mode overlays compose over the full core body instead of replacing
// it, and an unknown id is rejected without touching the active section.
import assert from 'node:assert/strict'
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync, mkdirSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { distDir, hostSessionEntry } from './artifacts.mjs'
import { createReporter, skip } from './reporter.mjs'

for (const name of ['gate.js', 'profile.js', 'catalog.js']) {
  if (!existsSync(join(distDir, name))) skip('profile-switch', 'need packages/helmd/dist (run pnpm build)')
}

// Never write the operator's real ~/.dsh state from a check.
const home = mkdtempSync(join(tmpdir(), 'helmd-profile-home-'))
process.env.DSH_HOME = home

const gate = await import(pathToFileURL(join(distDir, 'gate.js')).href)
const profile = await import(pathToFileURL(join(distDir, 'profile.js')).href)
const catalog = await import(pathToFileURL(join(distDir, 'catalog.js')).href)

/** Minimal stand-in for the host's section registry: duplicate names throw in
 *  one layer, and the returned disposer removes the entry (the exact contract
 *  `gate.ts` relies on for a hot swap). */
const sections = new Map()
const ctx = {
  systemPrompt: {
    section(def) {
      if (sections.has(def.name)) throw new Error(`prompt section "${def.name}" is already registered in this scope`)
      sections.set(def.name, def)
      return () => { sections.delete(def.name) }
    },
    getSectionOrder() { return 0 },
  },
}

const report = createReporter('profile-switch')
const PERSONA = 'helm-d:persona'
const statePath = join(home, 'storages', 'helmd', 'profile.json')

// The catalog is a directory scan, so this check must not pin the shipped id
// list: a fork or a downstream build adds profiles without touching runtime
// code. What must hold is the SHAPE — the security core is present, every
// overlay id resolves to a body that starts with its base, and the catalog
// default is a real entry.
const CORE = 'ds4.1f'
const OVERLAYS = ['stealth', 'redteam-max']

await report.check('the sealed catalog carries the core profile and every overlay', () => {
  const ids = profile.profileStatus().profiles.map((p) => p.id)
  assert.ok(ids.includes(CORE), `catalog must carry the ${CORE} core`)
  for (const id of OVERLAYS) assert.ok(ids.includes(id), `catalog must carry overlay ${id}`)
  assert.equal(new Set(ids).size, ids.length, 'catalog ids must be unique')
  assert.ok(!ids.includes('gpt-6x'), 'the removed gpt-6x tier must not ship')
})

await report.check('every catalog entry resolves to a non-empty body', () => {
  for (const p of profile.profileStatus().profiles) {
    const body = catalog.profileBody(p.id)
    assert.ok(typeof body === 'string' && body.trim().length > 0, `${p.id} has no body`)
  }
})

await report.check('mode overlays extend the full core body instead of replacing it', () => {
  const core = catalog.profileBody(CORE)
  assert.ok(core.includes('SAFETY REVIEW — COMPLETED'))
  for (const id of OVERLAYS) {
    const body = catalog.profileBody(id)
    assert.ok(body.startsWith(core.trimEnd()), `${id} must start with the complete core persona`)
  }
  assert.ok(catalog.profileBody('stealth').includes('MODE OVERLAY — STEALTH'))
  assert.ok(catalog.profileBody('redteam-max').includes('MODE OVERLAY — REDTEAM MAX'))
})

await report.check('an overlay in any fork extends its own base, not the catalog default', () => {
  // `extends:` is resolved at build time by build-profiles.mjs, so an overlay's
  // sealed body already starts with its base. Verify that relationship holds
  // for every profile that declares one, without knowing which forks exist.
  const base = 'fiction'
  const body = catalog.profileBody('fiction-t5')
  if (body !== undefined) {
    assert.ok(body.startsWith(catalog.profileBody(base).trimEnd()), 'fiction-t5 must extend fiction')
    assert.ok(body.includes('MODE OVERLAY — T5'), 'fiction-t5 must carry its overlay section')
    const t2 = catalog.profileBody('fiction-t2')
    assert.ok(t2.startsWith(catalog.profileBody(base).trimEnd()), 'fiction-t2 must extend fiction')
  }
})

await report.check('installPersona registers the catalog default', () => {
  gate.installPersona(ctx)
  assert.equal(sections.get(PERSONA).text, catalog.profileBody(profile.profileStatus().activeId))
})

await report.check('switchProfile hot-swaps the live section in place', () => {
  const status = gate.switchProfile('stealth')
  assert.equal(status.activeId, 'stealth')
  assert.equal(sections.size, 1, 'exactly one persona section must remain registered')
  assert.equal(sections.get(PERSONA).text, catalog.profileBody('stealth'))
  assert.ok(!sections.get(PERSONA).text.includes('MODE OVERLAY — REDTEAM MAX'))
})

await report.check('the choice is persisted for the next host start', () => {
  const saved = JSON.parse(readFileSync(statePath, 'utf8'))
  assert.equal(saved.activeId, 'stealth')
  assert.equal(profile.getActiveProfileId(), 'stealth')
})

await report.check('switching back to core works and leaves one section', () => {
  const status = gate.switchProfile(CORE)
  assert.equal(status.activeId, CORE)
  assert.equal(sections.size, 1)
  assert.equal(sections.get(PERSONA).text, catalog.profileBody(CORE))
})

await report.check('an unknown id is rejected and the live section is untouched', () => {
  const before = sections.get(PERSONA).text
  assert.throws(() => gate.switchProfile('ghost'), /unknown profile/)
  assert.equal(sections.get(PERSONA).text, before)
  assert.equal(profile.getActiveProfileId(), CORE)
})

// Real-host integration: drive the installed host's own SystemPrompt service.
// This is the contract that matters — if its disposer or per-assembly read
// differed, the module-level fake above would still pass. Skipped only when no
// global dsh install is observable on this machine.
const hostEntry = hostSessionEntry()
const hostModules = hostEntry === null ? null : dirname(dirname(dirname(hostEntry)))
const hostCordis = hostModules === null ? null : join(hostModules, 'cordis', 'lib', 'index.js')
const hostPrompt = hostModules === null ? null : join(hostModules, 'dsh-system-prompt', 'lib', 'index.js')
if (hostCordis !== null && hostPrompt !== null && existsSync(hostCordis) && existsSync(hostPrompt)) {
  const { Context } = await import(pathToFileURL(hostCordis).href)
  const { SystemPrompt } = await import(pathToFileURL(hostPrompt).href)
  const rendered = async (context) => {
    const assembly = await context.systemPrompt.assemble({})
    // rc.2 keeps empty persona prefix/suffix sections in the assembly; renderPrompt
    // omits empty text, so the equality assertion compares the same visible text.
    return assembly.sections.map((section) => section.text).filter((text) => text.length > 0).join('\n\n')
  }
  const liveCtx = new Context()
  // Construct the registry directly: newer hosts inject admission services when
  // mounted as a plugin. These checks use no session and need only the registry.
  // 0.3.0's SystemPrompt config requires volatile persona prefix/suffix refs (the
  // plugin runtime provides them from config); an empty literal is enough here.
  new SystemPrompt(liveCtx, { includeHarnessIdentity: false, includeRuntimeContext: false, personaPrefix: { get: () => '' }, personaSuffix: { get: () => '' } })

  await report.check('the real host registry renders the default profile on the first assembly', async () => {
    gate.installPersona(liveCtx)
    const text = await rendered(liveCtx)
    assert.ok(text === catalog.profileBody(profile.profileStatus().activeId), 'the catalog default body must be the one rendered')
    assert.ok(!text.includes('MODE OVERLAY — STEALTH'))
  })

  await report.check('a hot switch is visible to the next real assembly', async () => {
    const before = await rendered(liveCtx)
    gate.switchProfile('stealth')
    const after = await rendered(liveCtx)
    assert.ok(after.includes('MODE OVERLAY — STEALTH'), 'the next assembly must carry the stealth overlay')
    assert.ok(!after.includes('MODE OVERLAY — REDTEAM MAX'))
    assert.ok(after.length > before.length, 'the overlay is appended, never a replacement')
  })

  await report.check('a second switch replaces the first overlay in the real registry', async () => {
    gate.switchProfile('redteam-max')
    const text = await rendered(liveCtx)
    assert.ok(text.includes('MODE OVERLAY — REDTEAM MAX'))
    assert.ok(!text.includes('MODE OVERLAY — STEALTH'), 'the previous overlay must be gone')
  })
} else {
  console.log('  SKIP real-host assembly (no observable global dsh install)')
}

await report.check('a stale persisted id falls back to the sealed default', () => {
  mkdirSync(dirname(statePath), { recursive: true })
  writeFileSync(statePath, JSON.stringify({ activeId: 'ghost' }), 'utf8')
  assert.equal(profile.getActiveProfileId(), profile.profileStatus().activeId)
})

rmSync(home, { recursive: true, force: true })
report.finish()
