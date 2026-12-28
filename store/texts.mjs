// The texts of QuickDesk in the App Store, as they stand in App Store Connect (docs/RELEASE.md › The App Store). `node store/texts.mjs` checks them against Apple's
// limits. A change is made here first. Nothing in here promises what the app does not do; the account for App Review is on the demo server only, never in here.
export const common = {
  bundle: 'info.schmoldt.quickdesk', version: '1.0.1', copyright: '2026 Matthias Schmoldt', categories: ['UTILITIES', 'BUSINESS'], colors: ['#a855f7', '#7e22ce', '#3b0764'],
  urls: { support: 'https://matthix.de/matdesk#iphone', privacy: 'https://matthix.de/matdesk-datenschutz#iphone' },
  reviewNotes: `QuickDesk lets a person show the screen of their iPhone or iPad to the support they trust. It only lets the supporter WATCH: nobody can operate the device. The person starts the broadcast themselves (ReplayKit), is asked before every session, and sees a red bar while somebody is watching.

The app itself has no sign-in. The user name and the password above are for the supporter's side: a web page you open on a computer.

You need the iPhone or iPad with QuickDesk and a computer with a browser:

1. On the device, open QuickDesk. Type demo-quickdesk.schmoldt.it into "Link or address of your support" (German: "Link oder Adresse Ihres Supports") and tap "Connect" ("Verbinden"). The app shows an ID and a password.
2. On the computer, open https://demo-quickdesk.schmoldt.it and sign in with the user name and the password given above.
3. Type the ID of the device into the field at the top and click "Connect" ("Verbinden"). Then type the password the device shows.
4. The device asks whether this person may view the screen. Tap "Allow" ("Zulassen"), then "Share screen" ("Bildschirm freigeben") and "Start Broadcast".
5. The computer now shows the screen of the device. The red bar in QuickDesk names the supporter; "End" ("Beenden") ends the session, the red symbol of iOS ends the broadcast.

Both sides can also send each other a short text, for example an address or an error message.

The broadcast goes only to the server the person has chosen, only while a supporter they allowed is watching. Nothing is recorded or stored. The app sells nothing and has no advertising and no analytics. The demo server is ours and holds no data but this account.`,
};

