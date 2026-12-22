<script lang="ts">
  import type { Dictionary } from '#lib/i18n/dictionaries/index.ts';

  let { copy }: { copy: Dictionary['marketing']['evening']['pill'] } = $props();
</script>

<div aria-hidden="true" class="pill pointer-events-none absolute left-[4%] top-1/3 z-10">
  <div class="glass flex w-fit items-center rounded-full">
    <div class="relative p-1">
      <img src="/art/elena.webp" alt="" width="44" height="44" class="size-11 rounded-full -outline-offset-2 outline-[1.5px] outline-[#e85d86]/80" />
      <span class="absolute right-0 bottom-0 size-4 rounded-full border-2 border-background bg-[#82baa5]"></span>
      <span class="unread absolute -right-1 -top-1 grid size-5 place-items-center rounded-full bg-brand-highlight text-xs font-bold text-text-inverse">1</span>
    </div>
    <div class="callout grid">
      <div class="min-w-0 overflow-hidden">
        <div class="grid w-max items-center whitespace-nowrap px-3 text-xs font-semibold text-text-secondary">
          <div class="typing col-start-1 row-start-1 flex items-center gap-2">
            <span class="flex gap-[3px]">
              {#each [0, 150, 300] as delay}
                <span class="dot size-[5px] rounded-full bg-current" style:animation-delay={`${delay}ms`}></span>
              {/each}
            </span>
            {copy.typing}
          </div>
          <div class="message col-start-1 row-start-1">
            {copy.chat}
            <div class="mt-0.5 text-[1.0625rem] leading-5 font-normal text-text-primary">{copy.message}</div>
          </div>
        </div>
      </div>
    </div>
  </div>
  <div class="place glass mt-2 flex h-7 w-fit items-center gap-1 rounded-full pl-2 pr-3 text-xs font-semibold">
    <img src="/art/ludo.webp" alt="" width="20" height="20" class="size-5 object-contain" />
    {copy.place}
  </div>
</div>

<style>
  .glass {
    background: linear-gradient(155deg, rgb(84 52 77 / 78%), rgb(31 14 29 / 84%));
    box-shadow: inset 0 1px 1px rgb(255 255 255 / 28%), inset 0 0 0 1px rgb(255 255 255 / 12%), 0 4px 12px rgb(20 4 13 / 25%);
    backdrop-filter: blur(18px) saturate(150%);
  }

  .place, .typing {
    opacity: 0;
  }

  @media (prefers-reduced-motion: no-preference) {
    /* As in PresencePillLayer, the face stays put and the place gives way to a chat preview. */
    .pill {
      --cycle: 12s ease-in-out infinite;
    }

    .place {
      transform-origin: top left;
      animation: place var(--cycle);
    }

    .callout {
      animation: expand var(--cycle);
    }

    .typing {
      animation: typing var(--cycle);
    }

    .dot {
      animation: pulse 500ms ease-in-out infinite alternate;
    }

    .message, .unread {
      animation: message var(--cycle);
    }
  }

  @keyframes place {
    0%, 25%, 100% { opacity: 1; transform: scale(1); }
    28%, 97% { opacity: 0; transform: scale(0.85); }
  }

  @keyframes expand {
    0%, 27%, 97%, 100% { grid-template-columns: 0fr; }
    31%, 93% { grid-template-columns: 1fr; }
  }

  @keyframes pulse {
    from { opacity: 0.4; transform: scale(0.65); }
    to { opacity: 1; transform: scale(1); }
  }

  @keyframes typing {
    0%, 28%, 52%, 100% { opacity: 0; }
    31%, 50% { opacity: 1; }
  }

  @keyframes message {
    0%, 52%, 96%, 100% { opacity: 0; }
    54%, 93% { opacity: 1; }
  }
</style>
