// The texts that name the iPhone say "iPad" on an iPad: every key of an app's German table (de.lproj/Localizable.strings) whose English text names
// the iPhone gets a variant per device in the stringsdicts of en.lproj and de.lproj (NSStringDeviceSpecificRuleType – iOS picks it by itself, the code
// keeps its one English key). The entries are written between the marks <!-- device: begin --> and <!-- device: end -->; run it after adding such a
// text (check-strings.mjs says when one is missing):
//   node scripts/device-strings.mjs          writes them
//   node scripts/device-strings.mjs --check  only says what is missing or stale (exit 1)
import fs from 'fs';
import path from 'path';

const root = path.join(path.dirname(new URL(import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1')), '..');
const check = process.argv.includes('--check');
// texts that mean the word itself, not this device (the folder "iPhone" of a phone's backup)
const keep = [/the folder of a phone's backup/, /^for iPhone and iPad$/];
const begin = '<!-- device: begin -->';
const end = '<!-- device: end -->';

const unescape = (text) => text.replace(/\\(.)/g, (_, c) => ({ n: '\n', t: '\t', '"': '"', '\\': '\\' })[c] ?? c);
const xml = (text) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const iPad = (text) => text.replace(/iPhone/g, 'iPad');

function readStrings(file) {
  const table = new Map();
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    const match = line.match(/^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";/);
    if (match) table.set(unescape(match[1]), unescape(match[2]));
  }
  return table;
}

function entries(pairs) {
  return pairs.map(([key, text]) => [
    `\t<key>${xml(key)}</key>`,
    '\t<dict>',
    '\t\t<key>NSStringDeviceSpecificRuleType</key>',
    '\t\t<dict>',
    `\t\t\t<key>iphone</key>`,
    `\t\t\t<string>${xml(text)}</string>`,
    `\t\t\t<key>ipad</key>`,
    `\t\t\t<string>${xml(iPad(text))}</string>`,
    '\t\t</dict>',
    '\t</dict>',
  ].join('\n')).join('\n');
}

const skeleton = '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0">\n<dict>\n</dict>\n</plist>\n';

function write(file, pairs) {
  let text = fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : skeleton;
  const start = text.indexOf(begin);
  if (start >= 0) {
    text = text.slice(0, start).replace(/\t*$/, '') + text.slice(text.indexOf(end) + end.length).replace(/^\n/, '');
  }
  // keys the stringsdict has for itself (plurals) stay as they are
  const own = new Set([...text.matchAll(/^\t<key>(.*)<\/key>$/gm)].map((m) => m[1]));
  pairs = pairs.filter(([key]) => !own.has(xml(key)));
  if (pairs.length) {
    const block = `\t${begin}\n${entries(pairs)}\n\t${end}\n`;
    const close = text.lastIndexOf('</dict>');
    text = text.slice(0, close) + block + text.slice(close);
  }
  const before = fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '';
  if (before === text) return false;
  if (check) {
    console.log(`stale: ${path.relative(root, file)}`);
  } else {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, text);
    console.log(`${path.relative(root, file)}: ${pairs.length} texts`);
  }
  return true;
}

let stale = false;
{
  for (const part of ['Resources', 'ShareExtension', 'Widgets']) {
    const folder = path.join(root, part);
    const german = path.join(folder, 'de.lproj', 'Localizable.strings');
    if (!fs.existsSync(german)) continue;
    const table = readStrings(german);
    const keys = [...table.keys()].filter((key) => key.includes('iPhone') && !keep.some((re) => re.test(key))).sort();
    const dict = path.join(folder, 'de.lproj', 'Localizable.stringsdict');
    if (!keys.length && !(fs.existsSync(dict) && fs.readFileSync(dict, 'utf8').includes(begin))) continue;
    stale = write(path.join(folder, 'en.lproj', 'Localizable.stringsdict'), keys.map((key) => [key, key])) || stale;
    stale = write(path.join(folder, 'de.lproj', 'Localizable.stringsdict'), keys.map((key) => [key, table.get(key)])) || stale;
  }
}
if (check && stale) process.exit(1);
