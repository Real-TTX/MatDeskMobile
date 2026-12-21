# QuickDesk fürs Handy – Konzept

Stand: 20.12.2026 · gehört zu **MatDesk** (Fernwartung wie TeamViewer). Der Plan des ganzen Produkts steht in Matgate `docs/thixdesk-plan.md`. Dort ist das Schritt 17.

## 1. Worum es geht

Ein Supporter soll auch einem iPhone-, iPad- oder Android-Nutzer helfen können, so wie mit QuickDesk auf Windows und macOS. Der Kunde öffnet die App QuickDesk und
nennt ID und Kennwort, oder er öffnet den Link seines Supports. Dann bestätigt er die Frage. Der Supporter sieht danach den Bildschirm in der MatDesk-App, im Browser
(Matgate/MatDesk) oder in MatGate Mobile.

| | Wo | Stand |
|---|---|---|
| **QuickDesk iOS** (iPhone, iPad) | `ios/`: SwiftUI-App + Broadcast Upload Extension, Swift-Paket `ios/Packages/DeskHost` | gebaut und bei TestFlight; am 21.12.2026 die erste ganze Sitzung auf einem echten iPhone über desk.matcloud.info (Build 20261221.2208) |
| **QuickDesk Android** | `android/` | zweiter Schritt (Abschnitt 6) |
| Kern (Server, Verträge) | Real-TTX/MatGate, `Mat.Remote.Contracts/Desk`, `Mat.Desk.Server` | PR MatGate#51 gegen dev (Matgate 0.87.0, Mat.Desk.Server 0.11.0) |

**Name** (Matthix.Apps `docs/NAMING.md`): Die App heißt wie das Programm auf dem PC **QuickDesk**. Sie ist das Host-Programm des Mat-Produkts MatDesk, also liegt sie im
Repo `MatDeskMobile` mit `ios/` und `android/`. Unter *Über* stehen „QuickDesk iOS – für iPhone und iPad“ und die feste Zeile „Bereitgestellt mit MatDesk“.
Kennungen: Bundle `info.schmoldt.quickdesk`, Extension `info.schmoldt.quickdesk.broadcast`, App-Gruppe `group.info.schmoldt.quickdesk`, Link-Schema `quickdesk`.
Das Icon ist das von MatDesk (Icon-System, `render.mjs MatDesk`). Akzent #9333EA als Fläche; Text und Symbole #7E22CE hell, #B57BFF dunkel.

Der **Betrachter** auf dem Handy (der Supporter hilft vom iPhone aus) gehört nicht hierher. Er entsteht als „Desk“ in MatGate Mobile.

## 2. iOS: nur zusehen, nie steuern

- **Bild:** ReplayKit mit einer **Broadcast Upload Extension**. Die Person tippt in QuickDesk auf „Bildschirm freigeben“. Das ist der `RPSystemBroadcastPickerView`,
  auf die eigene Extension vorgewählt. Danach bestätigt sie das System-Blatt „Übertragung starten“. Ab dann bekommt die Extension jedes Bild des ganzen Bildschirms,
  auch von anderen Apps. iOS zeigt währenddessen selbst ein rotes Symbol oben.
- **Steuern ist unmöglich.** Keine App darf eine andere bedienen, und es gibt keine Bedienungshilfe-Schnittstelle für Fremde. Auch **zeichnen über anderen Apps** ist
  unmöglich: Ein Zeiger oder eine Markierung des Supporters wäre nur in QuickDesk selbst zu sehen und damit nutzlos. Der Supporter erklärt deshalb am Telefon. Ein
  „Zeigen“ als Overlay gibt es nur auf Android (Abschnitt 6).