export const texts = {
  de: {
    name: 'QuickDesk',
    subtitle: 'Bildschirm für den Support',
    whatsNew: `• Beim Scrollen steht nichts mehr hinter der Uhr
• Im Hochformat verdeckt die Tastatur „Senden“ nicht mehr`,
    promotional: 'Etwas klappt nicht am iPhone oder iPad? Zeigen Sie es Ihrem Support, statt es zu beschreiben. Sie bestimmen, wer zusieht und wie lange.',
    keywords: 'Fernhilfe,Fernwartung,teilen,Hilfe,IT,Helpdesk,Kundendienst,Übertragung,ansehen,MatDesk,Anleitung',
    description: `Mit QuickDesk zeigen Sie Ihrem Support den Bildschirm Ihres iPhones oder iPads. Er sieht, was Sie sehen, und kann Ihnen sagen, wo es weitergeht.

Ihr Support kann nur zusehen. Bedienen kann er Ihr Gerät nicht.

SO GEHT ES
• QuickDesk öffnen und Ihrem Support ID und Kennwort nennen
• Oder den Link antippen, den Ihr Support Ihnen geschickt hat: dann müssen Sie nichts vorlesen
• Die Nachfrage bestätigen und die Übertragung starten
• Die App öffnen, um die es geht

SIE BEHALTEN DIE KONTROLLE
• QuickDesk fragt vor jeder Sitzung, ob diese Person zusehen darf
• Solange jemand zusieht, zeigt ein roter Balken, wer es ist
• Beenden geht jederzeit mit einem Tipp
• Bei jedem Start gilt ein neues Kennwort

TEXT IN BEIDE RICHTUNGEN
• Ihr Support schickt Ihnen eine Adresse oder einen Schlüssel, Sie tippen auf „Kopieren“
• Sie schicken eine Fehlermeldung zurück, ohne sie vorzulesen

IHRE DATEN
• Das Bild geht nur über den Server, mit dem QuickDesk verbunden ist
• QuickDesk zeichnet nichts auf
• Keine Werbung, kein Tracking, keine Analyse
• Kein Konto nötig

FÜR SUPPORTER
QuickDesk gehört zu MatDesk, der Fernwartung im Browser und als App für Windows und macOS. Ein Konto gibt es auf desk.matcloud.info, oder Sie betreiben einen eigenen Server.

Geben Sie Ihren Bildschirm nur für Menschen frei, die Sie kennen und um Hilfe gebeten haben.`,
    shots: {
      '1-ready': ['Zeigen statt erklären', 'ID und Kennwort nennen, und Ihr Support sieht mit'],
      '2-question': ['Nichts ohne Ihr Ja', 'QuickDesk fragt vor jeder Sitzung'],
      '3-watched': ['Sie sehen, wer zusieht', 'Beenden geht jederzeit mit einem Tipp'],
      '4-text': ['Adressen und Schlüssel senden', 'Text in beide Richtungen, ohne Vorlesen'],
      '5-invited': ['Mit einem Link verbunden', 'Ihr Support sieht Sie in seiner Liste'],
    },
  },
  en: {
    urls: { support: 'https://matthix.de/matdesk-en#iphone', privacy: 'https://matthix.de/matdesk-privacy#iphone' }, // (instead of the German pages above)
    name: 'QuickDesk',
    subtitle: 'Show your screen to support',
    whatsNew: `• Nothing stands behind the clock any more when you scroll
• In portrait, the keyboard no longer covers “Send”`,
    promotional: 'Something does not work on your iPhone or iPad? Show it to your support instead of describing it. You decide who watches and for how long.',
    keywords: 'remote,help,helpdesk,share,view,IT,broadcast,assistance,service,customer,MatDesk,guide,session',
    description: `With QuickDesk you show your support the screen of your iPhone or iPad. They see what you see and can tell you what to do next.

Your support can only watch. They cannot operate your device.

HOW IT WORKS
• Open QuickDesk and tell your support your ID and password
• Or tap the link your support has sent you: then there is nothing to read out
• Confirm the question and start the broadcast
• Open the app you need help with

YOU STAY IN CONTROL
• QuickDesk asks before every session whether this person may watch
• While somebody is watching, a red bar shows who it is
• End it at any time with one tap
• Every start has a new password

TEXT IN BOTH DIRECTIONS
• Your support sends you an address or a key, you tap “Copy”
• You send back an error message without reading it out

YOUR DATA
• The picture only goes through the server QuickDesk is connected to
• QuickDesk records nothing
• No advertising, no tracking, no analytics
• No account needed

FOR SUPPORTERS
QuickDesk belongs to MatDesk, remote support in the browser and as an app for Windows and macOS. You get an account at desk.matcloud.info, or you run a server of your own.

Only share your screen with people you know and have asked for help.`,
    shots: {
      '1-ready': ['Show it, don’t explain it', 'Give your ID and password, and your support sees along'],
      '2-question': ['Nothing without your yes', 'QuickDesk asks before every session'],
      '3-watched': ['You see who is watching', 'End it at any time with one tap'],
      '4-text': ['Send addresses and keys', 'Text in both directions, nothing to read out'],
      '5-invited': ['Connected with one link', 'Your support sees you in their list'],
    },
  },
};

const limits = { name: 30, subtitle: 30, whatsNew: 4000, promotional: 170, keywords: 100, description: 4000 };

export function check() {
  const problems = [];
  for (const [code, t] of Object.entries(texts)) {
    for (const [field, limit] of Object.entries(limits)) if ([...t[field]].length > limit) problems.push(`${code}.${field}: ${[...t[field]].length} of ${limit}`);
    const taken = new Set(`${t.name} ${t.subtitle}`.toLowerCase().split(/[^\p{L}\p{N}]+/u));
    for (const word of t.keywords.split(',')) if (taken.has(word.toLowerCase())) problems.push(`${code}.keywords: "${word}" is in the name or the subtitle already`);
  }
  if ([...common.reviewNotes].length > 4000) problems.push('reviewNotes');
  return problems;
}

if (process.argv[1]?.endsWith('texts.mjs')) {
  const problems = check();
  if (process.argv[2] === 'json') console.log(JSON.stringify({ common, texts }));
  else for (const [code, t] of Object.entries(texts)) {
    console.log(`\n===== ${code}`);
    for (const field of Object.keys(limits)) console.log(`--- ${field} (${[...t[field]].length}/${limits[field]})\n${t[field]}`);
  }
  if (problems.length) { console.error('\n' + problems.join('\n')); process.exit(1); }
}
