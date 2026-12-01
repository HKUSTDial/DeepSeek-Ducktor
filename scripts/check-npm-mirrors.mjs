#!/usr/bin/env node
// After a publish: does each registry serve deepseek-ducktor@<version>, and is its tarball the released file?
//   node scripts/check-npm-mirrors.mjs <version> <sha256 of deepseek-ducktor.tgz>
// Registries: npmjs, the Tencent mirror (dsh-market's registry for the China download region) and npmmirror.
// For each: packument status, latest tag, whether the version is listed, and the sha256 of its tarball.
// On npmjs also: no gitHead, _resolved or _from in the public manifest; latest = <version> for a release,
// latest != <version> for a prerelease.
// Exit code 0 only when npmjs and Tencent both pass; npmmirror is reported, not required.
// On hosts where IPv6 is broken, Node may give up on a slow IPv4 connect: run with
// NODE_OPTIONS=--network-family-autoselection-attempt-timeout=2000.
import { createHash } from 'node:crypto'

const NAME = 'deepseek-ducktor'
const [version, want] = process.argv.slice(2)
if (!version || !/^[0-9a-f]{64}$/u.test(want ?? '')) {
  console.error('usage: node scripts/check-npm-mirrors.mjs <version> <sha256>')
  process.exit(2)
}
const REGISTRIES = {
  npmjs: { base: 'https://registry.npmjs.org/', required: true },
  tencent: { base: 'https://mirrors.cloud.tencent.com/npm/', required: true },
  npmmirror: { base: 'https://registry.npmmirror.com/', required: false },
}

async function get(url) {
  const t = Date.now()
  try {
    const res = await fetch(url, { headers: { 'cache-control': 'no-cache' }, signal: AbortSignal.timeout(60000) })
    return { status: res.status, body: Buffer.from(await res.arrayBuffer()), ms: Date.now() - t }
  } catch (e) {
    return { status: `ERR ${e.cause?.code || e.name}`, body: null, ms: Date.now() - t }
  }
}

let ok = true
for (const [name, { base, required }] of Object.entries(REGISTRIES)) {
  const fail = (line) => { console.log(`${name}: ${line}`); if (required) ok = false }
  const p = await get(`${base}${NAME}`)
  if (p.status !== 200) { fail(`packument ${p.status} (${p.ms} ms)`); continue }
  const doc = JSON.parse(p.body.toString('utf8'))
  const v = doc.versions?.[version]
  console.log(`${name}: packument 200 (${p.ms} ms) latest=${doc['dist-tags']?.latest} versions=${Object.keys(doc.versions || {}).join(',')}`)
  if (!v) { fail(`  ${version} not listed yet`); continue }
  if (name === 'npmjs') {
    const leaked = ['gitHead', '_resolved', '_from'].filter(k => k in v)
    if (leaked.length) fail(`  the public manifest has ${leaked.join(', ')}`)
    const latest = doc['dist-tags']?.latest
    if (!version.includes('-') && latest !== version) fail(`  latest is ${latest}, not ${version}`)
    if (version.includes('-') && latest === version) fail(`  the prerelease ${version} is on latest`)
  }
  const t = await get(v.dist.tarball)
  if (t.status !== 200) { fail(`  tarball ${t.status} (${t.ms} ms) ${v.dist.tarball}`); continue }
  const sha = createHash('sha256').update(t.body).digest('hex')
  const same = sha === want
  console.log(`  tarball 200 (${t.ms} ms) bytes=${t.body.length} sha256=${sha} ${same ? '= the released file' : 'DIFFERS from the released file'}`)
  if (!same && required) ok = false
}
process.exit(ok ? 0 : 1)
