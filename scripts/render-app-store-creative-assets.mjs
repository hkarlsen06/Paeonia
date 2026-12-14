#!/usr/bin/env node
// Render App Store Creative Assets for iOS 27+:
//   - Product Page Header (21:9, 3840 x 1646 opaque RGB PNG, Art Safe Area 1646 x 661)
//   - Search Results (3:2, 3840 x 2560 opaque RGB PNG, Art Safe Area 2168 x 1030)
//
// Usage:
//   node scripts/render-app-store-creative-assets.mjs [--captures <raw-dir>] [--output <out-dir>] [--preview-dir <dir>]
import { execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { mkdir, mkdtemp, readFile, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { checkPNG } from './lib/app-store-connect.mjs';
import { launch, MODELS, threeImports } from './lib/device3d.mjs';
import { chromium, threeDir } from './lib/render-deps.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

const HEADER_SIZE = [3840, 1646];
const HEADER_SAFE = { x: 1097, y: 493, w: 1646, h: 661 };

const SEARCH_SIZE = [3840, 2560];
const SEARCH_SAFE = { x: 836, y: 765, w: 2168, h: 1030 };

const MIME_TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.svg': 'image/svg+xml',
  '.ttf': 'font/ttf',
};

const ASSETS = {
  font: path.join(root, 'scripts/assets/app-store/Fraunces72ptSuperSoft-SemiBold.ttf'),
  markSvg: path.join(root, 'design/app-icon/source/concepts/paeonia-app-icon-mark-content-tight.svg'),
  appIcon: path.join(root, 'ios/PaeoniaApp/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png'),
  headerTable: path.join(root, 'scripts/assets/app-store/creative/header-table.jpg'),
  headerIslands: path.join(root, 'scripts/assets/app-store/creative/header-islands.jpg'),
  peonyPair: path.join(root, 'ios/PaeoniaApp/Resources/Assets.xcassets/Welcome/WelcomePeonyPair.imageset/WelcomePeonyPair.png'),
  envelope: path.join(root, 'ios/PaeoniaApp/Resources/Assets.xcassets/Home/HomeEnvelopeSealed.imageset/HomeEnvelopeSealed.png'),
  waxSealLavender: path.join(root, 'ios/PaeoniaApp/Resources/Assets.xcassets/Home/HomeWaxSealLavender.imageset/HomeWaxSealLavender.png'),
  waxSealPink: path.join(root, 'ios/PaeoniaApp/Resources/Assets.xcassets/Home/HomeWaxSealPink.imageset/HomeWaxSealPink.png'),
  heart: path.join(root, 'ios/PaeoniaApp/Resources/Assets.xcassets/Home/HomeHeart.imageset/HomeHeart.png'),
  photoStack: path.join(root, 'ios/PaeoniaApp/Resources/Assets.xcassets/Memories/MemoriesPhotoStack.imageset/MemoriesPhotoStack.png'),
  petalPink: path.join(root, 'ios/PaeoniaApp/Resources/Assets.xcassets/Welcome/WelcomePetalPink.imageset/WelcomePetalPink.png'),
  petalLavender: path.join(root, 'ios/PaeoniaApp/Resources/Assets.xcassets/Welcome/WelcomePetalLavender.imageset/WelcomePetalLavender.png'),
  petalRose: path.join(root, 'ios/PaeoniaApp/Resources/Assets.xcassets/Welcome/WelcomePetalRose.imageset/WelcomePetalRose.png'),
  pencil: path.join(root, 'ios/PaeoniaApp/Resources/Assets.xcassets/GameHub/GameHubDrawAndGuessPencil.imageset/GameHubDrawAndGuessPencil.png'),
};

const SEARCH_LOCALES = {
  'en-US': {
    headline: 'Built for <em>two.</em>',
    subline: 'And we intend to keep it that way.',
    appName: 'Paeonia: For Couples',
    appSubtitle: 'Questions, drawings and games',
    getLabel: 'Get',
  },
  no: {
    headline: 'Laget for <em>to.</em>',
    subline: 'Og sånn skal vi ha det',
    appName: 'Paeonia: For par',
    appSubtitle: 'Spørsmål, tegninger og spill',
    getLabel: 'Hent',
  },
};

// Keep gendered pronouns out of App Store copy, matching scripts/render-3d-screenshots.mjs.
const GENDERED = /\b(he|him|his|she|her|hers|han|ham|hans|hun|henne|hennes)\b/i;
for (const [locale, copy] of Object.entries(SEARCH_LOCALES)) {
  for (const text of [copy.headline, copy.subline]) {
    const match = text.replace(/<[^>]+>/g, ' ').match(GENDERED);
    if (match) throw new Error(`Gendered pronoun "${match[0]}" in ${locale}: ${text}`);
  }
}

function defaultCapturesDir() {
  const local = path.join(root, 'ios/ASConnectScreenshots/1.0.0/raw');
  if (existsSync(local)) return local;
  try {
    const commonDir = execFileSync('git', ['rev-parse', '--git-common-dir'], { cwd: root, encoding: 'utf8' }).trim();
    const repoRoot = path.resolve(root, commonDir, '..');
    const shared = path.join(repoRoot, 'ios/ASConnectScreenshots/1.0.0/raw');
    if (existsSync(shared)) return shared;
  } catch {
    // Fall back to local path below so error message stays clear.
  }
  return local;
}

function upscaleWithFfmpeg(srcPath, dstPath, targetWidth) {
  execFileSync(
    'ffmpeg',
    [
      '-y',
      '-loglevel', 'error',
      '-i', srcPath,
      '-vf', `scale=${targetWidth}:-1:flags=lanczos+accurate_rnd+full_chroma_int,unsharp=5:5:0.35:3:3:0.0`,
      '-frames:v', '1',
      dstPath,
    ],
    { stdio: 'pipe' },
  );
}

// Opens a routed page serving /three/*, /asset/<key>, /capture/*, and /tmp/*.
async function openAssetPage(browser, { width, height, html, capturesDir, extraAssets = {} }) {
  const tab = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1 });
  const assetMap = { ...ASSETS, ...extraAssets };
  await tab.route('http://creative.local/**', async route => {
    const pathname = decodeURIComponent(new URL(route.request().url()).pathname);
    if (pathname === '/' || pathname === '') {
      await route.fulfill({ body: html, contentType: MIME_TYPES['.html'] });
      return;
    }
    const [, scope, ...rest] = pathname.split('/');
    let filePath = null;
    if (scope === 'three') {
      filePath = path.join(threeDir, ...rest);
    } else if (scope === 'capture') {
      filePath = path.join(capturesDir, ...rest);
    } else if (scope === 'asset') {
      filePath = assetMap[rest.join('/')] ?? null;
    }
    if (!filePath) {
      await route.fulfill({ status: 404, body: 'Not found' });
      return;
    }
    await route.fulfill({
      body: await readFile(filePath),
      contentType: MIME_TYPES[path.extname(filePath).toLowerCase()] ?? 'application/octet-stream',
    });
  });
  await tab.goto('http://creative.local/');
  await tab.waitForFunction(() => document.readyState === 'complete');
  return tab;
}

