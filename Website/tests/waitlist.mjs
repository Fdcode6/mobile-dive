import { readFile } from 'node:fs/promises'
import { test } from 'node:test'
import assert from 'node:assert/strict'

const source = await readFile(new URL('../public/waitlist.js', import.meta.url), 'utf8')
const mod = 'data:text/javascript;base64,' + Buffer.from(source).toString('base64')
async function load(origin) {
  globalThis.location = { origin }
  return import(mod + '#' + encodeURIComponent(origin))
}

test('local and fork previews cannot submit an address', async t => {
  const fetch = t.mock.method(globalThis, 'fetch', () => assert.fail('unexpected network request'))
  for (const origin of ['http://127.0.0.1:8878', 'https://mobile-dive.web.app.example.org', 'https://fork.example.org']) {
    const { waitlistLive, join } = await load(origin)
    assert.equal(waitlistLive, false)
    await assert.rejects(join('preview@example.com'), /disabled in preview/)
  }
  assert.equal(fetch.mock.callCount(), 0)
})

test('production uses a stable document key and rejects invalid email', async t => {
  const fetch = t.mock.method(globalThis, 'fetch', async () => ({ ok: true, json: async () => ({writeResults: [{updateTime:'mock'}]}) }))
  const { waitlistLive, join } = await load('https://mobile-dive.web.app')
  assert.equal(waitlistLive, true)
  await assert.rejects(join('bad-address'), /Invalid address/)
  for (let n = 0; n < 2; n++) await join('preview@example.com')
  const calls = fetch.mock.calls
  assert.equal(calls.length, 2)
  const writes = calls.map(call => JSON.parse(call.arguments[1].body).writes[0])
  assert.deepEqual(writes[0], writes[1])
  assert.match(writes[0].update.name, /\/waitlist\/[a-f0-9]{64}$/)
})
