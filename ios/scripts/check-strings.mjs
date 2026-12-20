// The texts of the code of the apps (Text, Button, Label, String(localized:) …) that have no German translation; an interpolation matches any format
// specifier of the key (%lld, %@). Run before a commit (in ios/): node scripts/check-strings.mjs
import { readFileSync, readdirSync, statSync, existsSync } from 'node:fs';
import { join, dirname, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

const roots = [process.argv[2] ?? join(dirname(fileURLToPath(import.meta.url)), '..')];

function keysOf(file) {
  const keys = new Set();
  if (!existsSync(file)) return keys;
  const text = readFileSync(file, 'utf8');
  if (file.endsWith('.stringsdict')) {
    for (const m of text.matchAll(/^\t<key>(.*?)<\/key>/gm)) keys.add(m[1].replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>'));
    return keys;
  }
  for (const m of text.matchAll(/^"((?:[^"\\]|\\.)*)"\s*=/gm)) keys.add(m[1].replace(/\\"/g, '"').replace(/\\n/g, '\n'));
  return keys;
}

function swiftFiles(dir) {
  const out = [];
  for (const name of readdirSync(dir)) {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) out.push(...swiftFiles(path));
    else if (name.endsWith('.swift')) out.push(path);
  }
  return out;
}

// an interpolation \(…) with parentheses inside it, three deep
const interpolation = String.raw`\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)`;
const interpolations = new RegExp(interpolation);

// call sites whose first string literal is a LocalizedStringKey (SwiftUI) or a localized String
const call = new RegExp(String.raw`(?:@Parameter\(title:|@Property\(title:|\bSummary\(|subtitle:|(?<=",\s{0,4})description:|needsValueError\(|DisplayRepresentation\(title:|TypeDisplayRepresentation\(name:|TypeDisplayRepresentation\s*=|LocalizedStringResource\s*=|IntentDescription\(|\.configurationDisplayName|\.displayName|\.description|shortTitle:|requestValueDialog:|dialog:|\bText|\bButton|\bLabel|\bToggle|\bSection|\bLabeledContent|\bTextField|\bSecureField|\bPicker|\bMenu|\bContentUnavailableView|\.navigationTitle|\.alert|\.confirmationDialog|\.accessibilityLabel|\.accessibilityHint|\.accessibilityValue|String\(localized:|LocalizedStringKey\(|\bStepper|\bDatePicker|\bLink|\bProgressView|\bchoose|\brow|\.badge|\bGroupBox|\bDisclosureGroup|\.help|\.searchable\(text:[^,]+,(?:\s*placement:[^"]+,)?\s*prompt:|(?<=\b(?:NumberTile|Card|MoneyField)\()title:|(?<=, )action:|\bnumber(?=\("))\s*\(?\s*"((?:`
  + interpolation + String.raw`|[^"\\]|\\.)*)"`, 'g');

// Text(x ? "A" : "B"), Button(x ? …), Label(x ? …): both branches
const choice = /\b(?:Text|Button|Label|Toggle|confirmationDialog)\((?:[^"\n]|"(?:[^"\\]|\\.)*")*?\?\s*"((?:[^"\\]|\\.)*)"\s*:[^"\n]*"((?:[^"\\]|\\.)*)"/g;

