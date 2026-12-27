// The pictures of the App Store: every raw picture of the app (ios/build/store, scripts/store-shots.sh) under its heading (texts.mjs), in the sizes Apple takes
// (iPhone 6.3": 1206 × 2622, which App Store Connect fits to the other iPhones; iPad 13": 2752 × 2064). `node store/render.mjs [filter]` writes
// store/shots/<language>/<size>-<n>-<scene>.png, <n> being its place in the store. Drawn by Playwright's headless shell (never Edge or Chrome); HEADLESS_SHELL names another one.
import fs from 'node:fs';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { fileURLToPath, pathToFileURL } from 'node:url';
import os from 'node:os';
import { common, texts, check } from './texts.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const raw = path.join(here, '..', 'ios', 'build', 'store');
const filter = new RegExp(process.argv[2] ?? '');
const problems = check();
if (problems.length) throw new Error(problems.join('\n'));

function headlessShell() {
  if (process.env.HEADLESS_SHELL) return process.env.HEADLESS_SHELL;
  const root = process.platform === 'win32' ? path.join(process.env.LOCALAPPDATA, 'ms-playwright')
    : path.join(os.homedir(), process.platform === 'darwin' ? 'Library/Caches/ms-playwright' : '.cache/ms-playwright');
  const version = (fs.existsSync(root) ? fs.readdirSync(root) : []).filter(name => name.startsWith('chromium_headless_shell-')).sort().pop();
  const found = version && fs.readdirSync(path.join(root, version), { recursive: true }).find(name => /(chrome-)?headless[-_]shell(\.exe)?$/.test(name));
  if (!found) throw new Error('no headless shell: npx playwright install chromium-headless-shell');
  return path.join(root, version, found);
}

// per device: the canvas, the height of the heading, the sizes of its two lines, the screen
const devices = {
  iphone: { width: 1320, height: 2868, top: 70, below: 50, title: 116, line: 56, gap: 30, shotTop: 560, shotWidth: 1020, radius: 118, bezel: 16 },
  ipad: { width: 2752, height: 2064, top: 50, below: 40, title: 112, line: 54, gap: 22, shotTop: 400, shotWidth: 2080, radius: 48, bezel: 18 },
};
// what is written: the raw pictures of the Pro Max also make the size of the Pro (the same shape)
const sizes = {
  'iphone63': { device: 'iphone', width: 1206, height: 2622 },
  'ipad13': { device: 'ipad', width: 2752, height: 2064 },
};

const page = (d, size, [title, line], file) => `<!doctype html><meta charset="utf-8"><style>
@font-face { font-family: Inter; src: url("${pathToFileURL(path.join(here, 'fonts', 'Inter-Variable.woff2')).href}"); font-weight: 100 900; }
* { box-sizing: border-box; margin: 0 }
html { width: ${size.width}px; height: ${size.height}px; overflow: hidden }
body { width: ${d.width}px; height: ${size.height / size.width * d.width}px; overflow: hidden; zoom: ${size.width / d.width} }
body { font-family: Inter, sans-serif; color: #fff; text-align: center; position: relative;
  background: radial-gradient(120% 70% at 50% 0%, ${common.colors[0]} 0%, ${common.colors[1]} 48%, ${common.colors[2]} 100%) }
header { position: absolute; top: ${d.top}px; left: 60px; right: 60px; height: ${d.shotTop - d.top - d.below}px; display: flex; flex-direction: column; justify-content: center }
h1 { font-size: ${d.title}px; line-height: 1.08; font-weight: 750; letter-spacing: -.03em; text-wrap: balance }
p { font-size: ${d.line}px; line-height: 1.25; font-weight: 450; letter-spacing: -.012em; margin-top: ${d.gap}px; color: #ffffffd9; text-wrap: balance }
.screen { position: absolute; top: ${d.shotTop}px; left: 50%; transform: translateX(-50%); width: ${d.shotWidth + 2 * d.bezel}px; padding: ${d.bezel}px; background: #0b0f0e;
  border-radius: ${d.radius + d.bezel}px; box-shadow: 0 0 0 3px #ffffff2e, 0 60px 120px #00000059 }
.screen img { display: block; width: 100%; border-radius: ${d.radius}px }
</style><header><h1>${title}</h1><p>${line}</p></header><div class="screen"><img src="${pathToFileURL(file).href}"></div>`;

const run = promisify(execFile);
const shell = headlessShell();
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'app-store-'));
const jobs = [];
for (const [prefix, size] of Object.entries(sizes)) {
  const device = size.device, d = devices[device];
  for (const [code, t] of Object.entries(texts)) {
    let place = 0;
    for (const [scene, heading] of Object.entries(t.shots)) {
      const own = t[`${device}Shots`] ?? {};
      const words = scene in own ? own[scene] : heading;
      if (!words) continue;
      const file = path.join(raw, `store-${device}-${code}-${scene}.png`);
      const name = `${prefix}-${++place}-${scene.replace(/^\d+-/, '')}`;
      if (filter.test(`${code}/${name}`)) jobs.push({ d, size, words, file, name, code, scene });
    }
  }
}

const missing = jobs.filter(job => !fs.existsSync(job.file));
if (missing.length) console.error('missing: ' + missing.map(job => path.basename(job.file)).join(', '));
// a full run starts afresh: a scene that is no longer shown must not stay behind (asc-draft.sh uploads the folder)
if (!process.argv[2]) fs.rmSync(path.join(here, 'shots'), { recursive: true, force: true });
const queue = jobs.filter(job => fs.existsSync(job.file));
await Promise.all(Array.from({ length: 4 }, async (_, worker) => {
  for (let job; (job = queue.shift());) {
    const html = path.join(temp, `${job.code}-${job.name}.html`);
    const out = path.join(here, 'shots', job.code, `${job.name}.png`);
    fs.mkdirSync(path.dirname(out), { recursive: true });
    fs.writeFileSync(html, page(job.d, job.size, job.words, job.file));
    await run(shell, ['--headless', '--hide-scrollbars', '--force-device-scale-factor=1', '--allow-file-access-from-files', `--user-data-dir=${path.join(temp, 'profile' + worker)}`,
      `--window-size=${job.size.width},${job.size.height}`, '--virtual-time-budget=3000', `--screenshot=${out}`, pathToFileURL(html).href]);
    const png = fs.readFileSync(out);
    const [w, h, type] = [png.readUInt32BE(16), png.readUInt32BE(20), png[25]];
    if (w !== job.size.width || h !== job.size.height) throw new Error(`${out}: ${w} × ${h}`);
    console.log(`${job.code}/${job.name}.png ${w} × ${h}${type === 6 ? ' (alpha)' : ''} ${Math.round(png.length / 1024)} KB`);
  }
}));
fs.rmSync(temp, { recursive: true, force: true });
