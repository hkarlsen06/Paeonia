import adapter from '@sveltejs/adapter-static';
import { sveltekit } from '@sveltejs/kit/vite';
import tailwindcss from '@tailwindcss/vite';
import { defineConfig } from 'vite';

export default defineConfig({
  // A build writes to out/. Without this, every build would reload pages open in the dev server.
  server: { watch: { ignored: ['**/out/**'] } },
  plugins: [
    tailwindcss(),
    sveltekit({
      compilerOptions: {
        runes: ({ filename }) => (filename.split(/[/\\]/).includes('node_modules') ? undefined : true),
      },
      // Cloudflare Pages serves out/ (pages_build_output_dir in the root wrangler.toml).
      adapter: adapter({ pages: 'out', assets: 'out' }),
      paths: { origin: 'https://paeonia.no' },
      prerender: { entries: ['*', '/en/', '/no/'] },
      // Each page gets this policy as a meta tag with the hashes of the inline scripts that build emits,
      // which a static _headers file cannot know. frame-ancestors is in static/_headers, because a meta tag cannot set it.
      // Pages have inline style attributes, so styles need 'unsafe-inline'.
      csp: {
        mode: 'hash',
        directives: {
          'default-src': ['self'],
          'script-src': ['self'],
          'style-src': ['self', 'unsafe-inline'],
          'object-src': ['none'],
          'base-uri': ['self'],
          'form-action': ['self'],
        },
      },
    }),
  ],
});