- **Wer die Verbindung hält.** Die App wird ausgesetzt, sobald die Person zu einer anderen App wechselt. Die Extension läuft dagegen, solange die Übertragung läuft.
  Darum gibt es **zwei Hosts auf derselben Anmeldung** (seit 21.12.2026, nach dem ersten TestFlight-Versuch: vorher war das Gerät ohne Freigabe nie erreichbar,
  obwohl die App schon „Bereit“ sagte):
  1. Die App liest das Ziel. Das ist ein Link `quickdesk://open/<code>`, sonst der Hauptserver desk.matcloud.info oder eine eingetippte Adresse. Die App meldet sich
     an (`POST /api/desk/quick` mit `os: "ios"`, `device: "phone"|"tablet"`, Einladung oder Dauer-Link, `pcKey`) und zeigt **ID und Kennwort**.
  2. **Solange QuickDesk vorne ist und nichts freigegeben wird, hält die App selbst die Verbindung** (`QuickDeskHost`, Rolle `.app`): Das Gerät ist online, steht
     in der Liste und kann gefragt werden. „Bereit …“ steht erst da, wenn die Verbindung steht. Geht die App in den Hintergrund, hält sie ihre
     Verbindung noch 20 Sekunden (die Person kann QuickDesk verlassen, während iOS zur Übertragung herunterzählt); dann endet sie, und eine Mitteilung sagt
     „QuickDesk muss geöffnet bleiben, bis Sie Ihren Bildschirm freigeben.“
  3. Erlaubt die Person eine Sitzung in der App, hat die App noch **kein Bild**: Sie beantwortet `screen.open` (der Betrachter wartet), merkt sich die Erlaubnis
     (`QuickDesk/approval.json`: Name des Supporters, 5 Minuten) und fordert zu „Bildschirm freigeben“ auf.
  4. Startet die Übertragung, verbindet sich die Extension (Rolle `.broadcast`) mit demselben Token (`config.json`). Die zweite Verbindung ersetzt die erste
     (DeskRegistry.Attach): Der **Server** schließt die Verbindung der App, und die App verbindet nicht neu (`mayConnect`). **Die App legt nie selbst auf**, wenn die
     Extension sich meldet (`HostTurn`): Der Server zieht eine Sitzung nur von einer offenen Verbindung um. Bis zum 21.12.2026 legte sie auf, sobald die Extension „lebt“
     schrieb, also vor deren Verbindung; die Sitzung endete, und der Supporter sah nie ein Bild (im Log von desk.matcloud.info: Sitzung zu Ende, 60 ms später die neue
     Verbindung; nachgestellt in `TakeoverTests`). Beide Hosts sagen `handover` im Hello: Der Server (Matgate Schritt 17 B, ab 0.89.0) **zieht die angenommene
     Sitzung auf die neue Verbindung um** und schickt der Extension `desk.handover` (Sitzung, Betrachter, Modus, das `screen.open` des Betrachters). Die Extension macht mit
     dieser Sitzung weiter und schickt `screen.monitor` und ein Schlüsselbild; der Supporter sieht nur, dass das Bild beginnt. Ein Server vor 17 B beendet die Sitzung
     stattdessen; dann nimmt die Extension die nächste Verbindung dieses Supporters ohne zweite Frage an (`approval.json`, das Kennwort prüft sie weiter).
     Eine Sitzung, die beim Wechsel noch gefragt wird, zieht nicht mit.
  5. Endet die Übertragung, hält wieder die App die Verbindung (wenn sie vorne ist). Ein vergessenes Token (Server-Neustart, 401 beim Attach) meldet jeder der beiden
     Hosts neu an, mit demselben PcKey bekommt er dieselbe ID (live geprüft, LiveTests).
  6. Die **Frage** stellt immer die App. Die Extension hat kein Fenster. Sie schreibt die Frage in `status.json` und klopft per Darwin-Notification. Ist die App vorne, zeigt sie
     die Frage sofort als Vollbild. Ist sie es nicht, bringt eine Mitteilung „… möchte Ihren Bildschirm ansehen. Tippen Sie hier, um zu antworten.“ die Person in die App.
     Die Antwort geht über `answer.json` zurück. Ohne Antwort in 170 s gilt **Ablehnen**; der Server gibt nach 3 Minuten auf.
  7. Läuft eine Sitzung, zeigt die App oben den **roten Balken** „*Name* sieht Ihren Bildschirm – Beenden“. „Beenden“ schließt die Sitzung (`screen.ended`), die
     Freigabe bleibt bereit. „Freigabe beenden“ beendet die Übertragung (`finishBroadcastWithError`).