const esc = (s) => s.replace(/\\"/g, '"').replace(/\\n/g, '\n').replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
// a parameter of App Intents in a summary or a phrase: \(\.$name), \(.applicationName) – written ${name} in the tables
const parameter = /^\\\(\\?\.\$?(\w+)\)$/;

function toPattern(literal) {
  // \(x) becomes any format specifier, a parameter ${name}; the rest is literal
  let out = '';
  let last = 0;
  for (const m of literal.matchAll(new RegExp(interpolation, 'g'))) {
    out += esc(literal.slice(last, m.index));
    const p = parameter.exec(m[0]);
    out += p ? esc('${' + p[1] + '}') : '%(?:lld|ld|d|@|\\.\\d+f|f|u|llu)';
    last = m.index + m[0].length;
  }
  return new RegExp('^' + out + esc(literal.slice(last)) + '$');
}

let missing = 0;
for (const root of roots) {
for (const [folder, tables] of [
  ['App', ['Resources/de.lproj/Localizable.strings', 'Resources/de.lproj/Localizable.stringsdict']],
  ['Shared', ['Resources/de.lproj/Localizable.strings', 'Resources/de.lproj/Localizable.stringsdict']],
  ['ShareExtension', ['ShareExtension/de.lproj/Localizable.strings', 'ShareExtension/de.lproj/Localizable.stringsdict']],
  // code of the app and its share extension (MatPaper's NAS): in both tables
  ['NAS', ['Resources/de.lproj/Localizable.strings', 'Resources/de.lproj/Localizable.stringsdict']],
  ['NAS', ['ShareExtension/de.lproj/Localizable.strings', 'ShareExtension/de.lproj/Localizable.stringsdict']],
  // a widget extension, and the code it shares with its app (Shared/Widget: in both tables)
  ['Widgets', ['Widgets/de.lproj/Localizable.strings', 'Widgets/de.lproj/Localizable.stringsdict']],
  ['Shared/Widget', ['Widgets/de.lproj/Localizable.strings', 'Widgets/de.lproj/Localizable.stringsdict']],
  // the configuration and the views of the widgets are compiled into the app too: their texts in both
  ['WidgetShared', ['Widgets/de.lproj/Localizable.strings', 'Widgets/de.lproj/Localizable.stringsdict']],
  ['WidgetShared', ['Resources/de.lproj/Localizable.strings', 'Resources/de.lproj/Localizable.stringsdict']],
]) {
  if (!existsSync(join(root, folder))) continue;
  const keys = [...tables.map((t) => [...keysOf(join(root, t))]).flat()];
  const seen = new Set();
  for (const file of swiftFiles(join(root, folder))) {
    const text = readFileSync(file, 'utf8');
    const literals = [...text.matchAll(call)].map((m) => [m.index, m[1]]);
    for (const m of text.matchAll(choice)) literals.push([m.index, m[1]], [m.index, m[2]]);
    for (const [index, literal] of literals) {
      // the name of a symbol (arrow.up.circle) is no text
      if (/^[a-z0-9]+(\.[a-z0-9]+)+$/.test(literal)) continue;
      if (!/[A-Za-z]/.test(literal.split(interpolations).join('')) || seen.has(literal)) continue;
      seen.add(literal);
      const pattern = toPattern(literal);
      if (!keys.some((k) => pattern.test(k))) {
        missing++;
        const line = text.slice(0, index).split('\n').length;
        console.log(`${relative(process.cwd(), file)}:${line}: ${literal}`);
      }
    }
  }
}
}
// the phrases of the App Shortcuts (Siri): in AppShortcuts.strings of the app
for (const root of roots) {
  if (!existsSync(join(root, 'App'))) continue;
  const keys = [...keysOf(join(root, 'Resources/de.lproj/AppShortcuts.strings'))];
  for (const file of swiftFiles(join(root, 'App'))) {
    const text = readFileSync(file, 'utf8');
    for (const block of text.matchAll(/phrases:\s*\[([\s\S]*?)\]\s*,/g)) {
      for (const m of block[1].matchAll(new RegExp(String.raw`"((?:` + interpolation + String.raw`|[^"\\]|\\.)*)"`, 'g'))) {
        if (!keys.some((k) => toPattern(m[1]).test(k))) {
          missing++;
          const line = text.slice(0, block.index).split('\n').length;
          console.log(`${relative(process.cwd(), file)}:${line}: phrase ${m[1]}`);
        }
      }
    }
  }
}
console.log(`${missing} without German (placeholders such as photo.example.com may be meant)`);
// the texts that name the iPhone need their variant for the iPad (device-strings.mjs writes them)
import { spawnSync } from 'node:child_process';
const device = spawnSync(process.execPath, [join(dirname(fileURLToPath(import.meta.url)), 'device-strings.mjs'), '--check'], { encoding: 'utf8' });
if (device.status !== 0) {
  console.log(device.stdout.trim());
  console.log('the iPad variants of texts naming the iPhone are missing: node scripts/device-strings.mjs');
}