// Renders a single 3D iPhone 17 Pro Max onto a transparent PNG data URL using Three.js.
async function renderPhoneDataURLs(browser, capturesDir, specs) {
  const html = `<!doctype html><html><head><meta charset="utf-8">${threeImports}</head><body style="margin:0;background:transparent"></body></html>`;
  const tab = await openAssetPage(browser, { width: 1600, height: 1600, html, capturesDir });
  await tab.waitForFunction(() => Boolean(window.lib));

  const results = await tab.evaluate(async ({ model, specs }) => {
    const { THREE, RoomEnvironment, RoundedBoxGeometry, mergeVertices } = window.lib;
    const { width, height, depth, radius, bevel: B } = model;
    const glassW = width - 2 * B;
    const glassH = height - 2 * B;
    const pxPerMm = model.ppi / 25.4;

    const outline = (w, h, r) => {
      const s = new THREE.Shape();
      const x = w / 2;
      const y = h / 2;
      s.moveTo(-x + r, -y);
      s.lineTo(x - r, -y); s.quadraticCurveTo(x, -y, x, -y + r);
      s.lineTo(x, y - r); s.quadraticCurveTo(x, y, x - r, y);
      s.lineTo(-x + r, y); s.quadraticCurveTo(-x, y, -x, y - r);
      s.lineTo(-x, -y + r); s.quadraticCurveTo(-x, -y, -x + r, -y);
      return s;
    };

    const renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true, preserveDrawingBuffer: true });
    renderer.setPixelRatio(1);
    renderer.setClearColor(0, 0);
    renderer.toneMapping = THREE.ACESFilmicToneMapping;

    const scene = new THREE.Scene();
    scene.environment = new THREE.PMREMGenerator(renderer).fromScene(new RoomEnvironment(), 0.04).texture;
    const key = new THREE.DirectionalLight('#fff4f9', 2.4);
    key.position.set(-1.5, 2.2, 3.2);
    scene.add(key);
    const rim = new THREE.DirectionalLight('#f27eb2', 1.15);
    rim.position.set(2.4, 1.2, 1.8);
    scene.add(rim);

    const device = new THREE.Group();
    scene.add(device);

    const metal = new THREE.MeshPhysicalMaterial({ color: '#d5ccd3', metalness: 1, roughness: 0.28, clearcoat: 0.45 });
    let frame = new THREE.ExtrudeGeometry(outline(glassW, glassH, radius - B), {
      depth: depth - 2 * B,
      bevelEnabled: true,
      bevelSize: B,
      bevelThickness: B,
      bevelSegments: 12,
      curveSegments: 32,
    });
    frame.deleteAttribute('uv');
    frame.deleteAttribute('normal');
    frame = mergeVertices(frame);
    frame.computeVertexNormals();
    frame.translate(0, 0, -(depth - 2 * B) / 2);
    device.add(new THREE.Mesh(frame, metal));

    const sapphire = new THREE.MeshPhysicalMaterial({ color: '#111318', metalness: 0.2, roughness: 0.1, clearcoat: 1 });
    const { width: bw, depth: bd, radius: br } = model.button;
    for (const [edge, offset, length, isSapphire] of model.buttons) {
      const inset = 0.1 + (isSapphire ? 0.4 : 0);
      const material = isSapphire ? sapphire : metal;
      const button = new THREE.Mesh(new RoundedBoxGeometry(bw, length, bd, 4, br), material);
      button.position.set((edge === 'left' ? -1 : 1) * (width / 2 - inset), height / 2 - offset, 0);
      device.add(button);
    }

    const glassGeometry = new THREE.ShapeGeometry(outline(glassW, glassH, radius - B), 32);
    const uv = glassGeometry.attributes.uv;
    for (let i = 0; i < uv.count; i++) {
      uv.setXY(i, uv.getX(i) / glassW + 0.5, uv.getY(i) / glassH + 0.5);
    }
    const glassMaterial = new THREE.MeshBasicMaterial({ toneMapped: false });
    const glass = new THREE.Mesh(glassGeometry, glassMaterial);
    glass.position.z = depth / 2 + 0.01;
    device.add(glass);

    const fov = 17;
    const out = {};
    for (const spec of specs) {
      const capture = new Image();
      capture.src = `/capture/${spec.capture}`;
      await capture.decode();

      const canvas = document.createElement('canvas');
      canvas.width = Math.round(glassW * pxPerMm);
      canvas.height = Math.round(glassH * pxPerMm);
      const c = canvas.getContext('2d');
      const cw = capture.naturalWidth;
      const ch = capture.naturalHeight;
      const x0 = (canvas.width - cw) / 2;
      const y0 = (canvas.height - ch) / 2;
      c.fillStyle = '#030304';
      c.fillRect(0, 0, canvas.width, canvas.height);
      c.save();
      c.beginPath();
      c.roundRect(x0, y0, cw, ch, model.screenRadius);
      c.clip();
      c.drawImage(capture, x0, y0);
      c.restore();

      if (model.island) {
        const { width: iw, height: ih, top } = model.island;
        c.fillStyle = '#000';
        c.beginPath();
        c.roundRect(canvas.width / 2 - iw / 2, y0 + top, iw, ih, ih / 2);
        c.fill();
      }

      const glare = c.createLinearGradient(0, 0, canvas.width, canvas.height * 0.55);
      glare.addColorStop(0, '#ffffff16');
      glare.addColorStop(0.45, '#ffffff06');
      glare.addColorStop(0.451, '#ffffff00');
      c.fillStyle = glare;
      c.fillRect(0, 0, canvas.width, canvas.height);

      glassMaterial.map?.dispose();
      glassMaterial.map = new THREE.CanvasTexture(canvas);
      glassMaterial.map.colorSpace = THREE.SRGBColorSpace;
      glassMaterial.map.anisotropy = renderer.capabilities.getMaxAnisotropy();
      glassMaterial.needsUpdate = true;

      const devicePx = spec.heightPx;
      const size = Math.ceil(devicePx * 1.42);
      const distance = (height * size / devicePx) / 2 / Math.tan(THREE.MathUtils.degToRad(fov / 2));
      const camera = new THREE.PerspectiveCamera(fov, 1, distance - height, distance + height);
      camera.position.z = distance;
      device.rotation.set(...spec.rotate.map(THREE.MathUtils.degToRad), 'ZYX');
      device.updateMatrixWorld();

      renderer.setSize(size, size, false);
      renderer.render(scene, camera);
      out[spec.id] = { dataURL: renderer.domElement.toDataURL('image/png'), size };
    }
    renderer.dispose();
    return out;
  }, { model: MODELS.iPhone, specs });

  await tab.close();
  return results;
}

