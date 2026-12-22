const scenes = new IntersectionObserver((entries) => {
  for (const { target, isIntersecting } of entries) {
    target.dataset.motion = isIntersecting ? 'running' : 'paused';
  }
}, { rootMargin: '0px 0px -80px' });

for (const scene of document.querySelectorAll('[data-motion]')) {
  scenes.observe(scene);
}

// The footer comes right after the bar, so once it shows, the bar has settled.
const bar = document.querySelector('.download-bar');
new IntersectionObserver((entries) => {
  bar.toggleAttribute('data-settled', entries.at(-1).isIntersecting);
}).observe(document.querySelector('footer'));

const hero = document.querySelector('.hero-art');
const phones = hero.querySelector('.phone-pair');
const tilt = matchMedia('(hover: hover) and (pointer: fine) and (prefers-reduced-motion: no-preference)');

hero.addEventListener('pointermove', (event) => {
  if (!tilt.matches || event.pointerType !== 'mouse') return;
  const { left, top, width, height } = hero.getBoundingClientRect();
  const x = (event.clientX - left) / width - 0.5;
  const y = (event.clientY - top) / height - 0.5;
  phones.style.transform = `perspective(1100px) rotateX(${-6 * y}deg) rotateY(${8 * x}deg)`;
});

const reset = () => phones.style.removeProperty('transform');
hero.addEventListener('pointerleave', reset);
tilt.addEventListener('change', reset);
