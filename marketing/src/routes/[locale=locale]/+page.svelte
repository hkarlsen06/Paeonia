<script lang="ts">
  import type { ClassValue } from 'svelte/elements';
  import DayMarker from '#lib/components/DayMarker.svelte';
  import HandwrittenNote from '#lib/components/HandwrittenNote.svelte';
  import Icon, { type IconName } from '#lib/components/Icon.svelte';
  import PageHead from '#lib/components/PageHead.svelte';
  import PartnerPill from '#lib/components/PartnerPill.svelte';
  import PhoneScreenshot from '#lib/components/PhoneScreenshot.svelte';
  import SiteShell from '#lib/components/SiteShell.svelte';
  import { appStoreURL, buildLocalizedPath } from '#lib/paths.ts';

  let { data } = $props();
  const { meta, hero, film, morning, question, evening, games, everyday, visit, together, memories, next, privacy, faq, contact } = $derived(data.dictionary.marketing);
  const [titleStart, titleEnd] = $derived(hero.title.split(hero.titleEmphasis));
  const screen = (name: string) => `/screens/${name}.webp`;
  const art = (name: string) => `/art/${name}.webp`;
  const liveIcons: IconName[] = ['radio', 'dice-5', 'phone', 'hourglass'];
  // One sticker per item, in dictionary order.
  const everydayArt = ['heart', 'pencil', 'peony-bud'];
  const visitArt = ['wax-seal', 'calendar'];
  // Elena's note comes first, then yours.
  const quoteArt = ['elena', 'hjalmar'];
</script>

