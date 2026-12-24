# QuickDesk fürs Handy – Konzept

Stand: 22.12.2026 · gehört zu **MatDesk** (Fernwartung wie TeamViewer). Der Plan des ganzen Produkts steht in Matgate `docs/thixdesk-plan.md`. Dort ist das Schritt 17.

## 1. Worum es geht

Ein Supporter soll auch einem iPhone-, iPad- oder Android-Nutzer helfen können, so wie mit QuickDesk auf Windows und macOS. Der Kunde öffnet die App QuickDesk und
nennt ID und Kennwort, oder er öffnet den Link seines Supports. Dann bestätigt er die Frage. Der Supporter sieht danach den Bildschirm in der MatDesk-App, im Browser
(Matgate/MatDesk) oder in MatGate Mobile.

| | Wo | Stand |
|---|---|---|
| **QuickDesk iOS** (iPhone, iPad) | `ios/`: SwiftUI-App + Broadcast Upload Extension, Swift-Paket `ios/Packages/DeskHost` | gebaut und bei TestFlight; am 21.12.2026 die erste ganze Sitzung auf einem echten iPhone über desk.matcloud.info (Build 20261221.2208) |
| **QuickDesk Android** | `android/` | zweiter Schritt (Abschnitt 6) |
| Kern (Server, Verträge) | Real-TTX/MatGate, `Mat.Remote.Contracts/Desk`, `Mat.Desk.Server` | gemergt (MatGate#51, Übergabe MatGate#58, Text MatGate#86) |

**Name** (Matthix.Apps `docs/NAMING.md`): Die App heißt wie das Programm auf dem PC **QuickDesk**. Sie ist das Host-Programm des Mat-Produkts MatDesk, also liegt sie im
Repo `MatDeskMobile` mit `ios/` und `android/`. „QuickDesk iOS“ steht nur ganz unten auf der Seite, bei dem, was anderswo „Über“ heißt: die feste Zeile „Bereitgestellt mit
MatDesk“, ein Satz zum Datenschutz, die Links *Datenschutzerklärung*, *Hilfe und Support* und *Impressum* (matthix.de), Version mit Build und der Hersteller. Eine eigene
Seite dafür gibt es nicht: Sie würde den roten Balken verdecken, und die Frage könnte nicht über ihr erscheinen.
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
  1. Die App liest das Ziel. Das ist ein Link (Abschnitt 3), sonst der Hauptserver desk.matcloud.info oder eine eingetippte Adresse. Sie fragt zuerst, wer dort
     ist (`GET /app/api/desk/info`): Ist es kein MatDesk-Server, sagt sie das und schickt weder Gerätenamen noch Einladung. Dann meldet sie sich an
     (`POST /api/desk/quick` mit `os: "ios"`, `device: "phone"|"tablet"`, Einladung oder Dauer-Link, `pcKey`) und zeigt **ID und Kennwort**. Fehlt dabei das Netz, holt
     der Host aus Nr. 2 beides nach, in derselben Reihenfolge. Ohne ID stehen weder Kennwort noch „Bildschirm freigeben“ da: Beides nützt dann niemandem.
  2. **Solange QuickDesk vorne ist und nichts freigegeben wird, hält die App selbst die Verbindung** (`QuickDeskHost`, Rolle `.app`): Das Gerät ist online, steht
     in der Liste und kann gefragt werden. „Bereit …“ steht erst da, wenn die Verbindung steht; sonst sagt die Karte, woran es liegt (`AppModel.statusLine`): gerade
     abgebrochen, nicht erreichbar, keine sichere Verbindung oder der Server hat zu viel zu tun. Geht die App in den Hintergrund, hält sie ihre
     Verbindung noch 20 Sekunden (die Person kann QuickDesk verlassen, während iOS zur Übertragung herunterzählt); dann endet sie, und eine Mitteilung sagt
     „QuickDesk muss geöffnet bleiben, bis Sie Ihren Bildschirm freigeben.“ Kommt die Person zurück, ist die Mitteilung weg. Hat schon jemand zugesehen oder die Person die
     Freigabe beendet, ist die Hilfe vorbei, und die Mitteilung bleibt aus (`AppModel.remindsToStay`).
  3. Erlaubt die Person eine Sitzung in der App, hat die App noch **kein Bild**: Sie beantwortet `screen.open` (der Betrachter wartet) und fordert zu „Bildschirm
     freigeben“ auf. Das Ja merkt sich das Gerät im Ordner der App-Gruppe: `allowed.json` für **genau diese Sitzung** (dazu der Name aus der Frage; gültig, solange
     sie läuft, und 2 Minuten danach) und `approval.json` für einen Server, der die Sitzung beim Wechsel beendet (Name des Supporters, 5 Minuten, **eine** Verbindung).
     Eine zurückgestellte Uhr verlängert keine der beiden Fristen. Legt der Supporter auf (`desk.bye`), sind beide Dateien sofort weg, auch während iOS schon zur
     Übertragung herunterzählt; meldet er sich wieder, wird neu gefragt. Die Karte sagt nach 3 Sekunden, dass er nicht mehr verbunden ist. Bricht nur die Verbindung ab,
     bleibt sie stehen und sagt es; kommt die Verbindung nicht wieder, endet sie, sobald das Ja nirgends mehr gilt (`AppModel.hasExpired`), und das Gerät darf wieder
     sperren. Ein Nein gilt dem Supporter, nicht nur dieser Sitzung: Was ein früheres Ja ihm noch erlaubt, ist damit auch vorbei.
  4. Startet die Übertragung, verbindet sich die Extension (Rolle `.broadcast`) mit demselben Token (`config.json`). Die zweite Verbindung ersetzt die erste
     (DeskRegistry.Attach): Der **Server** schließt die Verbindung der App, und die App verbindet nicht neu (`mayConnect`). **Die App legt nie selbst auf**, wenn die
     Extension sich meldet (`HostTurn`): Der Server zieht eine Sitzung nur von einer offenen Verbindung um. Bis zum 21.12.2026 legte sie auf, sobald die Extension „lebt“
     schrieb, also vor deren Verbindung; die Sitzung endete, und der Supporter sah nie ein Bild (im Log von desk.matcloud.info: Sitzung zu Ende, 60 ms später die neue
     Verbindung; nachgestellt in `TakeoverTests`). Beide Hosts sagen `handover` im Hello: Der Server (Matgate Schritt 17 B, ab 0.89.0) **zieht die angenommene
     Sitzung auf die neue Verbindung um** und schickt der Extension `desk.handover` (Sitzung, Betrachter, Modus, das `screen.open` des Betrachters). Die Extension macht mit
     dieser Sitzung weiter und schickt `screen.monitor` und ein Schlüsselbild; der Supporter sieht nur, dass das Bild beginnt. Ein Server vor 17 B beendet die Sitzung
     stattdessen; dann nimmt die Extension die nächste Verbindung dieses Supporters **einmal** ohne zweite Frage an (`approval.json`, das Kennwort prüft sie weiter), und
     eine Mitteilung sagt, wer jetzt zusieht. Eine Sitzung, die beim Wechsel noch gefragt wird, zieht nicht mit.
     **Das Wort des Servers allein öffnet nichts:** Ein Host übernimmt eine Sitzung nur, wenn `allowed.json` sie nennt (`DeskHandshake.adopt`), sonst antwortet er
     `screen.ended`. Das gilt auch, wenn derselbe Host nach einem Abbruch neu verbindet und der Server die Sitzung mitbringt. Die Bildqualität, die der Supporter zuletzt
     gewählt hat, bleibt nach einem Abbruch (`QuickDeskHost.wish`). Beim Wechsel von der App zur Extension beginnt das Bild so, wie er es geöffnet hat: Mehr schickt der
     Server nicht mit.
  5. Endet die Übertragung, hält wieder die App die Verbindung (wenn sie vorne ist). Ein vergessenes Token (Server-Neustart, 401 beim Attach) meldet jeder der beiden
     Hosts neu an, mit demselben PcKey bekommt er dieselbe ID (live geprüft, LiveTests). Das neue Token schreibt die App in `config.json`, auch wenn die Extension es
     bekommen hat: Mit dem alten bekäme die nächste Freigabe eine andere ID. Lehnt der Server das ab (die Einladung ist inzwischen abgelaufen, QuickDesk ist
     ausgeschaltet), beendet die Extension die Übertragung selbst, und die App nennt den Grund.
  6. Die **Frage** stellt immer die App. Die Extension hat kein Fenster. Sie schreibt die Frage in `status.json` und klopft per Darwin-Notification. Ist die App vorne, zeigt sie
     die Frage sofort als Vollbild. Ist sie es nicht, bringt eine Mitteilung „… möchte Ihren Bildschirm ansehen. Tippen Sie hier, um zu antworten.“ die Person in die App.
     Um Mitteilungen bittet QuickDesk, wenn es zum ersten Mal verbunden ist, nicht beim ersten Start. Sind sie aus, sagt es die Karte und führt in die Einstellungen von iOS,
     aber nicht, während jemand zusieht: Dann fragt niemand, und wer deswegen in QuickDesk bliebe, zeigte dem Support nur QuickDesk.
     Die Antwort geht über `answer.json` zurück; kommt sie nicht an, steht die Frage nach 3 Sekunden wieder da. Ohne Antwort gilt **Ablehnen**: Nach 3 Minuten gibt der
     Server auf, sagt dem Supporter, dass niemand geantwortet hat, und nimmt die Frage zurück; die eigene Frist von 200 s ist nur das Netz dafür. Der Host hört währenddessen
     weiter zu: Legt der Supporter auf oder bricht die Verbindung ab, verschwindet die Frage, und ein zweiter Supporter hört „besetzt“. Die Frage nennt die Adresse des
     Servers, mit dem der fragende Host verbunden ist.
  7. Läuft eine Sitzung, zeigt die App oben den **roten Balken** „*Name* sieht Ihren Bildschirm – Beenden“. Er wächst mit dem Namen, gekürzt wird nichts. Nennt der Server
     keinen Namen, steht überall „Jemand“. „Beenden“ **hält immer**: Erlaubnis und Bild sind sofort weg,
     erst danach geht `screen.ended` hinaus. Kam das Wort nicht an und bringt der Server die Sitzung zurück, sagt der Host es noch einmal. Erreicht der Klopfer der
     App die Extension nicht, merkt sie es selbst (sie sieht alle 2 s nach `allowed.json`). Die Freigabe bleibt danach bereit. „Freigabe beenden“ beendet die
     Übertragung (`finishBroadcastWithError`), das rote Symbol von iOS ebenso; danach gilt keine Erlaubnis mehr. Erst sind Erlaubnis und Bild weg, dann geht
     `screen.ended` hinaus (höchstens 1 s, `QuickDeskHost.endSharing`), dann schließt der Socket: Sonst liest der Supporter, die Verbindung sei abgerissen, und versucht es
     noch einmal. Das gilt für jedes Wort an ihn, das noch unterwegs ist, auch wenn „Beenden“ oder „Ablehnen“ es einen Augenblick vorher losgeschickt hat.
     Während der Freigabe steht auf der Karte, dass sie läuft und ob gerade jemand zusieht. Sieht jemand zu, sagt sie, wie es weitergeht: in die App wechseln, um die es
     geht; von dort beendet das rote Symbol oben die Freigabe. Sieht niemand zu, verspricht sie eine Frage nur, wenn auch eine kommt: Solange ein Ja noch gilt (die
     Verbindung ist abgebrochen, oder die Übertragung beginnt gerade), nennt sie den, der den Bildschirm ohne neue Frage sieht, sobald die Verbindung steht
     (`AppModel.expected`, `stillAllowed`). Auch das Ende hat einen Satz: Legt der Supporter auf, sagt die Seite nach 3 Sekunden, wer nicht mehr
     verbunden ist. Endet die Freigabe, ohne dass die Person hier „Freigabe beenden“ getippt hat (rotes Symbol, Sperre), sagt sie auch das (`AppModel.noticeLeaving`,
     `sharingHasEnded`). Hat die Person selbst beendet, steht nichts da: Sie weiß es.
- **Text statt Zwischenablage** (Matgate Schritt 17 C, seit 24.12.2026). iOS gibt einer App die Zwischenablage nur im Vordergrund, die Extension bekommt sie nicht. Darum geht
  nichts von selbst, sondern jeder Text ist eine Nachricht, die der andere sieht:
  - *Vom Supporter:* Die Extension nimmt ihn an, legt ihn in die App-Gruppe (`text-in-<id>.json`, `Bridge.keep`), antwortet `received` und klopft. Ist QuickDesk nicht vorne,
    bringt eine Mitteilung „*Name* hat Ihnen einen Text geschickt.“ die Person in die App, **ohne** den Text: Den sähe sonst jeder auf dem Sperrbildschirm. Oben auf der Seite
    steht er dann mit dem Namen, „Kopieren“ und „Löschen“. **Erst der Tipp auf „Kopieren“ legt ihn in die Zwischenablage.** Er steht ohne Trennstriche da, denn er
    kann eine Adresse sein.
  - *An den Supporter:* Solange jemand zusieht, steht unter der Karte ein Feld mit „Einsetzen“ (der Knopf von iOS: Er gilt als Erlaubnis, also fragt iOS nicht) und „Senden“. Die App
    legt den Text in `text-out.json` und klopft, die Extension schickt ihn und schreibt in `status.json`, was daraus wurde. Kommt 10 s lang nichts, sagt die Seite, dass er nicht
    angekommen ist, und er bleibt im Feld. Noch einmal gesendet behält er seine `id` und steht beim Supporter nur einmal.
  - *Was bleibt:* Die Texte des letzten Supporters bleiben stehen, bis die Person sie löscht, ein anderer Supporter zugelassen wird, sie den Server wechselt oder zwölf Stunden
    vergangen sind; höchstens 20. „Beenden“ nimmt einen Text zurück, der noch nicht hinausging. Im Log steht nie, was jemand schreibt.
  - Das Feld gibt es nur, wenn Server und Betrachter Texte kennen (`text` im `desk.hello` oder `desk.handover`), und nie für einen Betrachter ohne Konto.
- **Die Frage ist fest:** Titel „Darf jemand Ihren Bildschirm ansehen?“, der Satz mit Name und Server-Adresse, darunter „Bedienen kann er dieses Gerät nicht“.
  **Ablehnen** ist der hervorgehobene Standard-Knopf (immer in MatDesks Lila), Zulassen steht darunter, auf dem quer gehaltenen iPhone daneben. Ein Design ergänzt nur seinen
  `questionNote` unter dem Satz und ändert nichts an der Frage.
  Passt der Text nicht auf den Bildschirm (quer, große Schrift), rollt er. Gekürzt wird er nie, und beide Knöpfe bleiben zu sehen.
- **Bilder verlassen das Gerät nur für eine zugelassene Sitzung.** Vorher behält die Extension nur das letzte im Speicher: ReplayKit liefert Bilder nur, solange sich der
  Bildschirm ändert, und das eine Bild eines stillstehenden Bildschirms muss nach dem Umzug der Sitzung noch hinausgehen (`QuickDeskHost.refresh`, alle 200 ms, solange
  ein Bild oder ein Schlüsselbild aussteht).
- **Im Server-Log** steht in der Version, welcher der beiden Hosts sich verbindet und mit welchem Build: `0.1.0-app.<Build>`, `0.1.0-broadcast.<Build>`.
- **Sicherheit wie auf dem PC:** Kennwort mit 6 Zeichen, auf dem Gerät erzeugt; der Server kennt es nicht. Drei Versuche, dann 30 s gesperrt. Mit der eigenen Einladung
  des Supporters entfällt das Kennwort, **nie** die Frage. Anonyme Betrachter werden ohne Frage abgelehnt (kein `anonymous` im Hello). Die Server-Adresse steht groß unter
  „VERBUNDEN MIT“ oder „NICHT VERBUNDEN MIT“, während des Verbindens „SERVER“ (nicht „Ihr Support“: jeder kann eine Adresse in einen Link schreiben), der Name,
  den der Server sich gibt, nur klein („nennt sich …“). Die Adresse bricht nur um, wenn sie nicht in eine Zeile passt, dann nach einem Punkt und nie mit einem Trennstrich:
  iOS machte aus `support.mustersystemhaus.de` sonst `support.muster-systemhaus.de`, die Adresse eines anderen. Gerät-ID: eine Zufalls-UUID im Schlüsselbund (nur dieses
  Gerät). Der Server sieht nur `PcKey`, also HMAC über die Server-Adresse.

## 3. Wie der Kunde hinkommt

| Weg | Was passiert |
|---|---|
| Link der Einladung / des Dauer-Links | `quickdesk://open/<code>`. Der Code ist **derselbe** wie im Dateinamen der Desktop-Datei (`QuickDesk_<code>.exe`, base64url aus `{"v":1,"u":…,"i"|"l":…,"n":…}`). **Nur die Seiten von MatGate** bieten ihn an (MatGate#51): die Einladung mit „iPhone und iPad (App QuickDesk) – App-Link kopieren“, `/q/<code>` mit „Auf dem iPhone oder iPad: in der App QuickDesk öffnen“. Der MatDesk-Server auf desk.matcloud.info hat beides noch nicht; dort hilft die nächste Zeile. |
| Kopierter Link | Im Feld „Link oder Adresse Ihres Supports“ gilt er wie angetippt (`AppModel.use(typed:)`): `quickdesk://open/<code>` (viele Chats zeigen es nur als Text), die Seite eines Dauer-Links `…/q/<code>` und der Download für den PC `…/desk/quick/<code>/<system>` (`QuickDeskTarget.web`). Er darf mitten in einer Nachricht stehen (`pasted`), viele Chats kopieren nur die ganze. Ist er abgeschnitten (`isCut`), gilt er nicht als Adresse: Unter dem Feld steht, dass er unvollständig ist. |
| App ohne Link | „MatDesk-Server verwenden“ (desk.matcloud.info) ist hervorgehoben, denn er passt fast immer. Darunter steht das Feld für alle anderen. Eine getippte Adresse wird erst geprüft; antwortet dort kein Server für QuickDesk, steht das gleich unter dem Feld. Steht der Server im eigenen Netz, fragt iOS vorher nach dem lokalen Netzwerk; bis die Person geantwortet hat, versucht es QuickDesk weiter (10 s). Danach nennt der Satz neben dem WLAN auch den Schalter in den Einstellungen, denn iOS verrät nicht, dass es QuickDesk aussperrt. Traut iOS dem Zertifikat des Servers nicht, steht stattdessen das da: Ändern kann es nur der Support. Beides sagt auch die Karte, wenn die Adresse aus einem Link kam. |
| „Andere Adresse“ | Steht nur da, solange niemand fragt, erlaubt ist oder zusieht: Ein Tipp würde ihn hinauswerfen. „Abbrechen“ im Adressfeld führt zurück, auch zu einem Link, mit demselben Kennwort. |
| Der Server lehnt ab, oder dort ist keiner für QuickDesk | Die App sagt, warum und was zu tun ist (`AppModel.refusal`). „Erneut versuchen“ fragt noch einmal mit demselben Code: Vielleicht hat der Support QuickDesk gerade erst eingeschaltet. |
| Unvollständiger Link | Die App sagt es. Was gerade verbunden oder freigegeben ist, bleibt so. |
| Noch einmal derselbe Link | Er ändert nichts: Kennwort, ID, Frage und Erlaubnis bleiben. Ein anderer Link oder eine andere Adresse geht erst, wenn die Freigabe beendet ist. |
| Design (Schritt 16) | Wie auf dem PC: `GET /app/api/desk/info`, bei `brand` dann `GET /app/api/desk/quick/brand?code=…` und das Logo (geprüftes PNG ≤ 200 KB, ≤ 256 px). Es gibt Name, Logo, Akzent (auch auf „Bildschirm freigeben“, die Schrift darauf schwarz oder weiß), Begrüßung, Hinweis, Kontakt-Knöpfe und `questionNote`. Feste Warnungen, roter Balken, Server-Adresse und „Bereitgestellt mit MatDesk“ bleiben. |

**Adresse, Kennwort und Token** (`config.json`) gelten für diese Benutzung: höchstens 12 Stunden nach der letzten (`HostConfig.isFresh`, `AppModel.care`), und solange eine
Freigabe läuft. Danach vergisst die App sie, auch wenn iOS sie in der Zwischenzeit nur ruhen ließ und nicht beendet hat, und die Extension nimmt sie nicht mehr: iOS kann die
Übertragung aus dem Kontrollzentrum starten, ohne die App, und sie soll sich dann nicht mit dem Support von letzter Woche verbinden. Solange QuickDesk offen ist, schreibt es
sie jede Stunde neu.

Universal Links gehen nicht: Jeder Server hat eine eigene Domain, Apple bräuchte die Datei `apple-app-site-association` auf jeder. Darum das eigene Schema.

## 4. Desk-API v1: was ein Handy-Host spricht und was fehlte

Der Draht ist der des PCs (Matgate `Mat.Desk.Server/Wire/AgentWire.cs`, `agent/Mat.Agent/Desk/*`). Die genaue Abfolge mit Belegstellen steht in
`docs/HOST-WIRE.md`. Kurz:

| Schritt | Host (dieses Repo) |
|---|---|
| Anmelden | `POST /api/desk/quick` → `{deskId, attachToken mdq_…, expiresIfIdle}`. 409 `id_in_use` → noch einmal ohne `pcKey`. 403 → endgültig mit dem Wort des Servers. Antwortet etwas anderes als ein MatDesk-Server (404, eine Webseite), ist das auch endgültig – außer der Server kennt dieses Gerät schon: Dann antwortet nur der Proxy davor, und der Host versucht es weiter. |
| Verbinden | `wss://…/api/desk/attach`, `Authorization: Bearer mdq_…`. 401 → neu anmelden. Ping alle 20 s; kommt 10 s lang nichts zurück, Neuversuch mit wachsender Pause (1 → 15 s). Ebenso, wenn iOS dem Zertifikat nicht traut (`QuickDeskHost.notSecure`): Es kann erneuert werden. |
| Hello | `plugins: [{id:"screen", kind:"screen"}]`, `deskFeatures: ["viewmode", "viewonly", "handover", "text"]`, `os: "iOS 18.2"`, `platform: "ios-arm64"`; Bool-Felder als echte JSON-Bools |
| Handshake | `desk.hello` → `desk.auth` / `desk.password` → Frage → `desk.accepted {mode:"view"}` oder `desk.denied`. `desk.requestControl` → `desk.mode {view, unsupported}`. `desk.bye` beendet. |
| Bild | `screen.open` (req) → res = `screen.ready` (1 Monitor, `input:"ok"`, ohne Mikrofon und Controller; warum, steht in HOST-WIRE.md › 3), `screen.desk.features` (alles aus bis auf `text`), `screen.monitor` bei jeder neuen Größe, dann `screen.video` (H.264 Annex B) oder `screen.tiles`. Höchstens 3 Bilder ohne `screen.ack`, nach 3 s ohne Antwort ein Schlüsselbild. Scheitert VideoToolbox, macht ein neuer Encoder das nächste Bild; nach fünf Fehlern in Folge erfährt es der Betrachter (`screen.status`). |

**Was dem Kern fehlte und seit MatGate#51 da ist** (abwärtskompatibel, `DeskApi.Version` bleibt 1):

1. **„nur ansehen“ als Eigenschaft des Hosts.** Das Feature `viewmode` gibt es schon. Ein Host konnte damit „view“ antworten, und der Server nimmt den kleineren Modus.
   Aber nichts hielt den Server davon ab, ihn später auf „control“ zu setzen. Die Liste sagte auch nicht, dass Steuern unmöglich ist.
   Neu ist `DeskApi.HostFeatureViewOnly = "viewonly"`: Der Server startet jede Sitzung in „view“, fragt den Host im `desk.hello` nach „view“, beantwortet
   `desk.requestControl` selbst mit `unsupported` und hält den Modus auf „view“. Die Liste bekommt `DeskSessionEntry.ViewOnly`.
2. **Geräteart.** `QuickRequest.Device` mit `DeskDevices` (`pc`, `phone`, `tablet`); in der Liste `DeskSessionEntry.Device`, bei einem PC weggelassen.
   Dazu die Konstanten `DeskApi.OsIos`/`OsAndroid`. MatDesk (Server und Desktop-App) zeigt „iOS“, das Zeichen der Geräteart und bei `ViewOnly` nur „Ansehen“.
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
  gilt nur im Vordergrund); die Karte nennt dafür die Einstellung „Automatische Sperre“. Ist es doch passiert, steht es auf der Seite, wenn die Person zurückkommt (Abschnitt 2,
  Nr. 7).
- **Zwischenablage:** keine (`screen.desk.features`: `clipboard: false`; der Kern lässt in „view“ vom Betrachter keine durch, `ViewOnly.Allowed`), dafür Texte, die man
  schickt und kopiert (Abschnitt 2). Bilder und Dateien gehen nicht. Auf einem echten iPhone sind die Texte noch nicht ausprobiert, vor allem die Mitteilung, wenn eine andere
  App vorne ist.
- **Mitteilungen anderer Apps** sind im Bild. Die App weist darauf hin.
- **TestFlight/App Store:** App-IDs, App-Gruppe und TestFlight stehen (21.12.2026, `docs/RELEASE.md`). Offen ist der App Store: Für die Prüfung braucht es einen Hinweis,
  dass nur angesehen wird und die Person jedes Mal gefragt wird.
- **App-Link am Hauptserver:** Der MatDesk-Server bietet auf seinen Seiten noch keinen Link für iPhone und iPad an (Abschnitt 3).
- **Datenschutz:** Die App verlinkt matthix.de/matdesk-datenschutz (englisch /matdesk-privacy). Die Seiten nennen bisher nur Windows und macOS; vor dem App Store brauchen sie
  einen Abschnitt für iPhone und iPad, auch zu den Texten.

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
