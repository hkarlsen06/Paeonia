<script lang="ts">
  import type { Locale } from '#lib/i18n/config.ts';

  let { locale }: { locale: Locale } = $props();
</script>

<!-- The two notes from the app's WelcomeDoodleInk, one continuous stroke per word. -->
<svg
  data-motion
  viewBox="0 12 100 80"
  role="img"
  aria-label={locale === 'no' ? 'savner deg' : 'miss you'}
  class="w-44 -rotate-6 sm:w-56"
  fill="none"
  stroke="#fbf3f7"
  stroke-width="2"
  stroke-linecap="round"
  stroke-linejoin="round"
>
  {#if locale === 'no'}
    <path pathLength="1" d="M7 37.5 Q12 33 15.3 26.3 C17 36 13 44 9 39 Q14 43 20 34 T28 28 C21 27 16 42 23 42 Q27 42 29.6 27.6 C26 44 32 48 36.6 27.7 Q36 47 41 39 Q46 26 43 28 Q42 29 48 29.4 L44.3 42 C47 25 54 22 51 40 C51 45 57 40 62 34 C67 25 59 24 58 35 C57 46 66 45 71 26.7 L74 29 Q70 48 78 36.8" />
    <path class="second" pathLength="1" d="M26 69 Q33 59 39 58 C29 57 25 74 34 71 Q40 69 46.6 47 C39 68 38 80 50 65 C57 58 50 52 47 65 C45 77 54 72 58 60 L61.6 58 C54 55 50 74 58 71 Q62 71 64.4 57.6 C63 68 56 90 50 85 C46 80 62 76 67 67.5" />
  {:else}
    <path pathLength="1" d="M9.3 37 Q22 12 17.5 42 C21 22 28 22 23.7 42 C27 22 34 22 31 40 Q33 48 42 26.3 C37 44 43 49 51 25 C53 37 46 45 44 39 Q49 44 54 35 L59.4 25 C61 37 54 45 52.4 39 Q56 43 64 35" />
    <path class="dot" pathLength="1" stroke-width="2.8" d="M43.4 19.3 l.65 -.5" />
    <path class="second" pathLength="1" d="M18.6 60.4 Q22 54 24.5 55 C19 73 28 76 33.4 54.3 C32 68 24 88 19.2 83.6 C15 79 32 72 38 63.6 Q44 55 46.6 54.6 C37 54 33 72 44 69.4 C53 67 49 51 44.5 56.2 Q46 57 57.7 56.6 C52 72 59 77 65.4 54.3 Q61 77 69 64" />
  {/if}
  <g stroke="var(--color-brand-highlight)" transform={locale === 'no' ? 'translate(79 72)' : 'translate(81 71)'}>
    <path class="heart" pathLength="1" stroke-width="2.3" d="M0 0 C-15 -15 -2 -23 2 -12 C6 -24 20 -17 .5 1" />
    <path class="shine" pathLength="1" d="M8 -24 l.25 -4.5 M10 -23.5 l3 -3 M11 -21 l3 .25" />
  </g>
</svg>

<style>
  @media (prefers-reduced-motion: no-preference) {
    path {
      stroke-dasharray: 1;
      animation: write 750ms 80ms linear backwards;
    }

    .dot { animation-duration: 80ms; animation-delay: 880ms; }
    .second { animation-duration: 700ms; animation-delay: 1s; }
    .heart { animation-duration: 350ms; animation-delay: 1.9s; }
    .shine { animation-duration: 220ms; animation-delay: 2.32s; }
  }

  @keyframes write {
    from { stroke-dashoffset: 1; }
  }
</style>
