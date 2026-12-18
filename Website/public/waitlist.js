const base = 'projects/mobile-dive/databases/(default)/documents'
const domain = /^[a-z0-9!#$%&'*+/=?^_`{|}~.-]{1,64}@[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*\.[a-z]{2,63}$/
export function validEmail(email) {
  return email.length <= 254 && domain.test(email) && !/^\.|\.\.|\.@/.test(email)
}
export async function entry(email) {
  const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(email))
  const key = Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, '0')).join('')
  return {
    update: { name: base + '/waitlist/' + key, fields: { email: { stringValue: email } } },
    updateTransforms: [{ fieldPath: 'lastRequestedAt', setToServerValue: 'REQUEST_TIME' }]
  }
}
// Keep local previews and forks from submitting to the production waitlist.
// This protects contributors from mistakes. Firestore rules control access.
export const waitlistLive = ['https://mobile-dive.web.app', 'https://mobile-dive.firebaseapp.com']
  .includes(globalThis.location?.origin)

export async function join(email, signal) {
  if (!waitlistLive) throw new Error('Waitlist disabled in preview')
  if (!validEmail(email)) throw new Error('Invalid address')
  const write = await entry(email)
  const res = await fetch('https://firestore.googleapis.com/v1/' + base + ':commit', {
    method: 'POST', credentials: 'omit', referrerPolicy: 'no-referrer', signal,
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ writes: [write] })
  })
  if (!res.ok || !(await res.json()).writeResults?.[0]?.updateTime) throw new Error('Signup not saved')
}
