const screens = {
  listening: ['“What’s 83 times 17?”', 'Mobile Dive listening on iPhone'],
  reply: ['“What’s 83 times 17?”', 'Mobile Dive shows the answer, 1,411'],
  ready: ['“Open Calculator.”', 'Mobile Dive ready to start a call']
};
const buttons = document.querySelectorAll('[data-view]');
const image = document.querySelector('#screen');
buttons.forEach(button => button.addEventListener('click', () => {
  const name = button.dataset.view;
  image.src = '/' + name + '.webp';
  image.alt = screens[name][1];
  document.querySelector('#quote').textContent = screens[name][0];
  buttons.forEach(other => other.setAttribute('aria-pressed', String(other === button)));
}));