<!-- The left padding is wider than the pill's 26px curve, so the square icon sits on the straight part. -->
{#snippet storeButton(className: ClassValue = '')}
  <a
    href={appStoreURL}
    class={[
      'store-button inline-flex h-13 items-center justify-center gap-3 whitespace-nowrap rounded-full bg-[#f27eb2] pl-8 pr-10 max-[350px]:pl-5 max-[350px]:pr-7 text-base font-semibold text-[#2a0b1e]',
      className,
    ]}
  >
    <img src="/brand/app-icon.webp" alt="" width="28" height="28" class="size-7 shrink-0 rounded-[22.5%]" />
    {hero.primaryCta}
  </a>
{/snippet}

{#snippet glow(className: ClassValue)}
  <div
    aria-hidden="true"
    class={[
      'pointer-events-none absolute -z-10 rounded-full bg-[radial-gradient(circle,color-mix(in_srgb,var(--color-brand-pink)_42%,transparent),color-mix(in_srgb,var(--color-brand-pink)_16%,transparent)_40%,transparent_70%)]',
      className,
    ]}
  ></div>
{/snippet}

{#snippet sticker(name: string, className: ClassValue, tilt = 0)}
  <img
    src={art(name)}
    alt=""
    aria-hidden="true"
    loading="lazy"
    decoding="async"
    style:rotate={`${tilt}deg`}
    class={['pointer-events-none absolute drop-shadow-[0_18px_30px_rgba(10,2,8,0.55)]', className]}
  />
{/snippet}

{#snippet chapterIntro(id: string, title: string, description: string)}
  <h2 {id} class="mx-auto mt-6 max-w-[18ch] text-balance text-4xl font-semibold leading-[1.06] tracking-[-0.04em] sm:text-6xl">{title}</h2>
  <p class="mx-auto mt-5 max-w-[46ch] text-pretty text-lg leading-relaxed text-text-secondary sm:text-xl">{description}</p>
{/snippet}

{#snippet pointList(points: readonly string[])}
  <ul class="mt-8 space-y-3">
    {#each points as point (point)}
      <li class="flex gap-3 text-base leading-7 text-text-secondary">
        <span aria-hidden="true" class="mt-[0.7rem] h-1.5 w-1.5 shrink-0 rounded-full bg-brand-highlight"></span>
        {point}
      </li>
    {/each}
  </ul>
{/snippet}

{#snippet phonePair(screens: readonly { src: string; alt: string }[])}
  <div class="relative isolate flex justify-center">
    {@render glow('left-1/2 top-1/2 h-[44rem] w-[44rem] -translate-x-1/2 -translate-y-1/2')}
    <div data-motion class="phone-pair flex w-full max-w-[33rem] items-start lg:max-w-[min(30rem,calc((100dvh-14rem)/1.4))]">
      {#each screens as shot, index (shot.src)}
        <PhoneScreenshot
          src={screen(shot.src)}
          alt={shot.alt}
          class={['w-[56%]', index > 0 ? '-ml-[12%] mt-[18%] rotate-2' : '-rotate-2']}
        />
      {/each}
    </div>
  </div>
{/snippet}

<PageHead title={meta.title} description={meta.description} page={{ locale: data.locale }} />

<svelte:head>
  <script src="/motion.js" type="module"></script>
  <script src="/film.js" type="module"></script>
</svelte:head>

<SiteShell locale={data.locale}>
  <main class="text-text-primary">
    <section class="relative isolate overflow-x-clip px-5 sm:px-8">
      <div
        class="mx-auto grid w-full max-w-[68rem] grid-cols-1 items-center gap-12 pb-16 pt-6 sm:pt-10 lg:min-h-[calc(100dvh-5rem)] lg:grid-cols-[minmax(0,1fr)_26rem] lg:gap-16 lg:py-12 xl:grid-cols-[minmax(0,1fr)_29rem]"
      >
        <div class="@container sm:max-lg:text-center">
          <h1 class="text-balance text-[clamp(2.5rem,14cqw,5rem)] font-semibold leading-[1.04] tracking-[-0.04em]">
            {titleStart}<em
              class="bg-[linear-gradient(100deg,#f59ac4,var(--color-brand-pink)_45%,#c4a1ff)] bg-clip-text not-italic text-transparent">{hero.titleEmphasis}</em
            >{titleEnd}
            <span class="mt-3 block text-[clamp(1.0625rem,6cqw,2.125rem)] font-medium leading-tight tracking-[-0.025em]">
              {hero.subtitle}
            </span>
          </h1>
          <p class="mt-6 max-w-[34ch] text-pretty text-lg leading-relaxed text-text-secondary sm:text-xl sm:max-lg:mx-auto">
            {hero.description}
          </p>
          <div class="mt-10 hidden flex-wrap items-center gap-x-7 gap-y-4 lg:flex">
            {@render storeButton()}
            <a href="#film" class="film-link inline-flex items-center gap-1.5 text-base font-medium text-text-muted transition-colors hover:text-text-primary">
              {hero.secondaryCta}
              <Icon name="arrow-down" class="h-4 w-4" />
            </a>
          </div>
          <p class="mt-4 hidden pl-8 text-sm text-text-muted lg:block">{hero.note}</p>
        </div>

        <div data-motion="running" class="hero-art relative isolate mx-auto w-[min(74vw,26rem)] lg:w-[90%] xl:w-[96%]">
          <div class="phone-pair flex items-start">
            <PhoneScreenshot
              src={screen(hero.screenshots[0].src)}
              alt={hero.screenshots[0].alt}
              priority
              class="w-[58%] -rotate-[5deg]"
            />
            <PhoneScreenshot
              src={screen(hero.screenshots[1].src)}
              alt={hero.screenshots[1].alt}
              priority
              class="-ml-[16%] mt-[14%] w-[58%] rotate-[4deg]"
            />
          </div>
          {@render sticker('peony-pair', 'bouquet -bottom-[4%] -left-[8%] w-[42%] sm:-left-[13%]', -6)}
          {@render sticker('heart', 'heartbeat -top-[4%] right-[6%] w-[16%]', 12)}
          {@render sticker('petal-pink', 'petal -left-[14%] top-[42%] w-[7%] sm:-left-[21%] sm:top-[27%] sm:w-[8%]', -22)}
          {@render sticker('petal-lavender', 'petal -right-[13%] top-[69%] w-[6%] sm:-right-[15%] lg:max-xl:-right-[11%]', 28)}
        </div>
      </div>
    </section>

    <section id="film" aria-labelledby="film-heading" class="relative isolate scroll-mt-4 overflow-x-clip px-5 pb-10 pt-6 sm:px-8 lg:pb-16 lg:pt-12">
      {@render glow('left-1/2 top-1/2 h-[40rem] w-[40rem] -translate-x-1/2 -translate-y-1/2 lg:h-[56rem] lg:w-[56rem]')}
      <div class="mx-auto mb-10 max-w-3xl text-center lg:mb-14">
        <h2 id="film-heading" class="text-balance text-4xl font-semibold leading-[1.06] tracking-[-0.04em] sm:text-6xl">{film.title}</h2>
        <p class="mx-auto mt-5 max-w-[40ch] text-pretty text-lg leading-relaxed text-text-secondary sm:text-xl">{film.description}</p>
      </div>
      <div data-motion class="relative mx-auto w-[min(80vw,22rem,calc(75dvh*886/1920))] lg:w-[calc(75dvh*886/1920)]">
        <video
          src={`/film/paeonia-${data.locale}.mp4`}
          poster={`/film/paeonia-${data.locale}.webp`}
          width="886"
          height="1920"
          preload="none"
          muted
          loop
          playsinline
          controls
          aria-label={film.label}
          class="block h-auto w-full rounded-[2rem] shadow-[0_40px_90px_-24px_rgba(8,1,5,0.85)] ring-1 ring-white/12"
        ></video>
        {@render sticker('peony', '-left-14 bottom-[12%] z-10 w-[34%] sm:-left-24', -8)}
        {@render sticker('petal-pink', 'petal -right-8 top-[18%] z-10 w-[12%]', 20)}
        {@render sticker('petal-lavender', 'petal -right-6 top-[60%] z-10 w-[10%] sm:-right-14', -15)}
      </div>
    </section>

    <section id="morning" aria-labelledby="morning-heading" class="scroll-mt-4 overflow-x-clip px-5 pt-10 text-center sm:px-8 lg:pt-16">
      <DayMarker {...morning.marker} />
      {@render chapterIntro('morning-heading', morning.title, morning.description)}
      <div class="mt-12 flex justify-center bg-[radial-gradient(ellipse_60%_70%_at_50%_50%,color-mix(in_srgb,var(--color-brand-pink)_30%,transparent),transparent_70%)] py-10 sm:mt-14 sm:py-14">
        <HandwrittenNote locale={data.locale} />
      </div>
    </section>

    <section id="question" aria-labelledby="question-heading" class="scroll-mt-4 overflow-x-clip px-3 pt-10 sm:px-6">
      <div
        class="relative isolate mx-auto max-w-[78rem] overflow-hidden rounded-[2.5rem] px-5 py-14 ring-1 ring-white/10 sm:px-10 sm:py-20 lg:px-14 grid grid-cols-[minmax(0,1fr)] items-center gap-14 bg-[radial-gradient(120%_90%_at_100%_0%,color-mix(in_srgb,var(--color-brand-pink)_22%,transparent),transparent_60%),linear-gradient(180deg,#3a1030,#2a0b24)] lg:grid-cols-2 lg:gap-20"
      >
        <div>
          <h2 id="question-heading" class="text-balance text-3xl font-semibold tracking-[-0.03em] sm:text-4xl lg:text-[2.75rem] lg:leading-[1.1]">
            {question.title}
          </h2>
          <p class="mt-5 max-w-[46ch] text-pretty text-lg leading-relaxed text-text-secondary">{question.description}</p>
          <figure class="mx-[calc(-1*var(--radius-3xl)/pi)] mt-9 rounded-3xl bg-white/[0.06] p-6 ring-1 ring-white/10 sm:p-7">
            <p class="text-base leading-6 text-text-muted">{question.quote.prompt}</p>
            <blockquote class="mt-3 text-pretty font-serif text-2xl leading-snug sm:text-[1.75rem]">{question.quote.text}</blockquote>
            <figcaption class="mt-5 flex items-center gap-3 text-base font-semibold">
              <img src={art('elena')} alt="" width="36" height="36" loading="lazy" class="size-9 rounded-full" />
              {question.quote.by}
            </figcaption>
          </figure>
          {@render pointList(question.points)}
        </div>
        {@render phonePair(question.screens)}
      </div>
    </section>

    <section id="evening" aria-labelledby="evening-heading" class="scroll-mt-4 overflow-x-clip px-5 pt-10 sm:px-8 lg:pt-20">
      <DayMarker {...evening.marker} />
      <div class="mx-auto mt-6 grid max-w-[68rem] grid-cols-[minmax(0,1fr)] items-center gap-14 lg:grid-cols-[minmax(0,1fr)_22rem] lg:mt-12 lg:gap-20">
        <div>
          <div class="flex flex-col items-center text-center lg:items-start lg:text-left">
            <h2 id="evening-heading" class="max-w-[18ch] text-balance text-4xl font-semibold leading-[1.06] tracking-[-0.04em] sm:text-6xl">
              {evening.title}
            </h2>
            <p class="mt-5 max-w-[46ch] text-pretty text-lg leading-relaxed text-text-secondary sm:text-xl">{evening.description}</p>
          </div>
          <ul class="mt-12 grid gap-x-10 gap-y-8 sm:grid-cols-2">
            {#each evening.items as item, index (item.title)}
              <li class="flex items-center gap-4">
                <span class="flex h-11 w-11 shrink-0 items-center justify-center rounded-xl bg-white/[0.06] ring-1 ring-white/10">
                  <Icon name={liveIcons[index]} class="h-5 w-5 text-brand-highlight" />
                </span>
                <div>
                  <h3 class="text-base font-semibold tracking-[-0.01em]">{item.title}</h3>
                  <p class="mt-0.5 text-pretty text-base leading-6 text-text-secondary">{item.description}</p>
                </div>
              </li>
            {/each}
          </ul>
        </div>
        <div data-motion class="relative isolate mx-auto w-full max-w-[22rem]">
          {@render glow('left-1/2 top-1/2 h-[44rem] w-[44rem] -translate-x-1/2 -translate-y-1/2')}
          <PartnerPill copy={evening.pill} />
          <PhoneScreenshot src={screen(evening.screenshot.src)} alt={evening.screenshot.alt} class="mx-auto w-[min(72vw,19rem)] rotate-2" />
        </div>
      </div>
    </section>

    <section id="games" aria-labelledby="games-heading" class="scroll-mt-4 overflow-x-clip px-3 pt-16 sm:px-6 lg:pt-24">
      <div
        class="relative isolate mx-auto max-w-[78rem] overflow-hidden rounded-[2.5rem] bg-[radial-gradient(80%_60%_at_15%_0%,color-mix(in_srgb,var(--color-brand-pink)_35%,transparent),transparent_60%),radial-gradient(70%_60%_at_95%_20%,rgba(167,139,250,0.3),transparent_60%),linear-gradient(180deg,#4a1638,#2f0f2a)] px-5 py-14 ring-1 ring-white/10 sm:px-10 sm:py-20 lg:px-14"
      >
        <div class="grid grid-cols-[minmax(0,1fr)] gap-10 lg:grid-cols-[minmax(0,1.25fr)_minmax(0,1fr)] lg:items-center lg:gap-16">
          <div class="lg:order-last">
            <h2 id="games-heading" class="text-balance text-3xl font-semibold tracking-[-0.03em] sm:text-4xl lg:text-[3.25rem] lg:leading-[1.05]">
              {games.title}
            </h2>
            <p class="mt-5 max-w-[40ch] text-pretty text-lg leading-relaxed text-white/80">{games.description}</p>
          </div>
          <div
            data-motion
            class="game-phones -mx-5 flex snap-x snap-mandatory gap-5 overflow-x-auto px-5 pb-10 pt-4 [scrollbar-width:none] sm:-mx-10 sm:px-10 lg:mx-0 lg:grid lg:grid-cols-3 lg:items-start lg:gap-5 lg:overflow-visible lg:p-0"
          >
            {#each games.screens as shot, index (shot.src)}
              <PhoneScreenshot
                src={screen(shot.src)}
                alt={shot.alt}
                class={['w-[min(58vw,14rem)] shrink-0 snap-center lg:w-auto', index % 2 === 1 ? 'lg:mt-14 lg:rotate-2' : 'lg:-rotate-2']}
              />
            {/each}
          </div>
        </div>

        <h3 class="mt-10 text-base font-medium text-white/70 lg:mt-20">{games.listHeading}</h3>
        <!-- Each item fills its row, so icons line up across the row and every text is centered on its icon. -->
        <ul class="mt-6 grid grid-cols-2 gap-x-5 gap-y-5 sm:gap-x-10 sm:gap-y-8 lg:grid-cols-3">
          {#each games.list as game (game.name)}
            <li class="flex items-center gap-3 sm:gap-5">
              <img
                src={art(game.art)}
                alt=""
                loading="lazy"
                decoding="async"
                class="h-12 w-12 shrink-0 object-contain drop-shadow-[0_8px_12px_rgba(30,4,22,0.45)] sm:h-18 sm:w-18"
              />
              <div class="min-w-0">
                <p class="text-base font-semibold leading-6 text-text-primary sm:text-lg">{game.name}</p>
                <p class="mt-0.5 hidden text-pretty text-base leading-6 text-white/75 sm:block">{game.description}</p>
              </div>
            </li>
          {/each}
        </ul>
      </div>
    </section>

    <section aria-labelledby="everyday-heading" class="px-5 pt-20 sm:px-8 sm:pt-28">
      <div class="mx-auto max-w-6xl">
        <h2 id="everyday-heading" class="text-balance text-3xl font-semibold tracking-[-0.03em] sm:text-4xl">{everyday.title}</h2>
        <ul class="mt-10 grid gap-x-12 gap-y-9 sm:grid-cols-3">
          {#each everyday.items as item, index (item.title)}
            <li class="art-card flex items-center gap-5 sm:block">
              <img
                src={art(everydayArt[index])}
                alt=""
                loading="lazy"
                decoding="async"
                class="card-art h-14 w-14 shrink-0 object-contain drop-shadow-[0_10px_16px_rgba(10,2,8,0.5)] sm:h-16 sm:w-16"
              />
              <div>
                <h3 class="text-lg font-semibold tracking-[-0.02em] sm:mt-5">{item.title}</h3>
                <p class="mt-2 max-w-[36ch] text-base leading-7 text-text-secondary">{item.description}</p>
              </div>
            </li>
          {/each}
        </ul>
      </div>
    </section>

    <section id="visit" aria-labelledby="visit-heading" class="scroll-mt-4 overflow-x-clip px-3 pt-16 sm:px-6 lg:pt-24">
      <div class="px-2 text-center">
        <DayMarker {...visit.marker} />
        {@render chapterIntro('visit-heading', visit.title, visit.description)}
      </div>
      <div class="mx-auto mt-12 grid max-w-5xl grid-cols-[minmax(0,1fr)] items-center gap-12 px-2 sm:mt-16 lg:grid-cols-2 lg:gap-20">
        <div data-motion class="relative isolate flex justify-center">
          {@render glow('left-1/2 top-1/2 h-[40rem] w-[40rem] -translate-x-1/2 -translate-y-1/2')}
          <PhoneScreenshot src={screen(visit.screenshot.src)} alt={visit.screenshot.alt} class="w-[min(72vw,19rem)] -rotate-2" />
        </div>
        <ul class="space-y-10">
          {#each visit.points as point, index (point)}
            <li class="flex items-center gap-6">
              <img src={art(visitArt[index])} alt="" loading="lazy" decoding="async" class="h-20 w-20 shrink-0 object-contain drop-shadow-[0_12px_20px_rgba(10,2,8,0.5)] sm:h-24 sm:w-24" />
              <p class="max-w-[24ch] text-pretty text-xl font-medium leading-snug text-text-primary sm:text-2xl">{point}</p>
            </li>
          {/each}
        </ul>
      </div>
    </section>

    <section
      id="together"
      aria-labelledby="together-heading"
      class="mt-16 overflow-x-clip bg-[radial-gradient(ellipse_75%_50%_at_50%_58%,color-mix(in_srgb,var(--color-brand-pink)_38%,transparent),color-mix(in_srgb,var(--color-brand-pink)_10%,transparent)_48%,transparent_72%)] px-5 pb-28 text-center sm:px-8 sm:pb-40 lg:mt-24"
    >
      <DayMarker art="heart" landing />
      <h2
        id="together-heading"
        class="mx-auto mt-8 max-w-[14ch] text-balance bg-[linear-gradient(100deg,#fff_20%,#f8b4d4_60%,#d6c1ff)] bg-clip-text pb-2 text-5xl font-semibold leading-[1.02] tracking-[-0.045em] text-transparent sm:text-8xl"
      >
        {together.title}
      </h2>
      <p class="mx-auto mt-6 max-w-[40ch] text-pretty text-lg leading-relaxed text-text-secondary sm:text-xl">{together.description}</p>
      <img src={art('peony-pair')} alt="" loading="lazy" decoding="async" class="mx-auto mt-10 w-52 drop-shadow-[0_18px_30px_rgba(10,2,8,0.55)] sm:w-72" />
    </section>

    <section id="memories" aria-labelledby="memories-heading" class="scroll-mt-4 overflow-x-clip px-3 sm:px-6">
      <div class="px-2 text-center">
        <DayMarker {...memories.marker} art="photo-stack" />
        {@render chapterIntro('memories-heading', memories.title, memories.description)}
      </div>
      <div
        class="relative isolate mx-auto max-w-[78rem] overflow-hidden rounded-[2.5rem] px-5 py-14 ring-1 ring-white/10 sm:px-10 sm:py-20 lg:px-14 mt-12 grid grid-cols-[minmax(0,1fr)] items-center gap-14 bg-[radial-gradient(120%_90%_at_0%_0%,rgba(167,139,250,0.22),transparent_60%),linear-gradient(180deg,#2f1238,#240b2a)] sm:mt-14 lg:grid-cols-2 lg:gap-20"
      >
        {@render phonePair(memories.screens)}
        <div>
          {#each memories.quotes as quote, index (quote.by)}
            <figure class={[index > 0 && 'mt-8 border-t border-white/12 pt-8']}>
              <blockquote class="text-pretty font-serif text-2xl leading-snug sm:text-[1.75rem]">{quote.text}</blockquote>
              <figcaption class="mt-4 flex items-center gap-3 text-base font-semibold">
                <img src={art(quoteArt[index])} alt="" width="36" height="36" loading="lazy" class="size-9 rounded-full" />
                {quote.by}
              </figcaption>
            </figure>
          {/each}
          {@render pointList(memories.points)}
        </div>
      </div>
    </section>

    <section
      id="next"
      aria-labelledby="next-heading"
      class="scroll-mt-4 overflow-x-clip bg-[radial-gradient(ellipse_70%_55%_at_50%_55%,color-mix(in_srgb,var(--color-brand-pink)_30%,transparent),color-mix(in_srgb,var(--color-brand-pink)_9%,transparent)_48%,transparent_74%)] px-5 pb-24 pt-10 text-center sm:px-8 sm:pb-36 lg:pt-16"
    >
      <div data-motion class="relative mx-auto max-w-4xl">
        {@render sticker('petal-pink', 'petal left-[4%] top-[38%] w-9 sm:left-[8%] sm:w-12', -20)}
        {@render sticker('petal-lavender', 'petal right-[4%] top-[24%] w-8 sm:right-[10%] sm:w-10', 25)}
        <DayMarker {...next.marker} />
        {@render chapterIntro('next-heading', next.title, next.description)}
        {@render storeButton('mt-10 max-lg:hidden')}
      </div>
    </section>

    <section aria-labelledby="privacy-heading" class="px-5 sm:px-8">
      <div
        class="mx-auto grid max-w-6xl gap-10 py-16 sm:py-20 lg:grid-cols-[minmax(0,22rem)_minmax(0,1fr)] lg:items-center lg:gap-20"
      >
        <div>
          <img src={art('wax-seal')} alt="" loading="lazy" decoding="async" class="mb-6 w-20 drop-shadow-[0_12px_20px_rgba(10,2,8,0.5)]" />
          <h2 id="privacy-heading" class="text-balance text-3xl font-semibold tracking-[-0.03em] sm:text-4xl">{privacy.heading}</h2>
          <p class="mt-4 max-w-[46ch] text-pretty text-base leading-7 text-text-secondary">{privacy.description}</p>
          <a
            href={buildLocalizedPath(data.locale, 'privacy')}
            class="mt-6 inline-flex items-center gap-1.5 text-sm font-medium text-text-primary transition-colors hover:text-brand-highlight"
          >
            {privacy.link}
            <Icon name="arrow-right" class="h-3.5 w-3.5" />
          </a>
        </div>
        <ul class="grid gap-x-10 gap-y-7 sm:grid-cols-2 sm:gap-y-10">
          {#each privacy.items as item (item.title)}
            <li>
              <h3 class="text-base font-semibold tracking-[-0.01em] sm:text-lg">{item.title}</h3>
              <p class="mt-1 text-pretty text-base leading-7 text-text-secondary">{item.description}</p>
            </li>
          {/each}
        </ul>
      </div>
    </section>

    <section id="faq" aria-labelledby="faq-heading" class="scroll-mt-4 px-5 sm:px-8">
      <div
        class="mx-auto grid max-w-6xl gap-10 border-t border-white/8 py-16 sm:py-20 lg:grid-cols-[minmax(0,22rem)_minmax(0,1fr)] lg:gap-20"
      >
        <div class="lg:sticky lg:top-12 lg:self-start">
          <h2 id="faq-heading" class="text-balance text-3xl font-semibold tracking-[-0.03em] sm:text-4xl">{faq.heading}</h2>
          <a
            href={`mailto:${data.dictionary.legal.contactEmail}`}
            class="mt-6 inline-flex items-center gap-1.5 text-sm font-medium text-text-primary transition-colors hover:text-brand-highlight"
          >
            {faq.contactLink}
            <Icon name="arrow-right" class="h-3.5 w-3.5" />
          </a>
        </div>

        <div class="divide-y divide-white/10">
          {#each faq.items as item, index (item.question)}
            <details name="faq" open={index === 0} class="group">
              <summary
                class="group/question flex cursor-pointer list-none items-start gap-4 py-5 group-first:pt-0 sm:gap-6 sm:py-6 [&::-webkit-details-marker]:hidden"
              >
                <span
                  class="mt-1 w-6 shrink-0 text-xs font-medium tabular-nums text-text-muted transition-colors group-open:text-brand-highlight sm:mt-1.5"
                >
                  {String(index + 1).padStart(2, '0')}
                </span>
                <span class="flex-1 text-base font-medium text-text-primary transition-colors group-hover/question:text-brand-highlight sm:text-lg">
                  {item.question}
                </span>
                <Icon
                  name="plus"
                  class="mt-1 h-4 w-4 shrink-0 text-text-muted motion-safe:transition-transform motion-safe:duration-200 group-open:rotate-45 group-open:text-text-primary sm:mt-1.5"
                />
              </summary>
              <div class="space-y-3 pb-6 pl-10 pr-8 sm:pl-12">
                {#each item.answers as answer (answer)}
                  <p class="text-base leading-7 text-text-secondary">{answer}</p>
                {/each}
              </div>
            </details>
          {/each}
        </div>
      </div>
    </section>

    <section class="px-3 pb-8 pt-4 sm:px-6 lg:pb-28">
      <div
        data-motion
        class="relative isolate mx-auto flex max-w-4xl flex-col items-center overflow-hidden px-6 pt-10 text-center lg:rounded-[2.5rem] lg:bg-[linear-gradient(110deg,#3a0f2a_0%,#6b1d4b_55%,#b8407a_100%)] lg:pb-16 lg:ring-1 lg:ring-white/10"
      >
        {@render sticker('petal-pink', 'petal left-[8%] top-10 w-10', -20)}
        {@render sticker('petal-lavender', 'petal right-[10%] top-16 w-8', 25)}
        <img src={art('peony')} alt="" loading="lazy" decoding="async" class="w-28 drop-shadow-[0_16px_24px_rgba(10,2,8,0.45)]" />
        <h2 class="mt-4 text-balance text-3xl font-semibold tracking-[-0.03em] sm:text-4xl">{contact.heading}</h2>
        {@render storeButton('mt-8 max-lg:hidden')}
      </div>
    </section>

    <div
      class="download-bar pointer-events-none sticky z-30 flex flex-col items-center px-5 pb-[calc(env(safe-area-inset-bottom)+0.75rem)] pt-3 lg:hidden"
    >
      {@render storeButton('pointer-events-auto')}
      <p class="mt-2 text-center text-xs text-text-muted">{hero.note}</p>
    </div>
  </main>
</SiteShell>
