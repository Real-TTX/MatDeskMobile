// The texts of the code of the apps (Text, Button, Label, String(localized:) …) that have no German translation; an interpolation matches any format
// specifier of the key (%lld, %@). Also the old names of the products (ThixCloud …) in any table, a language without the other one beside it, and permission texts
// (NS…UsageDescription) without German. Only named, no finding: texts of the tables that stand nowhere in the code any more.
// Run before a commit (in ios/): node scripts/check-strings.mjs – exit code 1 with a finding. The same file in every app repository.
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

// an interpolation \(…) with parentheses inside it, eight deep
let nested = '[^()]';
for (let depth = 0; depth < 8; depth++) nested = String.raw`(?:[^()]|\(${nested}*\))`;
const interpolation = String.raw`\\\(${nested}*\)`;
const interpolations = new RegExp(interpolation);
// the matches of a pattern with their place, also of the texts inside an interpolation: "\(count) · \(String(localized: "shared with …"))"
function* matches(text, pattern, start = 0) {
  for (const m of text.matchAll(pattern)) {
    yield [start + m.index, m];
    for (const inner of m[0].matchAll(new RegExp(interpolation, 'g'))) yield* matches(inner[0].slice(2, -1), pattern, start + m.index + inner.index + 2);
  }
}

// call sites whose first string literal is a LocalizedStringKey (SwiftUI) or a localized String
const call = new RegExp(String.raw`(?:@Parameter\(title:|@Property\(title:|\bSummary\(|subtitle:|(?<=",\s{0,4})description:|needsValueError\(|DisplayRepresentation\(title:|TypeDisplayRepresentation\(name:|TypeDisplayRepresentation\s*=|LocalizedStringResource\s*=|IntentDescription\(|\.configurationDisplayName(?=\()|\.displayName(?=\()|\.description(?=\()|shortTitle:|requestValueDialog:|dialog:|\bText|\bButton|\bLabel|\bToggle|\bSection|\bLabeledContent|\bTextField|\bSecureField|\bPicker|\bMenu|\bContentUnavailableView|\.navigationTitle(?=\()|\.alert(?=\()|\.confirmationDialog(?=\()|\.accessibilityLabel(?=\()|\.accessibilityHint(?=\()|\.accessibilityValue(?=\()|String\(localized:|LocalizedStringKey\(|\bStepper|\bDatePicker|\bLink|\bProgressView|\bchoose|\brow|\.badge(?=\()|\bGroupBox|\bDisclosureGroup|\.help(?=\()|\.searchable\(text:[^,]+,(?:\s*placement:[^"]+,)?\s*prompt:|(?<=\b(?:NumberTile|Card|MoneyField)\()title:|(?<=, )action:|\bnumber(?=\("))\s*\(?\s*"((?:`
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
  // QuickDesk's broadcast extension: iOS shows its texts when the sharing ends
  ['Broadcast', ['Broadcast/de.lproj/Localizable.strings', 'Broadcast/de.lproj/Localizable.stringsdict']],
]) {
  if (!existsSync(join(root, folder))) continue;
  const keys = [...tables.map((t) => [...keysOf(join(root, t))]).flat()];
  const seen = new Set();
  for (const file of swiftFiles(join(root, folder))) {
    const text = readFileSync(file, 'utf8');
    const literals = [...matches(text, call)].map(([index, m]) => [index, m[1]]);
    for (const m of text.matchAll(choice)) {
      // Label(…, systemImage: x ? "a" : "b") chooses a symbol; Text(verbatim:) is shown as it is
      if (/system(?:Image|Name):[^"]*$/.test(m[0].slice(0, m[0].search(/\?\s*"/))) || /^\w+\(verbatim:/.test(m[0])) continue;
      literals.push([m.index, m[1]], [m.index, m[2]]);
    }
    for (const [index, literal] of literals) {
      // the name of a symbol (arrow.up.circle) or of a field (sortOrder) is no text
      if (/^[a-z0-9]+(\.[a-z0-9]+)+$/.test(literal) || /^[a-z]+([A-Z][a-z0-9]*)+$/.test(literal)) continue;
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
console.log(`${missing} without German (a name or a placeholder that stays as it is goes into the table too)`);
if (missing) process.exitCode = 1;
// the names a product had before (Matthix.Apps docs/NAMING.md): in no text a person reads – the texts of the code are the keys of the tables
const old = /\bThix(?:Cloud|Photo|Paper|Do|Bill|Desk|Gate|Note|Launcher)\b/;
function files(dir, wanted) {
  const out = [];
  for (const name of readdirSync(dir)) {
    if (name === 'build' || name === '.build' || name.endsWith('.xcodeproj')) continue;
    const path = join(dir, name);
    if (statSync(path).isDirectory()) out.push(...(wanted(path) ? [path] : []), ...files(path, wanted));
    else if (wanted(path)) out.push(path);
  }
  return out;
}
let names = 0;
for (const root of roots) {
  for (const file of files(root, (p) => /\.(?:strings|stringsdict)$/.test(p) || /[\\/]project\.yml$/.test(p))) {
    const project = file.endsWith('project.yml');
    readFileSync(file, 'utf8').split('\n').forEach((line, i) => {
      if (!old.test(line) || (project && !/UsageDescription|DisplayName/.test(line))) return;
      names++;
      console.log(`${relative(process.cwd(), file)}:${i + 1}: ${line.trim().slice(0, 160)}`);
    });
  }
  // with German alone iOS takes it for every language: a phone in English showed a German extension
  for (const de of files(root, (p) => /[\\/]de\.lproj$/.test(p))) {
    if (existsSync(join(dirname(de), 'en.lproj'))) continue;
    names++;
    console.log(`${relative(process.cwd(), de)}: no en.lproj beside it (an empty Localizable.strings is enough)`);
  }
}
if (names) {
  console.log(`${names} old names of a product or languages that are alone`);
  process.exitCode = 1;
}
// what iOS asks the person (usage descriptions): each has its German text, and an app that talks to the local network says why – without the text
// iOS refuses the connection and never asks
let permissions = 0;
for (const root of roots) {
  const project = join(root, 'project.yml');
  const german = join(root, 'Resources/de.lproj/InfoPlist.strings');
  if (!existsSync(project)) continue;
  const lines = readFileSync(project, 'utf8').split('\n').filter((l) => !/^\s*#/.test(l));
  const asked = new Set(lines.map((l) => /^\s*(NS\w+UsageDescription):/.exec(l)?.[1]).filter(Boolean));
  const translated = existsSync(german) ? new Set([...readFileSync(german, 'utf8').matchAll(/^"?(NS\w+UsageDescription)"?\s*=/gm)].map((m) => m[1])) : null;
  // an app in German alone (no de.lproj) has its text in project.yml
  if (translated || existsSync(dirname(german))) {
    for (const key of asked) if (!translated?.has(key)) { permissions++; console.log(`${relative(process.cwd(), german)}: ${key} is missing`); }
  }
  if (lines.some((l) => /NSAllowsLocalNetworking:\s*true/.test(l)) && !asked.has('NSLocalNetworkUsageDescription')) {
    permissions++;
    console.log(`${relative(process.cwd(), project)}: NSAllowsLocalNetworking without NSLocalNetworkUsageDescription`);
  }
}
if (permissions) {
  console.log(`${permissions} permission texts are missing`);
  process.exitCode = 1;
}
// texts nobody uses: a key that is no string of the code (an interpolation = any format specifier). Only a hint: a text may be put together elsewhere
const bare = (key) => key.replace(/%(?:\d+\$)?(?:lld|ld|d|@|\.\d+f|f|u|llu)/g, '\u0001').replace(/%%/g, '%');
const inCode = (literal) => literal
  .replace(new RegExp(interpolation, 'g'), (m) => (parameter.test(m) ? '${' + parameter.exec(m)[1] + '}' : '\u0001'))
  .replace(/\\u\{([0-9a-fA-F]+)\}/g, (_, hex) => String.fromCodePoint(parseInt(hex, 16))).replace(/\\n/g, '\n').replace(/\\(["'\\])/g, '$1').replace(/%%/g, '%');
for (const root of roots) {
  const code = new Set();
  for (const file of files(root, (p) => /\.swift$/.test(p) && !/[\\/](?:Tests|UITests)[\\/]/.test(p))) {
    for (const [, m] of matches(readFileSync(file, 'utf8'), new RegExp('"((?:' + interpolation + '|[^"\\\\\\n]|\\\\.)*)"', 'g'))) code.add(inCode(m[1]));
  }
  const unused = new Map();
  for (const file of files(root, (p) => /[\\/]de\.lproj[\\/](?:Localizable|AppShortcuts)\.strings(?:dict)?$/.test(p))) {
    for (const key of keysOf(file)) if (!code.has(bare(key))) unused.set(key, [...(unused.get(key) ?? []), relative(root, file).replace(/\\/g, '/')]);
  }
  for (const [key, where] of unused) console.log(`nobody uses: "${key.replace(/\n/g, '\\n')}" (${where.join(', ')})`);
  if (unused.size) console.log(`${unused.size} texts nobody uses (a hint, no finding)`);
}
// the texts that name the iPhone need their variant for the iPad (device-strings.mjs writes them)
import { spawnSync } from 'node:child_process';
const device = spawnSync(process.execPath, [join(dirname(fileURLToPath(import.meta.url)), 'device-strings.mjs'), '--check'], { encoding: 'utf8' });
if (device.status !== 0) {
  console.log(device.stdout.trim());
  console.log('the iPad variants of texts naming the iPhone are missing: node scripts/device-strings.mjs');
  process.exitCode = 1;
}