- **Die Frage ist fest:** Titel „Darf jemand Ihren Bildschirm ansehen?“, der Satz mit Name und Server-Adresse, darunter „Bedienen kann er dieses Gerät nicht“.
  **Ablehnen** ist der hervorgehobene Standard-Knopf, Zulassen steht darunter. Ein Design ergänzt nur seinen `questionNote` darunter und ändert nichts an der Frage.
- **Bilder verlassen das Gerät nur für eine zugelassene Sitzung.** Vorher behält die Extension nur das letzte im Speicher: ReplayKit liefert Bilder nur, solange sich der
  Bildschirm ändert, und das eine Bild eines stillstehenden Bildschirms muss nach dem Umzug der Sitzung noch hinausgehen (`QuickDeskHost.refresh`, alle 200 ms, solange
  ein Bild oder ein Schlüsselbild aussteht).
- **Im Server-Log** steht in der Version, welcher der beiden Hosts sich verbindet und mit welchem Build: `0.1.0-app.<Build>`, `0.1.0-broadcast.<Build>`.
- **Sicherheit wie auf dem PC:** Kennwort mit 6 Zeichen, auf dem Gerät erzeugt; der Server kennt es nicht. Drei Versuche, dann 30 s gesperrt. Mit der eigenen Einladung
  des Supporters entfällt das Kennwort, **nie** die Frage. Anonyme Betrachter werden ohne Frage abgelehnt (kein `anonymous` im Hello). Die Server-Adresse steht groß,
  der Name, den der Server sich gibt, nur klein („nennt sich …“). Gerät-ID: eine Zufalls-UUID im Schlüsselbund (nur dieses Gerät). Der Server sieht nur `PcKey`,
  also HMAC über die Server-Adresse.

## 3. Wie der Kunde hinkommt

