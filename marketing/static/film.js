// Plays the home page film with sound at half volume. The page ships no other script (csr = false).
// Browsers refuse sound before the visitor has used the page, so the film then starts muted
// and gets its sound on the first click or key press while it is on screen.
const film = document.querySelector('#film video');

if (film) {
  film.volume = 0.5;
  film.muted = false;
  film.play().catch(() => {
    film.muted = true;
    film.play().catch(() => {});

    const gestures = ['click', 'keydown'];
    const stopListening = () => gestures.forEach((type) => removeEventListener(type, unmute, true));
    function unmute(event) {
      // A click on the film itself belongs to its own controls, so leave the sound to the visitor.
      if (event.target === film) return stopListening();
      const { top, bottom } = film.getBoundingClientRect();
      if (bottom <= 0 || top >= innerHeight) return;
      stopListening();
      film.muted = false;
    }
    gestures.forEach((type) => addEventListener(type, unmute, true));
  });
}