// Renders Product Page Header (3840 x 1646, 21:9) with Lanczos-upscaled bespoke 3D artwork,
// balanced dual-partner twilight glow, smooth velvet-plum blending, and micro-grain dithering.
async function renderProductPageHeader(browser, { assetKey, upscaledPath, outPath, mode, capturesDir }) {
  const [W, H] = HEADER_SIZE;
  const html = `<!doctype html><html><head><meta charset="utf-8"><style>
    html, body { margin: 0; width: ${W}px; height: ${H}px; overflow: hidden; background: #190512; }
    canvas { display: block; width: ${W}px; height: ${H}px; }
  </style></head><body><canvas id="c" width="${W}" height="${H}"></canvas></body></html>`;

  const tab = await openAssetPage(browser, {
    width: W,
    height: H,
    html,
    capturesDir,
    extraAssets: { [assetKey]: upscaledPath },
  });

  await tab.evaluate(async ({ W, H, assetKey, mode }) => {
    const c = document.getElementById('c').getContext('2d');
    const img = new Image();
    img.src = `/asset/${assetKey}`;
    await img.decode();

    // Base deep velvet plum
    const base = c.createLinearGradient(0, 0, W, H);
    base.addColorStop(0, '#220818');
    base.addColorStop(0.5, '#190512');
    base.addColorStop(1, '#1c0615');
    c.fillStyle = base;
    c.fillRect(0, 0, W, H);

    if (mode === 'table') {
      // Full edge-to-edge 3840px width (zero side seams!), vertically positioned so the
      // centerpiece (airplane + heart trail + pink & lavender peonies + wax-sealed envelope + mugs)
      // sits squarely in the center of the 21:9 banner and iPhone crop.
      const drawW = W;
      const drawH = Math.round(drawW * (img.naturalHeight / img.naturalWidth));
      const dx = 0;
      const dy = Math.round((H - drawH) / 2) + 52;

      c.drawImage(img, dx, dy, drawW, drawH);

      // Gentle upper-right lavender twilight kiss to harmonize with the warm petal-pink upper-left glow.
      c.save();
      c.globalCompositeOperation = 'screen';
      const lavGlow = c.createRadialGradient(W * 0.87, H * 0.12, 0, W * 0.87, H * 0.12, W * 0.34);
      lavGlow.addColorStop(0, 'rgba(185, 156, 242, 0.24)');
      lavGlow.addColorStop(0.55, 'rgba(130, 82, 185, 0.09)');
      lavGlow.addColorStop(1, 'rgba(0,0,0,0)');
      c.fillStyle = lavGlow;
      c.fillRect(0, 0, W, H);
      c.restore();

      // Soft velvety dark-plum lower fade so iOS App Store product page header transitions smoothly.
      const bottomFade = c.createLinearGradient(0, H * 0.78, 0, H);
      bottomFade.addColorStop(0, 'rgba(20, 4, 15, 0)');
      bottomFade.addColorStop(1, 'rgba(18, 3, 13, 0.56)');
      c.fillStyle = bottomFade;
      c.fillRect(0, H * 0.78, W, H * 0.22);
    } else {
      // "Two Worlds, One Blooming Sky" floating twin-island diorama.
      // Fit the entire twin-island centerpiece + paper airplane cleanly inside the 1646 x 661 safe zone.
      const drawW = 2660;
      const drawH = Math.round(drawW * (img.naturalHeight / img.naturalWidth));
      const dx = Math.round((W - drawW) / 2);
      const dy = Math.round((H - drawH) / 2) + 18;

      // Ambient pink-left & lavender-right twilight sky aura across the full 21:9 width.
      const leftAura = c.createRadialGradient(W * 0.22, H * 0.48, 0, W * 0.22, H * 0.48, W * 0.38);
      leftAura.addColorStop(0, 'rgba(239, 80, 148, 0.24)');
      leftAura.addColorStop(0.6, 'rgba(92, 24, 60, 0.10)');
      leftAura.addColorStop(1, 'rgba(25, 5, 18, 0)');
      c.fillStyle = leftAura;
      c.fillRect(0, 0, W, H);

      const rightAura = c.createRadialGradient(W * 0.78, H * 0.48, 0, W * 0.78, H * 0.48, W * 0.38);
      rightAura.addColorStop(0, 'rgba(185, 156, 242, 0.22)');
      rightAura.addColorStop(0.6, 'rgba(62, 24, 86, 0.10)');
      rightAura.addColorStop(1, 'rgba(25, 5, 18, 0)');
      c.fillStyle = rightAura;
      c.fillRect(0, 0, W, H);

      const off = document.createElement('canvas');
      off.width = W;
      off.height = H;
      const o = off.getContext('2d');
      o.drawImage(img, dx, dy, drawW, drawH);

      o.globalCompositeOperation = 'destination-in';
      const maskX = o.createLinearGradient(dx, 0, dx + drawW, 0);
      maskX.addColorStop(0, 'rgba(0,0,0,0)');
      maskX.addColorStop(0.11, 'rgba(0,0,0,1)');
      maskX.addColorStop(0.89, 'rgba(0,0,0,1)');
      maskX.addColorStop(1, 'rgba(0,0,0,0)');
      o.fillStyle = maskX;
      o.fillRect(0, 0, W, H);

      const maskY = o.createLinearGradient(0, dy, 0, dy + drawH);
      maskY.addColorStop(0, 'rgba(0,0,0,0)');
      maskY.addColorStop(0.08, 'rgba(0,0,0,1)');
      maskY.addColorStop(0.92, 'rgba(0,0,0,1)');
      maskY.addColorStop(1, 'rgba(0,0,0,0)');
      o.fillStyle = maskY;
      o.fillRect(0, 0, W, H);
      c.drawImage(off, 0, 0);

      // Add delicate atmospheric bokeh & twinkling stars in the outer panoramic wings.
      const bokeh = [
        [210, 420, 120, 'rgba(242, 126, 178, 0.15)'],
        [370, 960, 160, 'rgba(239, 80, 148, 0.12)'],
        [520, 620, 75, 'rgba(242, 184, 75, 0.14)'],
        [140, 1180, 95, 'rgba(242, 126, 178, 0.12)'],
        [3610, 440, 130, 'rgba(185, 156, 242, 0.16)'],
        [3420, 990, 155, 'rgba(185, 156, 242, 0.12)'],
        [3300, 590, 80, 'rgba(242, 184, 75, 0.13)'],
        [3680, 1210, 90, 'rgba(242, 126, 178, 0.10)'],
      ];
      c.save();
      c.globalCompositeOperation = 'screen';
      for (const [bx, by, r, col] of bokeh) {
        const g = c.createRadialGradient(bx, by, 0, bx, by, r);
        g.addColorStop(0, col);
        g.addColorStop(1, 'rgba(0,0,0,0)');
        c.fillStyle = g;
        c.beginPath();
        c.arc(bx, by, r, 0, Math.PI * 2);
        c.fill();
      }
      c.restore();
    }

    // Subtle film-grain dithering prevents gradient banding in deep plum areas.
    const imageData = c.getImageData(0, 0, W, H);
    const data = imageData.data;
    let seed = mode === 'table' ? 19 : 37;
    for (let i = 0; i < data.length; i += 4) {
      seed = (seed + 0x6d2b79f5) | 0;
      let t = Math.imul(seed ^ (seed >>> 15), seed | 1);
      t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
      const n = (((t ^ (t >>> 14)) >>> 0) % 3) - 1;
      data[i] = Math.max(0, Math.min(255, data[i] + n));
      data[i + 1] = Math.max(0, Math.min(255, data[i + 1] + n));
      data[i + 2] = Math.max(0, Math.min(255, data[i + 2] + n));
      data[i + 3] = 255;
    }
    c.putImageData(imageData, 0, 0);
  }, { W, H, assetKey, mode });

  await tab.screenshot({ path: outPath });
  await tab.close();
  await checkPNG(outPath, [HEADER_SIZE]);
}

