<script lang="ts">
  import { defaultLocale, locales, type Locale } from '#lib/i18n/config.ts';
  import { getMarketingDictionary } from '#lib/i18n/dictionaries/index.ts';
  import { buildLocalizedPath } from '#lib/paths.ts';

  interface Props {
    title: string;
    description?: string;
    /**
     * A page that exists in every locale names its locale and path. It then gets a canonical link,
     * links to its other languages, and its own social preview.
     */
    page?: { locale: Locale; path?: string };
    noindex?: boolean;
  }

  let { title, description, page, noindex = false }: Props = $props();
  const site = 'https://paeonia.no';
  const urlFor = (locale: Locale) => `${site}${buildLocalizedPath(locale, page?.path)}`;
  const url = $derived(page ? urlFor(page.locale) : undefined);
  const locale = $derived(page?.locale ?? defaultLocale);
  const meta = $derived(getMarketingDictionary(locale).marketing.meta);
  const shareTitle = $derived(page?.path ? title : meta.ogTitle);
  const shareDescription = $derived(page?.path ? description : meta.ogDescription);
  const image = $derived(locale === 'no' ? `${site}/brand/opengraph-image-no.png` : `${site}/opengraph-image.png`);
  const ogLocales: Record<Locale, string> = { en: 'en_US', no: 'nb_NO' };
</script>

<svelte:head>
  <title>{title}</title>
  {#if description}<meta name="description" content={description} />{/if}
  {#if noindex}<meta name="robots" content="noindex, nofollow" />{/if}
  {#if page}
    <link rel="canonical" href={url} />
    {#each locales as locale (locale)}
      <link rel="alternate" hreflang={locale} href={urlFor(locale)} />
    {/each}
    <link rel="alternate" hreflang="x-default" href={urlFor(defaultLocale)} />
    <meta property="og:locale" content={ogLocales[page.locale]} />
  {/if}
  <meta property="og:title" content={shareTitle} />
  {#if shareDescription}<meta property="og:description" content={shareDescription} />{/if}
  <meta property="og:url" content={url ?? `${site}/`} />
  <meta property="og:site_name" content="Paeonia" />
  <meta property="og:image" content={image} />
  <meta property="og:image:width" content="1200" />
  <meta property="og:image:height" content="630" />
  <meta property="og:image:alt" content={meta.ogImageAlt} />
  <meta property="og:type" content="website" />
  <meta name="twitter:card" content="summary_large_image" />
  <meta name="twitter:title" content={shareTitle} />
  {#if shareDescription}<meta name="twitter:description" content={shareDescription} />{/if}
  <meta name="twitter:image" content={image} />
  <meta name="twitter:image:alt" content={meta.ogImageAlt} />
</svelte:head>
