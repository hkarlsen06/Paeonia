// Playwright and three.js live in scripts/render, which `scripts/ensure-deps scripts/render` installs,
// so the renderers in scripts/ resolve them from there.
import { createRequire } from 'node:module';
import path from 'node:path';

const require = createRequire(new URL('../render/package.json', import.meta.url));

function load(name) {
  try {
    return require.resolve(name);
  } catch (error) {
    if (error.code !== 'MODULE_NOT_FOUND') throw error;
    throw new Error(`Cannot find ${name}. Run scripts/ensure-deps scripts/render first.`, { cause: error });
  }
}

export const { chromium } = require(load('playwright'));
export const threeDir = path.resolve(load('three'), '../..');