// Renders Search Results (3840 x 2560, 3:2) localized (en-US, no) or pure-visual (universal).
async function renderSearchResults(browser, { locale, variant, phones, capturesDir, outPath }) {
  const [W, H] = SEARCH_SIZE;
  const copy = locale ? SEARCH_LOCALES[locale] : null;
  const markSvg = await readFile(ASSETS.markSvg, 'utf8');

  const sparkleSvg = (x, y, size, color = '#fff6fa', glow = '#ef5094') => `
    <svg style="position:absolute;left:${x - size}px;top:${y - size}px;width:${size * 2}px;height:${size * 2}px;overflow:visible;filter:drop-shadow(0 0 ${Math.round(size * 0.7)}px ${glow})" viewBox="-50 -50 100 100">
      <path d="M0 -46 Q0 0 46 0 Q0 0 0 46 Q0 0 -46 0 Q0 0 0 -46 Z" fill="${color}"/>
    </svg>`;

  let bodyInner;
  if (variant === 'localized') {
    bodyInner = `
      <!-- Subtle map-arc & looping heart flight trail across the background -->
      <svg class="flight-arc" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">
        <defs>
          <linearGradient id="arcGrad" x1="0%" y1="50%" x2="100%" y2="50%">
            <stop offset="0%" stop-color="#f27eb2" stop-opacity="0.06"/>
            <stop offset="30%" stop-color="#f27eb2" stop-opacity="0.45"/>
            <stop offset="65%" stop-color="#f2b84b" stop-opacity="0.62"/>
            <stop offset="100%" stop-color="#b99cf2" stop-opacity="0.12"/>
          </linearGradient>
          <filter id="arcGlow" x="-20%" y="-20%" width="140%" height="140%">
            <feGaussianBlur stdDeviation="10" result="b"/>
            <feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge>
          </filter>
        </defs>
        <!-- Soft orbital distance rings -->
        <circle cx="2680" cy="1280" r="840" fill="none" stroke="rgba(242,126,178,0.08)" stroke-width="3" stroke-dasharray="12 18"/>
        <circle cx="2680" cy="1280" r="1220" fill="none" stroke="rgba(185,156,242,0.07)" stroke-width="3" stroke-dasharray="10 22"/>
        <!-- Playful dashed flight path with clean loop-de-loop -->
        <path d="M 320 560 C 760 350, 1220 350, 1590 500 C 1750 565, 1870 430, 1775 340 C 1685 255, 1595 385, 1720 490 C 1900 635, 2240 530, 2560 400"
              fill="none" stroke="url(#arcGrad)" stroke-width="10" stroke-linecap="round" stroke-dasharray="22 24" filter="url(#arcGlow)"/>
      </svg>

      <!-- Outer-edge atmospheric 3D keepsakes -->
      <img class="prop blur-back" src="/asset/petalPink" style="left:165px;top:290px;width:190px;transform:rotate(-24deg);opacity:0.75">
      <img class="prop blur-back" src="/asset/petalLavender" style="left:3480px;top:310px;width:195px;transform:rotate(28deg);opacity:0.78">
      <img class="prop photo-stack" src="/asset/photoStack" style="left:170px;top:1790px;width:520px;transform:rotate(-13deg);opacity:0.90">
      <img class="prop pencil" src="/asset/pencil" style="left:3310px;top:1880px;width:410px;transform:rotate(-28deg);opacity:0.92">

      <div class="copy-block" lang="${locale}">
        <div class="brand-mark">${markSvg}</div>
        <h1>${copy.headline}</h1>
        <p class="subline">${copy.subline}</p>
      </div>

      <!-- Right 3D iPhone Hero Duo (spaced so both Widget & full 3D Ludo table shine clearly) -->
      <img class="phone phone-back" src="${phones.ludo.dataURL}" style="width:${phones.ludo.size}px;height:${phones.ludo.size}px;left:${2965 - phones.ludo.size / 2}px;top:${1265 - phones.ludo.size / 2}px">
      <img class="phone phone-front" src="${phones.widget.dataURL}" style="width:${phones.widget.size}px;height:${phones.widget.size}px;left:${2250 - phones.widget.size / 2}px;top:${1315 - phones.widget.size / 2}px">

      <!-- Tactile 3D Paeonia Sticker Props orbiting the phones (clear of screen content) -->
      <div class="envelope-group" style="left:2945px;top:345px;transform:rotate(11deg)">
        <img class="envelope-body" src="/asset/envelope" style="width:485px">
        <img class="envelope-seal" src="/asset/waxSealLavender" style="width:128px;left:178px;top:112px">
      </div>
      <img class="prop peony-pair" src="/asset/peonyPair" style="left:1615px;top:1745px;width:635px;transform:rotate(-6deg)">
      <img class="prop heart-float" src="/asset/heart" style="left:1625px;top:520px;width:154px;transform:rotate(-14deg)">

      <!-- Foreground drifting petals & crisp 4-point sparkles -->
      <img class="prop petal-mid" src="/asset/petalPink" style="left:1895px;top:410px;width:112px;transform:rotate(28deg)">
      <img class="prop petal-mid" src="/asset/petalLavender" style="left:3415px;top:1080px;width:122px;transform:rotate(-18deg)">
      <img class="prop blur-fore" src="/asset/petalPink" style="left:3360px;top:2185px;width:225px;transform:rotate(42deg);opacity:0.72">
      <img class="prop blur-fore" src="/asset/petalLavender" style="left:590px;top:2210px;width:185px;transform:rotate(-36deg);opacity:0.55">

      ${sparkleSvg(1830, 315, 32, '#fff6fa', '#f2b84b')}
      ${sparkleSvg(2670, 415, 30, '#fff6fa', '#ef5094')}
      ${sparkleSvg(3420, 770, 26, '#fff6fa', '#b99cf2')}
      ${sparkleSvg(1560, 1690, 22, '#fff6fa', '#f27eb2')}
      ${sparkleSvg(735, 735, 22, '#fff6fa', '#f27eb2')}
    `;
  } else {
    // Pure-visual 3-Phone Showcase (zero headline text, localized screen captures per storefront).
    bodyInner = `
      <svg class="flight-arc" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">
        <defs>
          <linearGradient id="arcGradU" x1="0%" y1="50%" x2="100%" y2="50%">
            <stop offset="0%" stop-color="#f27eb2" stop-opacity="0.08"/>
            <stop offset="30%" stop-color="#f27eb2" stop-opacity="0.52"/>
            <stop offset="55%" stop-color="#f2b84b" stop-opacity="0.65"/>
            <stop offset="85%" stop-color="#b99cf2" stop-opacity="0.45"/>
            <stop offset="100%" stop-color="#b99cf2" stop-opacity="0.08"/>
          </linearGradient>
          <filter id="arcGlowU" x="-20%" y="-20%" width="140%" height="140%">
            <feGaussianBlur stdDeviation="10" result="b"/>
            <feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge>
          </filter>
        </defs>
        <circle cx="1920" cy="1310" r="880" fill="none" stroke="rgba(242,126,178,0.10)" stroke-width="3" stroke-dasharray="14 20"/>
        <circle cx="1920" cy="1310" r="1280" fill="none" stroke="rgba(185,156,242,0.08)" stroke-width="3" stroke-dasharray="12 24"/>
        <!-- Looping flight trail arched cleanly above the 3-phone fan (zero bezel clipping) -->
        <path d="M 430 690 C 840 310, 1210 255, 1455 340 C 1565 380, 1625 270, 1545 205 C 1465 140, 1395 255, 1505 335 C 1765 515, 2560 220, 3360 660"
              fill="none" stroke="url(#arcGradU)" stroke-width="10" stroke-linecap="round" stroke-dasharray="22 24" filter="url(#arcGlowU)"/>
      </svg>

      <!-- Outer flanking 3D keepsakes -->
      <img class="prop blur-back" src="/asset/petalPink" style="left:195px;top:340px;width:205px;transform:rotate(-22deg);opacity:0.75">
      <img class="prop blur-back" src="/asset/petalLavender" style="left:3405px;top:330px;width:210px;transform:rotate(26deg);opacity:0.78">
      <img class="prop photo-stack" src="/asset/photoStack" style="left:215px;top:1655px;width:540px;transform:rotate(-15deg);opacity:0.92">
      <img class="prop pencil" src="/asset/pencil" style="left:3185px;top:1750px;width:450px;transform:rotate(-25deg);opacity:0.94">

      <!-- Dramatic 3-Phone Sculptural Fan -->
      <img class="phone phone-side-left" src="${phones.draw.dataURL}" style="width:${phones.draw.size}px;height:${phones.draw.size}px;left:${1130 - phones.draw.size / 2}px;top:${1350 - phones.draw.size / 2}px">
      <img class="phone phone-side-right" src="${phones.ludo.dataURL}" style="width:${phones.ludo.size}px;height:${phones.ludo.size}px;left:${2710 - phones.ludo.size / 2}px;top:${1350 - phones.ludo.size / 2}px">
      <img class="phone phone-center" src="${phones.widget.dataURL}" style="width:${phones.widget.size}px;height:${phones.widget.size}px;left:${1920 - phones.widget.size / 2}px;top:${1305 - phones.widget.size / 2}px">

      <!-- Tactile 3D Paeonia Sticker Props framing the trio -->
      <div class="envelope-group" style="left:2875px;top:415px;transform:rotate(12deg)">
        <img class="envelope-body" src="/asset/envelope" style="width:475px">
        <img class="envelope-seal" src="/asset/waxSealLavender" style="width:124px;left:175px;top:110px">
      </div>
      <img class="prop peony-pair" src="/asset/peonyPair" style="left:1560px;top:1850px;width:720px;transform:rotate(-2deg)">
      <img class="prop heart-float" src="/asset/heart" style="left:635px;top:565px;width:168px;transform:rotate(-14deg)">
      <img class="prop petal-mid" src="/asset/petalPink" style="left:1345px;top:440px;width:118px;transform:rotate(24deg)">
      <img class="prop petal-mid" src="/asset/petalLavender" style="left:2445px;top:465px;width:120px;transform:rotate(-26deg)">
      <img class="prop blur-fore" src="/asset/petalPink" style="left:3360px;top:2160px;width:230px;transform:rotate(38deg);opacity:0.72">
      <img class="prop blur-fore" src="/asset/petalLavender" style="left:350px;top:2185px;width:205px;transform:rotate(-32deg);opacity:0.65">

      ${sparkleSvg(1605, 225, 32, '#fff6fa', '#f2b84b')}
      ${sparkleSvg(2385, 515, 32, '#fff6fa', '#b99cf2')}
      ${sparkleSvg(1445, 550, 26, '#fff6fa', '#ef5094')}
      ${sparkleSvg(930, 1810, 24, '#fff6fa', '#f27eb2')}
      ${sparkleSvg(2940, 1765, 24, '#fff6fa', '#b99cf2')}
    `;
  }

  const html = `<!doctype html><html><head><meta charset="utf-8"><style>
    * { box-sizing: border-box; margin: 0; }
    @font-face { font-family: FrauncesDisplay; font-weight: 600; src: url(/asset/font); }
    html, body { width: ${W}px; height: ${H}px; overflow: hidden; position: relative; }
    body {
      background:
        radial-gradient(1550px 1250px at 26% 42%, rgba(239, 80, 148, 0.30), transparent 68%),
        radial-gradient(1550px 1350px at 78% 36%, rgba(185, 156, 242, 0.25), transparent 68%),
        radial-gradient(1000px 900px at 66% 62%, rgba(242, 184, 75, 0.13), transparent 65%),
        linear-gradient(118deg, #160410 0%, #2a0a1e 38%, #3c142d 72%, #24081a 100%);
      color: #fbf3f7;
    }
    .grain { position: absolute; inset: 0; pointer-events: none; z-index: 90; mix-blend-mode: overlay; opacity: 0.22; }
    .flight-arc { position: absolute; inset: 0; pointer-events: none; z-index: 2; }

    .copy-block {
      position: absolute;
      left: ${SEARCH_SAFE.x + 20}px;
      top: 50%;
      transform: translateY(-50%);
      width: 900px;
      z-index: 25;
    }
    .brand-mark {
      width: 240px;
      margin-bottom: 62px;
      filter: drop-shadow(0 20px 48px rgba(239, 80, 148, 0.48));
    }
    .brand-mark svg { display: block; width: 100%; height: auto; }
    h1 {
      font-family: FrauncesDisplay, Georgia, serif;
      font-weight: 600;
      font-size: 152px;
      line-height: 1.05;
      letter-spacing: -0.024em;
      color: #fbf3f7;
      text-shadow: 0 16px 52px rgba(18, 3, 12, 0.58);
      white-space: nowrap;
    }
    h1 em {
      font-style: normal;
      color: #f27eb2;
    }
    .subline {
      margin-top: 30px;
      font-family: FrauncesDisplay, Georgia, serif;
      font-weight: 600;
      font-size: 58px;
      white-space: nowrap;
      line-height: 1.26;
      letter-spacing: -0.012em;
      color: rgba(251, 243, 247, 0.84);
    }
    .copy-block:lang(no) .subline { font-size: 70px; }

    .phone { position: absolute; pointer-events: none; }
    .phone-back { z-index: 12; filter: drop-shadow(0 64px 90px rgba(14, 2, 10, 0.72)); }
    .phone-front { z-index: 18; filter: drop-shadow(0 72px 98px rgba(14, 2, 10, 0.80)) drop-shadow(0 0 90px rgba(239, 80, 148, 0.22)); }
    .phone-side-left { z-index: 12; filter: drop-shadow(0 62px 86px rgba(14, 2, 10, 0.72)); }
    .phone-side-right { z-index: 12; filter: drop-shadow(0 62px 86px rgba(14, 2, 10, 0.72)); }
    .phone-center { z-index: 18; filter: drop-shadow(0 78px 104px rgba(14, 2, 10, 0.82)) drop-shadow(0 0 100px rgba(239, 80, 148, 0.26)); }

    .prop { position: absolute; pointer-events: none; }
    .blur-back { z-index: 4; filter: blur(6px) drop-shadow(0 20px 36px rgba(12, 2, 9, 0.55)); }
    .blur-fore { z-index: 35; filter: blur(8px) drop-shadow(0 28px 46px rgba(12, 2, 9, 0.65)); }
    .photo-stack { z-index: 8; filter: drop-shadow(0 40px 56px rgba(12, 2, 9, 0.65)); }
    .pencil { z-index: 14; filter: drop-shadow(0 36px 50px rgba(12, 2, 9, 0.65)); }
    .peony-pair { z-index: 26; filter: drop-shadow(0 44px 60px rgba(12, 2, 9, 0.75)); }
    .heart-float { z-index: 24; filter: drop-shadow(0 28px 42px rgba(239, 80, 148, 0.48)); }
    .petal-mid { z-index: 22; filter: drop-shadow(0 24px 36px rgba(12, 2, 9, 0.52)); }

    .envelope-group { position: absolute; z-index: 24; filter: drop-shadow(0 38px 54px rgba(14, 2, 10, 0.68)); }
    .envelope-body { display: block; }
    .envelope-seal { position: absolute; filter: drop-shadow(0 6px 12px rgba(42, 12, 34, 0.35)); }
  </style></head><body>
    ${bodyInner}
    <canvas class="grain" id="grain" width="960" height="640"></canvas>
  </body></html>`;

  const tab = await openAssetPage(browser, { width: W, height: H, html, capturesDir });
  if (copy) {
    await tab.locator('.copy-block').evaluate(async (block, safe) => {
      await document.fonts.ready;
      const { left, top, right, bottom } = block.getBoundingClientRect();
      if (left < safe.x || top < safe.y || right > safe.x + safe.w || bottom > safe.y + safe.h ||
          block.scrollWidth > block.clientWidth) {
        throw new Error(`Search copy exceeds its safe area for ${block.lang}`);
      }
    }, SEARCH_SAFE);
  }
  await tab.evaluate(async () => {
    await document.fonts.ready;
    await Promise.all([...document.images].map(img => (img.complete ? Promise.resolve() : img.decode())));
    const g = document.getElementById('grain');
    const ctx = g.getContext('2d');
    const img = ctx.createImageData(g.width, g.height);
    let seed = 103;
    for (let i = 0; i < img.data.length; i += 4) {
      seed = (seed + 0x6d2b79f5) | 0;
      let t = Math.imul(seed ^ (seed >>> 15), seed | 1);
      t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
      const v = 120 + (((t ^ (t >>> 14)) >>> 0) % 16);
      img.data[i] = v;
      img.data[i + 1] = v;
      img.data[i + 2] = v;
      img.data[i + 3] = 255;
    }
    ctx.putImageData(img, 0, 0);
  });

  await tab.screenshot({ path: outPath });
  await tab.close();
  await checkPNG(outPath, [SEARCH_SIZE]);
}

