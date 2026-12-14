// From the repository root: scripts/ensure-deps scripts/render && node scripts/render-brand.mjs
import { copyFile, mkdir, readFile } from 'node:fs/promises';
import { chromium } from './lib/render-deps.mjs';

await mkdir('design/brand/previews', { recursive: true });
const browser = await chromium.launch();
try {
  for (const suffix of ['', '-no']) {
    const name = `58860_Paeonia_RM-01${suffix}`;
    const source = `design/brand/web/${name}`;
    const card = suffix ? 'brand/opengraph-image-no.png' : 'opengraph-image.png';
    await copyFile(`${source}.svg`, `marketing/static/brand/paeonia-lockup${suffix}.svg`);

    const page = await browser.newPage({ viewport: { width: 300, height: 206 } });
    const logo = await readFile(`${source}.svg`, 'base64');
    await page.setContent(`<body style="margin:0"><img width="300" src="data:image/svg+xml;base64,${logo}">`);
    await page.screenshot({ path: `${source}.png`, omitBackground: true });
    await page.setViewportSize({ width: 1200, height: 630 });
    await page.addStyleTag({ content: `
      body {
        display: grid;
        place-items: center;
        height: 100vh;
        background: radial-gradient(ellipse 100% 80% at 50% -15%, #ef509429, transparent 60%), #280b1d;
      }
      img { width: 600px; }
    ` });
    await page.screenshot({ path: `marketing/static/${card}` });
    await page.screenshot({ path: `design/brand/previews/${name}.jpg`, quality: 95 });
    await page.close();
  }
} finally {
  await browser.close();
}
