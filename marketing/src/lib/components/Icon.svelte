<!--
Icon shapes from Lucide (https://lucide.dev), ISC License, Copyright (c) 2026 Lucide Icons and Contributors.
Permission to use, copy, modify, and/or distribute this software for any purpose with or without fee is hereby
granted, provided that the above copyright notice and this permission notice appear in all copies.
-->
<script module lang="ts">
  type Shape = [tag: 'path' | 'rect' | 'circle', attributes: Record<string, string>];

  const shapes = {
    'arrow-down': [
      ['path', { d: 'M12 5v14' }],
      ['path', { d: 'm19 12-7 7-7-7' }],
    ],
    'arrow-right': [
      ['path', { d: 'M5 12h14' }],
      ['path', { d: 'm12 5 7 7-7 7' }],
    ],
    'dice-5': [
      ['rect', { width: '18', height: '18', x: '3', y: '3', rx: '2', ry: '2' }],
      ['path', { d: 'M16 8h.01' }],
      ['path', { d: 'M8 8h.01' }],
      ['path', { d: 'M8 16h.01' }],
      ['path', { d: 'M16 16h.01' }],
      ['path', { d: 'M12 12h.01' }],
    ],
    hourglass: [
      ['path', { d: 'M5 22h14' }],
      ['path', { d: 'M5 2h14' }],
      ['path', { d: 'M17 22v-4.172a2 2 0 0 0-.586-1.414L12 12l-4.414 4.414A2 2 0 0 0 7 17.828V22' }],
      ['path', { d: 'M7 2v4.172a2 2 0 0 0 .586 1.414L12 12l4.414-4.414A2 2 0 0 0 17 6.172V2' }],
    ],
    mail: [
      ['path', { d: 'm22 7-8.991 5.727a2 2 0 0 1-2.009 0L2 7' }],
      ['rect', { x: '2', y: '4', width: '20', height: '16', rx: '2' }],
    ],
    phone: [
      [
        'path',
        {
          d: 'M13.832 16.568a1 1 0 0 0 1.213-.303l.355-.465A2 2 0 0 1 17 15h3a2 2 0 0 1 2 2v3a2 2 0 0 1-2 2A18 18 0 0 1 2 4a2 2 0 0 1 2-2h3a2 2 0 0 1 2 2v3a2 2 0 0 1-.8 1.6l-.468.351a1 1 0 0 0-.292 1.233 14 14 0 0 0 6.392 6.384',
        },
      ],
    ],
    plus: [
      ['path', { d: 'M5 12h14' }],
      ['path', { d: 'M12 5v14' }],
    ],
    radio: [
      ['path', { d: 'M16.247 7.761a6 6 0 0 1 0 8.478' }],
      ['path', { d: 'M19.075 4.933a10 10 0 0 1 0 14.134' }],
      ['path', { d: 'M4.925 19.067a10 10 0 0 1 0-14.134' }],
      ['path', { d: 'M7.753 16.239a6 6 0 0 1 0-8.478' }],
      ['circle', { cx: '12', cy: '12', r: '2' }],
    ],
  } satisfies Record<string, Shape[]>;

  export type IconName = keyof typeof shapes;
</script>

<script lang="ts">
  import type { ClassValue } from 'svelte/elements';

  let { name, class: className = '' }: { name: IconName; class?: ClassValue } = $props();
</script>

<svg
  xmlns="http://www.w3.org/2000/svg"
  width="24"
  height="24"
  viewBox="0 0 24 24"
  fill="none"
  stroke="currentColor"
  stroke-width="2"
  stroke-linecap="round"
  stroke-linejoin="round"
  class={className}
  aria-hidden="true"
>
  {#each shapes[name] as [tag, attributes], index (index)}
    <svelte:element this={tag} {...attributes} />
  {/each}
</svg>