// Renders a diagnostic preview sheet showing:
//   1. Safe-area overlays on Product Page Header (table & islands) and Search Results (en-US, no, universal)
//   2. Realistic iPhone App Store Product Page Header + iPhone App Store Search Results cards
async function renderPreviewSheet(browser, { outputs, previewPath, capturesDir }) {
  const W = 2200;
  const H = 2020;
  const extraAssets = {
    hTable: outputs.headerTable,
    hIslands: outputs.headerIslands,
    sEn: outputs.searchEn,
    sNo: outputs.searchNo,
    sUni: outputs.searchShowcaseEn,
  };

  const safeBox = (safe, full) => {
    const l = (safe.x / full[0]) * 100;
    const t = (safe.y / full[1]) * 100;
    const w = (safe.w / full[0]) * 100;
    const h = (safe.h / full[1]) * 100;
    return `left:${l.toFixed(2)}%;top:${t.toFixed(2)}%;width:${w.toFixed(2)}%;height:${h.toFixed(2)}%`;
  };

  const html = `<!doctype html><html><head><meta charset="utf-8"><style>
    * { box-sizing: border-box; margin: 0; }
    body {
      width: ${W}px; height: ${H}px; background: #0e0b10; color: #f6eef3;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif;
      padding: 48px 56px;
    }
    h2 { font-size: 30px; font-weight: 700; margin-bottom: 18px; letter-spacing: -0.02em; color: #fbf3f7; }
    h3 { font-size: 18px; font-weight: 600; color: #d8c2cf; margin-bottom: 10px; }
    .row { display: flex; gap: 36px; margin-bottom: 42px; align-items: flex-start; }
    .panel { position: relative; border-radius: 18px; overflow: hidden; background: #1a0613; box-shadow: 0 20px 50px rgba(0,0,0,0.5); }
    .panel img { display: block; width: 100%; height: auto; }
    .safe {
      position: absolute; border: 3px dashed rgba(102, 245, 198, 0.92);
      background: rgba(102, 245, 198, 0.05); pointer-events: none;
    }
    .safe-tag {
      position: absolute; top: 8px; left: 10px; font-size: 15px; font-weight: 600;
      color: #66f5c6; background: rgba(10, 12, 16, 0.72); padding: 4px 10px; border-radius: 8px;
    }

    /* Realistic iOS 27 App Store mockups */
    .phone-mock {
      width: 470px; border-radius: 44px; overflow: hidden; background: #000;
      border: 8px solid #2b2930; box-shadow: 0 28px 64px rgba(0,0,0,0.65);
      flex: 0 0 auto;
    }
    .pp-hero {
      width: 100%; height: 270px; overflow: hidden; position: relative;
    }
    .pp-hero img {
      position: absolute; left: 50%; top: 50%; transform: translate(-50%, -50%);
      height: 100%; width: auto; min-width: 100%; object-fit: cover;
    }
    .pp-hero::after {
      content: ""; position: absolute; inset: 0;
      background: linear-gradient(to bottom, rgba(0,0,0,0.18) 0%, transparent 25%, transparent 65%, rgba(0,0,0,0.92) 100%);
    }
    .pp-meta {
      display: flex; align-items: center; gap: 16px; padding: 14px 22px 24px; background: #000;
    }
    .app-icon { width: 76px; height: 76px; border-radius: 18px; flex: 0 0 auto; }
    .meta-text { flex: 1; min-width: 0; }
    .meta-title { font-size: 20px; font-weight: 700; color: #fff; }
    .meta-sub { font-size: 14px; color: #9c9ca6; margin-top: 3px; }
    .get-btn {
      background: #0a84ff; color: #fff; font-weight: 700; font-size: 15px;
      padding: 8px 22px; border-radius: 999px;
    }

    .search-mock {
      width: 470px; border-radius: 44px; overflow: hidden; background: #000;
      border: 8px solid #2b2930; padding: 24px 20px 28px;
      box-shadow: 0 28px 64px rgba(0,0,0,0.65); flex: 0 0 auto;
    }
    .search-bar {
      background: #1c1c1e; border-radius: 14px; padding: 11px 16px; color: #98989f;
      font-size: 16px; margin-bottom: 20px;
    }
    .search-header { display: flex; align-items: center; gap: 14px; margin-bottom: 14px; }
    .search-header .app-icon { width: 62px; height: 62px; border-radius: 15px; }
    .search-card { border-radius: 18px; overflow: hidden; }
    .search-card img { display: block; width: 100%; height: auto; }
  </style></head><body>
    <h2>1. Product Page Headers (21:9 · 3840 × 1646 · Safe Area 1646 × 661)</h2>
    <div class="row">
      <div style="flex:1">
        <h3>Option A (Recommended) — Twilight Table for Two</h3>
        <div class="panel">
          <img src="/asset/hTable">
          <div class="safe" style="${safeBox(HEADER_SAFE, HEADER_SIZE)}"><span class="safe-tag">Art Safe Area 1646 × 661</span></div>
        </div>
      </div>
      <div style="flex:1">
        <h3>Option B — Two Worlds, One Blooming Sky</h3>
        <div class="panel">
          <img src="/asset/hIslands">
          <div class="safe" style="${safeBox(HEADER_SAFE, HEADER_SIZE)}"><span class="safe-tag">Art Safe Area 1646 × 661</span></div>
        </div>
      </div>
    </div>

    <h2>2. Search Results Assets (3:2 · 3840 × 2560 · Safe Area 2168 × 1030)</h2>
    <div class="row">
      <div style="flex:1">
        <h3>English (en-US)</h3>
        <div class="panel">
          <img src="/asset/sEn">
          <div class="safe" style="${safeBox(SEARCH_SAFE, SEARCH_SIZE)}"><span class="safe-tag">Safe 2168 × 1030</span></div>
        </div>
      </div>
      <div style="flex:1">
        <h3>Norwegian (no)</h3>
        <div class="panel">
          <img src="/asset/sNo">
          <div class="safe" style="${safeBox(SEARCH_SAFE, SEARCH_SIZE)}"><span class="safe-tag">Safe 2168 × 1030</span></div>
        </div>
      </div>
      <div style="flex:1">
        <h3>3-Phone Showcase (en-US, No Headline)</h3>
        <div class="panel">
          <img src="/asset/sUni">
          <div class="safe" style="${safeBox(SEARCH_SAFE, SEARCH_SIZE)}"><span class="safe-tag">Safe 2168 × 1030</span></div>
        </div>
      </div>
    </div>

    <h2>3. Simulated iPhone App Store Placements</h2>
    <div class="row">
      <div>
        <h3>Product Page Top (Option A)</h3>
        <div class="phone-mock">
          <div class="pp-hero"><img src="/asset/hTable"></div>
          <div class="pp-meta">
            <img class="app-icon" src="/asset/appIcon">
            <div class="meta-text">
              <div class="meta-title">Paeonia: For Couples</div>
              <div class="meta-sub">Questions, drawings and games</div>
            </div>
            <div class="get-btn">Get</div>
          </div>
        </div>
      </div>

      <div>
        <h3>Product Page Top (Option B)</h3>
        <div class="phone-mock">
          <div class="pp-hero"><img src="/asset/hIslands"></div>
          <div class="pp-meta">
            <img class="app-icon" src="/asset/appIcon">
            <div class="meta-text">
              <div class="meta-title">Paeonia: For Couples</div>
              <div class="meta-sub">Questions, drawings and games</div>
            </div>
            <div class="get-btn">Get</div>
          </div>
        </div>
      </div>

      <div>
        <h3>Search Results (en-US)</h3>
        <div class="search-mock">
          <div class="search-bar">Q &nbsp;couples games &amp; questions</div>
          <div class="search-header">
            <img class="app-icon" src="/asset/appIcon">
            <div class="meta-text">
              <div class="meta-title">Paeonia: For Couples</div>
              <div class="meta-sub">Questions, drawings and games</div>
            </div>
            <div class="get-btn">Get</div>
          </div>
          <div class="search-card"><img src="/asset/sEn"></div>
        </div>
      </div>

      <div>
        <h3>Search Results (3-Phone Showcase)</h3>
        <div class="search-mock">
          <div class="search-bar">Q &nbsp;paeonia</div>
          <div class="search-header">
            <img class="app-icon" src="/asset/appIcon">
            <div class="meta-text">
              <div class="meta-title">Paeonia: For Couples</div>
              <div class="meta-sub">Questions, drawings and games</div>
            </div>
            <div class="get-btn">Get</div>
          </div>
          <div class="search-card"><img src="/asset/sUni"></div>
        </div>
      </div>
    </div>
  </body></html>`;

  const tab = await openAssetPage(browser, { width: W, height: H, html, capturesDir, extraAssets });
  await tab.evaluate(async () => {
    await Promise.all([...document.images].map(img => (img.complete ? Promise.resolve() : img.decode())));
  });
  await tab.screenshot({ path: previewPath });
  await tab.close();
}

