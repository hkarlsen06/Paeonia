<script lang="ts">
  interface Props {
    label?: string;
    /** The number on the calendar page. A marker without one shows `art` instead. */
    value?: string;
    art?: string;
    /** Ends the trail with the plane from Elena's drawing. */
    landing?: boolean;
  }

  let { label, value, art, landing = false }: Props = $props();
  const id = $props.id();
</script>

<!-- The countdown tile from the Us tab, at the end of the dashed trail from Elena's drawing. -->
<div data-motion class="flex flex-col items-center">
  <svg aria-hidden="true" viewBox="0 0 120 160" class="h-32 w-24 overflow-visible sm:h-40 sm:w-30" fill="none" stroke-linecap="round">
    <mask id="{id}-trail" maskUnits="userSpaceOnUse" x="-20" y="-20" width="160" height="200">
      <path class="reveal" pathLength="1" stroke="#fff" stroke-width="14" d={landing ? 'M60 0 C96 22 100 62 66 66 C38 68 40 34 64 40 C90 48 78 88 62 112' : 'M60 0 C100 40 18 84 60 150'} />
    </mask>
    <path
      mask="url(#{id}-trail)"
      stroke="var(--color-brand-highlight)"
      stroke-width="3"
      stroke-dasharray="7 9"
      d={landing ? 'M60 0 C96 22 100 62 66 66 C38 68 40 34 64 40 C90 48 78 88 62 112' : 'M60 0 C100 40 18 84 60 150'}
    />
    {#if landing}
      <g class="plane">
        <g transform="translate(56 132) rotate(112)">
          <path fill="#f5b83d" d="M-3 -4 L-13 -21 L-5 -21 L9 -4 Z M-3 4 L-13 21 L-5 21 L9 4 Z M-17 -2 L-24 -10 L-19 -10 L-10 -2 Z M-17 2 L-24 10 L-19 10 L-10 2 Z" />
          <path fill="#fff7fb" d="M-21 0 C-18 -7 8 -7 15 -5 C21 -3 23 -1 23 0 C23 1 21 3 15 5 C8 7 -18 7 -21 0 Z" />
          <path stroke="var(--color-brand-pink)" stroke-width="2.4" d="M-7 0 h.1 M0 0 h.1 M7 0 h.1" />
        </g>
      </g>
    {/if}
  </svg>
  <p class="flex flex-col items-center">
    {#if value}
      <span class="tile relative grid h-22 w-20 place-items-center overflow-hidden rounded-[1.25rem] pt-5 text-4xl font-bold tabular-nums">{value}</span>
    {:else if art}
      <img src="/art/{art}.webp" alt="" loading="lazy" decoding="async" class="h-24 w-24 object-contain drop-shadow-[0_16px_24px_rgba(10,2,8,0.5)]" />
    {/if}
    {#if label}
      <span class="mt-3 text-base font-semibold text-brand-highlight">{label}</span>
    {/if}
  </p>
</div>

<style>
  .tile {
    background: linear-gradient(180deg, #5d1f45, #3b1130);
    box-shadow: inset 0 0 0 1px rgb(255 255 255 / 12%), 0 18px 34px -12px rgb(8 1 5 / 80%);
  }

  .tile::before {
    content: '';
    position: absolute;
    inset: 0 0 auto;
    height: 1.35rem;
    background: linear-gradient(180deg, #b73a6d, #8d2753);
    box-shadow: inset 0 1px 1px rgb(255 255 255 / 25%), 0 1px 3px rgb(20 3 14 / 45%);
  }

  @media (prefers-reduced-motion: no-preference) {
    .reveal {
      stroke-dasharray: 1;
      animation: draw 1.1s 100ms cubic-bezier(0.4, 0, 0.3, 1) backwards;
    }

    .plane {
      animation: land 700ms 900ms cubic-bezier(0.23, 1, 0.32, 1) backwards;
    }
  }

  @keyframes draw {
    from { stroke-dashoffset: 1; }
  }

  @keyframes land {
    from { transform: translate(14px, -30px); opacity: 0; }
  }
</style>
