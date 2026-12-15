const film = document.querySelector('#film video');

if (film) {
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  let inView = false;
  let resume = true;
  film.volume = 0.5;
  film.muted = false;

  // Only resume playback we paused ourselves. A pause from the controls sticks.
  film.addEventListener('play', () => {
    if (!film.paused) resume = false;
  });

  function pause() {
    if (film.paused) return;
    resume = true;
    film.pause();
  }

  function play() {
    if (!inView || reducedMotion.matches || !resume) return;
    film.play().catch(tryMuted);
  }

  function tryMuted(error) {
    // Scrolling away can interrupt play() while the file loads.
    if (error.name !== 'NotAllowedError' || !inView || reducedMotion.matches || film.muted) return;
    film.muted = true;
    film.play().catch(() => {});

    const gestures = ['click', 'keydown'];
    const stopListening = () => gestures.forEach((type) => removeEventListener(type, unmute, true));
    function unmute(event) {
      // A click on the film itself belongs to its own controls, so leave the sound to the visitor.
      if (event.target === film) return stopListening();
      if (!inView || film.paused) return;
      stopListening();
      film.muted = false;
    }
    gestures.forEach((type) => addEventListener(type, unmute, true));
  }

  // Scrolling past the film on the way to #games shouldn't start the soundtrack.
  // Once playback starts, keep it going until the film leaves the screen.
  const startAt = 1 / 3;
  let startTimer;
  const observer = new IntersectionObserver((entries) => {
    const { isIntersecting, intersectionRatio } = entries.at(-1);
    clearTimeout(startTimer);
    inView = intersectionRatio >= startAt;
    if (!isIntersecting) pause();
    else if (inView) startTimer = setTimeout(play, 400);
  }, { threshold: [0, startAt] });
  observer.observe(film);
  reducedMotion.addEventListener('change', () => reducedMotion.matches ? pause() : play());
}