async function main() {
  const { values: flags } = parseArgs({
    options: {
      captures: { type: 'string' },
      output: { type: 'string' },
      'preview-dir': { type: 'string' },
    },
  });

  const capturesDir = path.resolve(flags.captures ?? defaultCapturesDir());
  const outputDir = path.resolve(flags.output ?? path.join(root, 'ios/ASConnectScreenshots/1.0.0/creative-assets'));
  const previewDir = path.resolve(flags['preview-dir'] ?? outputDir);

  await mkdir(outputDir, { recursive: true });
  await mkdir(previewDir, { recursive: true });

  const tmpDir = await mkdtemp(path.join(os.tmpdir(), 'paeonia-creative-'));
  const browser = await launch(chromium);
  try {
    // 1. Pre-upscale the bespoke 3D diorama header source art cleanly with Lanczos.
    const upscaledTable = path.join(tmpDir, 'header-table-4k.png');
    const upscaledIslands = path.join(tmpDir, 'header-islands-4k.png');
    upscaleWithFfmpeg(ASSETS.headerTable, upscaledTable, 3840);
    upscaleWithFfmpeg(ASSETS.headerIslands, upscaledIslands, 3840);

    const outputs = {
      headerTable: path.join(outputDir, 'product-page-header-table.png'),
      headerIslands: path.join(outputDir, 'product-page-header-islands.png'),
      searchEn: path.join(outputDir, 'search-results-en-US.png'),
      searchNo: path.join(outputDir, 'search-results-no.png'),
      searchShowcaseEn: path.join(outputDir, 'search-results-showcase-en-US.png'),
      searchShowcaseNo: path.join(outputDir, 'search-results-showcase-no.png'),
    };

    console.log('Rendering Product Page Headers (3840 x 1646)...');
    await renderProductPageHeader(browser, {
      assetKey: 'upscaledTable',
      upscaledPath: upscaledTable,
      outPath: outputs.headerTable,
      mode: 'table',
      capturesDir,
    });
    await renderProductPageHeader(browser, {
      assetKey: 'upscaledIslands',
      upscaledPath: upscaledIslands,
      outPath: outputs.headerIslands,
      mode: 'islands',
      capturesDir,
    });

    console.log('Rendering 3D iPhone models for Search Results (3840 x 2560)...');
    const enPhones = await renderPhoneDataURLs(browser, capturesDir, [
      { id: 'widget', capture: 'en-US/iPhone-01-widget.png', heightPx: 1790, rotate: [2, -13, -4] },
      { id: 'ludo', capture: 'en-US/iPhone-03-ludo.png', heightPx: 1620, rotate: [3, 14, 11] },
      { id: 'draw', capture: 'en-US/iPhone-06-draw.png', heightPx: 1580, rotate: [3, 20, -10] },
      { id: 'widgetCenter', capture: 'en-US/iPhone-01-widget.png', heightPx: 1790, rotate: [2, 0, 0] },
      { id: 'ludoRight', capture: 'en-US/iPhone-03-ludo.png', heightPx: 1580, rotate: [3, -20, 10] },
    ]);
    await renderSearchResults(browser, {
      locale: 'en-US',
      variant: 'localized',
      phones: { widget: enPhones.widget, ludo: enPhones.ludo },
      capturesDir,
      outPath: outputs.searchEn,
    });
    await renderSearchResults(browser, {
      locale: null,
      variant: 'universal',
      phones: { draw: enPhones.draw, widget: enPhones.widgetCenter, ludo: enPhones.ludoRight },
      capturesDir,
      outPath: outputs.searchShowcaseEn,
    });

    const noPhones = await renderPhoneDataURLs(browser, capturesDir, [
      { id: 'widget', capture: 'no/iPhone-01-widget.png', heightPx: 1790, rotate: [2, -13, -4] },
      { id: 'ludo', capture: 'no/iPhone-03-ludo.png', heightPx: 1620, rotate: [3, 14, 11] },
      { id: 'draw', capture: 'no/iPhone-06-draw.png', heightPx: 1580, rotate: [3, 20, -10] },
      { id: 'widgetCenter', capture: 'no/iPhone-01-widget.png', heightPx: 1790, rotate: [2, 0, 0] },
      { id: 'ludoRight', capture: 'no/iPhone-03-ludo.png', heightPx: 1580, rotate: [3, -20, 10] },
    ]);
    await renderSearchResults(browser, {
      locale: 'no',
      variant: 'localized',
      phones: { widget: noPhones.widget, ludo: noPhones.ludo },
      capturesDir,
      outPath: outputs.searchNo,
    });
    await renderSearchResults(browser, {
      locale: null,
      variant: 'universal',
      phones: { draw: noPhones.draw, widget: noPhones.widgetCenter, ludo: noPhones.ludoRight },
      capturesDir,
      outPath: outputs.searchShowcaseNo,
    });

    const previewPath = path.join(previewDir, 'preview-app-store-mockups.png');
    console.log('Rendering safe-area & iPhone App Store mockup preview sheet...');
    await renderPreviewSheet(browser, { outputs, previewPath, capturesDir });

    console.log('Rendered and verified all App Store Creative Assets:');
    for (const [key, file] of Object.entries(outputs)) {
      console.log(`  ${key}: ${file}`);
    }
    console.log(`  preview: ${previewPath}`);
  } finally {
    await browser.close();
    await rm(tmpDir, { recursive: true, force: true });
  }
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
