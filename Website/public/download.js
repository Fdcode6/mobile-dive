// Read the same destinations as the static install guide.
const release = {
  mac: document.querySelector('#mac-link').href,
  iphone: document.querySelector('#iphone-link').href,
}

const names = { mac: 'Mac', iphone: 'iPhone' }
const devices = [...document.querySelectorAll('[name=device]')]
const hero = document.querySelector('.hero')
const action = document.querySelector('#get')
const notice = document.querySelector('#availability')
const send = document.querySelector('#send')
const feedback = document.querySelector('.feedback')
const manual = document.querySelector('#manual')
const base = document.querySelector('link[rel=canonical]').href
const canShare = typeof navigator.share === 'function'
const preferred = /iPhone/.test(navigator.userAgent) ? 'iphone' : 'mac'

function show(device) {
  const link = release[device]
  const other = device === 'mac' ? 'iphone' : 'mac'
  hero.dataset.device = device
  for (const input of devices) input.checked = input.value === device

  action.href = link
  action.querySelector('span').textContent = device === 'mac' ? 'Download Mac' : 'Join TestFlight'
  notice.textContent = device === 'mac'
    ? 'Apple silicon · Unzip and move to Applications.'
    : 'Install TestFlight first, then join the beta.'

  send.hidden = false
  send.dataset.target = other
  send.classList.toggle('native', canShare)
  send.querySelector('span').textContent = canShare ? 'Send to ' + names[other] : 'Copy ' + names[other] + ' link'
  feedback.textContent = ''
  manual.hidden = true
}

function restore() {
  const hash = location.hash.slice(1)
  if (hash === 'mac' || hash === 'iphone') show(hash)
  else if (hash !== 'setup') show(preferred)
}

for (const input of devices) {
  input.addEventListener('change', () => {
    show(input.value)
    history.replaceState(null, '', '#' + input.value)
  })
}
window.addEventListener('hashchange', restore)
window.addEventListener('pageshow', restore)
show(preferred)
restore()

send.addEventListener('click', async () => {
  const target = send.dataset.target
  const url = base + '#' + target
  manual.hidden = true
  feedback.textContent = ''
  if (canShare) {
    try {
      await navigator.share({ title: 'Mobile Dive for ' + names[target], url })
      return
    } catch (error) {
      if (error.name === 'AbortError') return
    }
  }
  try {
    await navigator.clipboard.writeText(url)
    if (send.dataset.target === target) feedback.textContent = names[target] + ' link copied.'
  } catch {
    if (send.dataset.target !== target) return
    feedback.textContent = 'Copy this link to your ' + names[target] + '.'
    manual.value = url
    manual.hidden = false
    manual.focus()
    manual.select()
  }
})