| Weg | Was passiert |
|---|---|
| Link der Einladung / des Dauer-Links | `quickdesk://open/<code>`. Der Code ist **derselbe** wie im Dateinamen der Desktop-Datei (`QuickDesk_<code>.exe`, base64url aus `{"v":1,"u":…,"i"|"l":…,"n":…}`). Die Einladungsseite (MatGate#51) hat „iPhone und iPad (App QuickDesk) – App-Link kopieren“; die Seite `/q/<code>` hat „Auf dem iPhone oder iPad: in der App QuickDesk öffnen“. |
| App ohne Link | „MatDesk-Server verwenden“ (desk.matcloud.info) oder „Adresse Ihres Supports“ eintippen. Die Adresse wird nicht gemerkt; sie bleibt nur, solange die Freigabe läuft (12 h). |
| Design (Schritt 16) | Wie auf dem PC: `GET /app/api/desk/info`, bei `brand` dann `GET /app/api/desk/quick/brand?code=…` und das Logo (geprüftes PNG ≤ 200 KB, ≤ 256 px). Es gibt Name, Logo, Akzent, Begrüßung, Hinweis, Kontakt-Knöpfe und `questionNote`. Feste Warnungen, roter Balken, Server-Adresse und „Bereitgestellt mit MatDesk“ bleiben. |

Universal Links gehen nicht: Jeder Server hat eine eigene Domain, Apple bräuchte die Datei `apple-app-site-association` auf jeder. Darum das eigene Schema.

## 4. Desk-API v1: was ein Handy-Host spricht und was fehlte

Der Draht ist der des PCs (Matgate `Mat.Desk.Server/Wire/AgentWire.cs`, `agent/Mat.Agent/Desk/*`). Die genaue Abfolge mit Belegstellen steht in
`docs/HOST-WIRE.md`. Kurz:

| Schritt | Host (dieses Repo) |
|---|---|
| Anmelden | `POST /api/desk/quick` → `{deskId, attachToken mdq_…, expiresIfIdle}`. 409 `id_in_use` → noch einmal ohne `pcKey`. 403 → endgültig mit dem Wort des Servers. |
| Verbinden | `wss://…/api/desk/attach`, `Authorization: Bearer mdq_…`. 401 → neu anmelden. Ping alle 20 s, sonst Neuversuch mit wachsender Pause (1 → 15 s). |
| Hello | `plugins: [{id:"screen", kind:"screen"}]`, `deskFeatures: ["viewmode", "viewonly"]`, `os: "iOS 18.2"`, `platform: "ios-arm64"`; Bool-Felder als echte JSON-Bools |
| Handshake | `desk.hello` → `desk.auth` / `desk.password` → Frage → `desk.accepted {mode:"view"}` oder `desk.denied`. `desk.requestControl` → `desk.mode {view, unsupported}`. `desk.bye` beendet. |
| Bild | `screen.open` (req) → res = `screen.ready` (1 Monitor, `input:"blocked"`), `screen.desk.features` (alles aus), `screen.monitor` bei jeder neuen Größe, dann `screen.video` (H.264 Annex B) oder `screen.tiles`. Höchstens 3 Bilder ohne `screen.ack`, nach 3 s ohne Antwort ein Schlüsselbild. |

**Was dem Kern fehlte, und was jetzt im PR MatGate#51 steht** (abwärtskompatibel, `DeskApi.Version` bleibt 1):

1. **„nur ansehen“ als Eigenschaft des Hosts.** Das Feature `viewmode` gibt es schon. Ein Host konnte damit „view“ antworten, und der Server nimmt den kleineren Modus.
   Aber nichts hielt den Server davon ab, ihn später auf „control“ zu setzen. Die Liste sagte auch nicht, dass Steuern unmöglich ist.
   Neu ist `DeskApi.HostFeatureViewOnly = "viewonly"`: Der Server startet jede Sitzung in „view“, fragt den Host im `desk.hello` nach „view“, beantwortet
   `desk.requestControl` selbst mit `unsupported` und hält den Modus auf „view“. Die Liste bekommt `DeskSessionEntry.ViewOnly`.
2. **Geräteart.** `QuickRequest.Device` mit `DeskDevices` (`pc`, `phone`, `tablet`); in der Liste `DeskSessionEntry.Device`, bei einem PC weggelassen.
   Dazu die Konstanten `DeskApi.OsIos`/`OsAndroid`. Der Server nahm schon jedes Wort; die MatDesk-App zeigt `ios` bisher roh.
3. **Hochformat.** Hier fehlte nichts. Kein Teil des Drahts nimmt Querformat an. Die Größe steht in `screen.monitor` (`width`/`height` = Koordinaten,
   `videoWidth`/`videoHeight` = kodiert). Nach einer Drehung folgt ein neues `screen.monitor` und ein Schlüsselbild; Browser und MatDesk-App stellen sich darauf ein.
4. **App-Link** `quickdesk://open/<code>` (`DeskApi.QuickAppScheme`, `QuickDeskFiles.AppLink`) auf der Einladungsseite und auf `/q/<code>`.

**Bild auf dem iPhone:** Pflicht ist **H.264**, denn der Browser-Betrachter kann keine Kacheln. VideoToolbox (Hardware): Constrained Baseline mit `AutoLevel`, keine
B-Frames, Echtzeit, Schlüsselbild nur auf Wunsch oder bei neuer Größe, SPS/PPS vor jedem IDR. Die Größe ist gerade, die lange Seite höchstens 1920
(iPhone 1179×2556 → 884×1918) und höchstens `maxWidth` des Betrachters, bei „low“ halb. 30/20/10 Bilder je Sekunde für auto/medium/low, Bitrate nach Fläche.
Drehen und Skalieren übernimmt VideoToolbox (`VTPixelRotationSession`, `VTPixelTransferSession`) aus Pools: Die 50 MB der Extension reichen.
**Kacheln** (BGRX-zlib in Streifen von 64 Zeilen, nur geänderte, 4/s, lange Seite ≤ 1280) gibt es für eine MatDesk-App, die keinen H.264-Decoder hat.

## 5. Grenzen, offen

- **Auf einem echten iPhone** (iOS 27.2.1) lief am 21.12.2026 die erste ganze Sitzung: in der App erlaubt, 19 s später von der Übertragung übernommen, das Bild kam beim
  Supporter an, 77 s ohne Unterbrechung (Build 20261221.2208). Dazu geprüft sind Paket-Tests auf dem Mac (Draht, Handshake, Flusskontrolle, Kacheln, PcKey gegen .NET, echter H.264-Encoder
  mit Baseline-SPS), App-Tests im Simulator, das Release-Archiv mit Extension, und eine **Live-Anmeldung an desk.matcloud.info** (Host online, Hello angenommen).
  Noch nicht ausprobiert: quer gehalten (die Drehrichtung von `RPVideoSampleOrientationKey`, `.left` → 90° im Uhrzeigersinn, ist angenommen), iPad, lange Sitzungen. ReplayKit
  läuft nicht im Simulator.
- **Automatische Sperre:** Sperrt sich der Bildschirm, beendet iOS die Übertragung; nur die Person kann sie neu starten (21.12.2026, echtes iPhone). Solange QuickDesk vorne
  ist, hält die App den Bildschirm an (`AppModel.staysAwake`: in einer Sitzung immer, beim bloßen Warten 10 Minuten). In anderen Apps geht das nicht (`isIdleTimerDisabled`
  gilt nur im Vordergrund); die Karte nennt dafür die Einstellung „Automatische Sperre“.
- **Zwischenablage:** noch keine (`screen.desk.features`: `clipboard: false`; der Kern lässt in „view“ vom Betrachter keine durch, `ViewOnly.Allowed`). iOS gibt Apps die
  Zwischenablage nur im Vordergrund, es ginge also nur in QuickDesk selbst auf Knopfdruck.
- **Mitteilungen anderer Apps** sind im Bild. Die App weist darauf hin.
- **TestFlight/App Store:** Team 2U22ALD472 wie die anderen Apps. Die App-ID samt App-Gruppe und Extension muss im Developer-Konto angelegt werden; das macht der User
  oder `testflight.sh` beim ersten Hochladen (noch nicht da, siehe `docs/RELEASE.md` der anderen Mobile-Repos). Für die Prüfung braucht es einen Hinweis, dass nur
  angesehen wird und die Person jedes Mal gefragt wird.
- MatDesk-App und MatDesk (Web): `ios`/`android` als „iOS“/„Android“ anzeigen, ein Handy-Symbol bei `Device`, und bei `ViewOnly` nur „Ansehen“ anbieten.
- Die Texte der Extension (Mitteilung, Abbruch-Satz) sind nur deutsch.

## 6. Android (zweiter Schritt)

- **Bild:** `MediaProjection`. Die Person bestätigt den System-Dialog; ab Android 14 gilt die Zustimmung pro Sitzung. Ein Vordergrund-Dienst
  (`foregroundServiceType="mediaProjection"`) hält die Verbindung, also braucht Android keine Trennung wie bei der iOS-Extension. H.264 mit `MediaCodec`
  (Baseline, SPS/PPS vor IDR über `KEY_PREPEND_HEADER_TO_SYNC_FRAMES`).
- **Steuern:** ein `AccessibilityService`, der Gesten ausführt (`dispatchGesture`: Tippen, Wischen, lange drücken; `performGlobalAction` für Zurück, Home,
  Übersicht). Nur nach **eigener, ausdrücklicher Zustimmung**: Die Person schaltet den Dienst selbst in den Einstellungen ein. QuickDesk erklärt vorher in einem eigenen
  Fenster, was das heißt. Jede Steuerungsanfrage wird zusätzlich gefragt (Standard „Ablehnen“), wie `desk.requestControl` auf dem PC. Ohne den Dienst sagt der Host
  `viewonly`, mit ihm nur `viewmode` und nimmt `screen.input` (`m`/`b`/`w`, Koordinaten aus `w`/`h` umgerechnet).
- **Zeigen:** Overlay über anderen Apps (`TYPE_ACCESSIBILITY_OVERLAY` mit dem Dienst, sonst `SYSTEM_ALERT_WINDOW`) für einen Zeiger oder eine Markierung des Supporters.
  Dafür braucht der Kern ein neues Ereignis `screen.mark`, das auch in „view“ durchgelassen wird (`ViewOnly.Allows`).
- **Roter Rahmen/Balken** über allen Apps, solange jemand zusieht. Das geht hier, anders als auf iOS.
- Google Play: Die Richtlinie für AccessibilityService verlangt eine Erklärung im Store-Eintrag und in der App. Fernwartung ist ein zulässiger Zweck.
- Die Logik des Hosts wird nach Kotlin portiert (Draht, Handshake, ScreenStream). Die Tests des Swift-Pakets dienen dabei als Vektoren.
