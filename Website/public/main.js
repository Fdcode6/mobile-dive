import { validEmail, join, waitlistLive } from './waitlist.js'

const form = document.querySelector('#waitlist')
const email = form.elements.email
const submit = form.querySelector('[type=submit]')
const feedback = document.querySelector('#status')
const confirmation = document.querySelector('.confirmed')
const focusSignup = document.querySelector('.back-to-form')
const page = document.querySelector('link[rel=canonical]').href

for (const button of document.querySelectorAll('[data-open]')) {
  const dialog = document.getElementById(button.dataset.open)
  button.addEventListener('click', () => dialog.showModal())
  dialog.addEventListener('click', event => {
    if (dialog !== event.target) return
    const {left, right, top, bottom} = dialog.getBoundingClientRect()
    if (event.clientX < left || event.clientX > right || event.clientY < top || event.clientY > bottom) dialog.close()
  })
}
focusSignup.addEventListener('click', () => {
  document.querySelector('#how').close()
  email.focus()
})

email.addEventListener('input', () => {
  feedback.textContent = ''
  email.removeAttribute('aria-invalid')
})
form.addEventListener('submit', async event => {
  event.preventDefault()
  if (submit.disabled || form.hidden || form.elements.company_url.value) return
  const value = email.value.trim().toLowerCase()
  if (!validEmail(value)) {
    feedback.textContent = 'Enter a valid email address.'
    email.setAttribute('aria-invalid','true')
    email.focus()
    return
  }
  if (!waitlistLive) {
    feedback.textContent = 'Preview only. No email was saved.'
    return
  }
  const controller = new AbortController()
  const timeout = setTimeout(() => controller.abort(), 12000)
  feedback.textContent = ''
  form.setAttribute('aria-busy','true')
  email.readOnly = submit.disabled = true
  submit.querySelector('span').textContent = 'Joining…'
  try {
    await join(value, controller.signal)
    email.value = ''
    form.hidden = focusSignup.hidden = true
    confirmation.hidden = false
    if (!document.querySelector('dialog[open]')) confirmation.focus({preventScroll:true})
    document.querySelector('.flight').classList.add('joined')
  } catch {
    feedback.textContent = navigator.onLine ? 'Couldn’t save your email. Please try again.' : 'You’re offline. Reconnect and try again.'
  } finally {
    clearTimeout(timeout)
    email.readOnly = submit.disabled = false
    form.removeAttribute('aria-busy')
    submit.querySelector('span').textContent = 'Join waitlist'
  }
})

const native = document.querySelector('#native-share')
const notice = document.querySelector('#copy-status')
const copy = document.querySelector('#copy-link span')
if (navigator.share) native.hidden = false
native.addEventListener('click', async () => {
  try {
    await navigator.share({title:'Mobile Dive',text:'Control your iPhone by voice with Skydive on your Mac.',url:page})
  } catch (e) {
    if (e.name !== 'AbortError') notice.textContent = 'Try copying the link instead.'
  }
})
document.querySelector('#copy-link').addEventListener('click', async () => {
  try {
    await navigator.clipboard.writeText(page)
    copy.textContent = 'Copied!'
    notice.textContent = 'Link copied.'
  } catch {
    notice.textContent = page
    window.getSelection()?.selectAllChildren(notice)
  }
})
document.querySelector('#share').addEventListener('close', () => {
  notice.textContent = ''
  copy.textContent = 'Copy link'
})
