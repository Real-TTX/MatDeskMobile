# CLAUDE.md

Guidance for working in this repository. Keep it in sync with the code. Commands and paths below are relative to `ios/` (`cd ios`); `docs/` is at the root.

## What this is

**QuickDesk for iOS** – the host program of MatDesk (remote support) on iPhone and iPad: shows ID and password, asks before every access, lets a supporter WATCH the
screen (ReplayKit; iOS allows no remote control). `android/` is the second step. The concept, the decisions and what is open: `docs/CONCEPT.md` (German). The wire
the host speaks, with references into Matgate: `docs/HOST-WIRE.md`. The plan of the whole product: Matgate `docs/thixdesk-plan.md`, step 17.

Name **QuickDesk** ("QuickDesk iOS" only under the about lines), product MatDesk (Matthix.Apps `docs/NAMING.md`). Bundle `info.schmoldt.quickdesk`, extension
`info.schmoldt.quickdesk.broadcast`, app group `group.info.schmoldt.quickdesk`, link scheme `quickdesk://open/<code>` (the code of the desktop file name), icon = MatDesk's
(`node tools/icon-system/render.mjs MatDesk <dir>` in Matthix.Apps → `Resources/Assets.xcassets`), accent #9333EA (fill, `DeskColors.fill`: a prominent button needs it as its
tint), text #7E22CE / #B57BFF (AccentColor).

## The shape

- `Packages/DeskHost` (Swift package, no UIKit, `swift test` on the Mac): `AgentWire` (Matgate `Mat.Desk.Server/Wire/AgentWire.cs`), `QuickDeskTarget` (MatDeskDesktop
  `QuickDeskName.cs`; `web` reads the code out of a link for a browser, `pasted` finds a link in a whole message, `isCut` one that is not complete), `PcKey` (Matgate
  `PcKey.cs`, vector from .NET in the tests), `DeskServerAPI` (info, `POST /api/desk/quick`, design; `RegistrationError` says whether to try again: `refused` and
  `noDeskServer` are final, `retry`, `unreachable` and `notSecure` - iOS does not trust the server's certificate - are not), `DeskHandshake` (Mat.Agent
  `DeskHandshake.cs` for a host that is only watched; the question runs on a task of its own, so the connection reads on - taking it back cancels that task), `AnswerBox`
  (waits for the person's answer, in the app and in the extension), `ScreenStream` (screen.open/ack/key/config/monitor, flow control: 3 unanswered, 3 s), `Encoders`
  (`FrameConverter` rotate+scale with VideoToolbox, `H264Encoder` Constrained Baseline with SPS/PPS before every IDR, `TileEncoder`; they live on `QuickDeskHost.pictures`
  only - whoever wants new ones sets `anew` -, and one that fails is replaced for the next picture), `Tiles` (bgrx-zlib), `HostSocket` (URLSessionWebSocketTask, good for
  one connection; whoever made it closes it, else its URLSession stays), `QuickDeskHost` (register → attach → hello → serve, reconnect after 1, 2, 4 … 15 s; `status.problem`
  says what is wrong; `wish` = the picture the viewer last chose, for when a broken connection comes back), `Bridge` (app ↔ extension: JSON in the app group + Darwin
  notifications; `allowed.json` = the session the person allowed, `approval.json` = one more connection of that viewer for a server that does not move the session;
  `text-in-<id>.json` = a text of the supporter, `text-out.json` = the one the person sends), `SessionText` (Matgate step 17 C: `clean`, `refusal`, the limits of `DeskTexts.cs`).
  Port rule: a change of the wire is made in Matgate first; keep names and behaviour of the C# originals.
- `App/`: `AppModel` (target from the link / master / typed text, registration, config for the extension, status, question, answer; `use(typed:)` takes a pasted link like a
  tapped one and asks an address first who is there, `typed` = what the form says about it; `statusLine` = what the card says about the connection, `refusal` = why there is
  no card, `problem` = the note above both: why a link did not count, who hung up (`noticeLeaving`), that the sharing ended without a tap in QuickDesk (`sharingHasEnded`).
  Each cause has a sentence of its own that says what to do. `offersOtherAddress` / `offersNewPassword` = never while that would throw a supporter out; `failedStep`,
  `isWaitingInList`, `warnsOfMissedQuestions` = the other decisions of the page, here because tests see the model only; `previous` = where "Cancel" leads back;
  `care` = whether server, password and token are kept, written anew or, after twelve hours without
  use, forgotten - iOS lets an app rest for days without a new start; asks for notifications when it is connected, not at the first start; `texts`, `draft`, `sending`, `takesText` = the texts of a session), `RootView` (one page without a
  navigation bar: red bar as its top inset, else `StatusBarCover` - up to iOS 18 the text that scrolls stood behind the clock; ID, password and "Bildschirm freigeben" =
  `RPSystemBroadcastPickerView` only with an ID, the FIXED question with default "Ablehnen", design, server line, and what other apps have on a page "Über": that would
  hide the red bar and the question). A supporter without a name is "Someone" (`ViewerName`; the extension has the same rule). Tests give `AppModel` a folder, a
  `URLSession`, `Notifications` and a clock of their own.
- `Broadcast/SampleHandler.swift`: the extension is the host while the broadcast runs (the app is suspended in the background); before that the APP's host
  (`QuickDeskHost` role `.app`, no picture) holds the connection while QuickDesk is open, and a session allowed there goes on in the extension
  (docs/CONCEPT.md › 2). The app never hangs up because the extension lives: the server moves the session only from an open socket and closes the app's itself
  (`HostTurn` in `Bridge.swift`, `TakeoverTests` with a small desk server); `QuickDeskHost.refresh` sends the last picture again while one is owed (ReplayKit is
  silent while the screen stands still). In the background the app's host is held 20 s (`AppModel.scene`). Questions go to the app (status.json, which
  only `StatusWriter` writes, + Darwin knock + a notification); no answer = no: the server gives up after three minutes and tells the supporter that nobody answered, `DeskHandshake.answerTime` is longer on
  purpose. When the server turns the host away, the broadcast ends by itself. ≤ 50 MB: no MatKit, no SwiftUI there.

## Rules

- The question, the red bar, the server's address large, "Bereitgestellt mit MatDesk": fixed – a design (step 16) adds texts, never changes these. The question is never cut:
  its text scrolls, its buttons stay in sight.
- Every session is "view": the hello says `viewmode` + `viewonly`, `desk.accepted` says `view`, `desk.requestControl` gets `unsupported`.
- No picture leaves the device before a session is accepted.
- Only the person's yes for exactly this session opens the screen, never the server's word: `desk.handover` is taken over only with `Bridge.allowed`, which `DeskHandshake`
  alone writes (with the yes) and deletes (the viewer left, "End"); a broken connection keeps it for two minutes. An approval lets one connection in, and goes with the
  viewer's bye as well. A no takes back whatever an earlier yes to the same person still allows.
- A time counts in both directions (`abs`): supporters have people correct their clock, and nothing may last longer, or stand still, because it went back.
- "End" holds: first the permission and the picture are gone here, then the viewer is told (`QuickDeskHost.endSession`, `AppModel.endSession`); never wait for a send
  before that. When the sharing ends, the connection goes last: `endSharing` waits for every word to the viewer that is on its way (`tell`, `underWay`), at most a second -
  also for one that `hold` or a tap right before had sent off.
- Whatever ends the sharing or changes the server calls `Bridge.revoke()`.
- Texts (docs/CONCEPT.md › 2): nothing reaches the clipboard without the person's tap on "Copy", nothing is read from it but with the system's paste button (`SystemPasteButton`), a text is
  never in a notification or a log, and the next supporter sees nothing of the one before (`AppModel.meet`). What came is shown with `Text(address:breaks:)`: no hyphens, nothing invisible.
- English keys in the code, German ("Sie", "Kennwort") in `Resources/de.lproj/Localizable.strings`; the extension has tables of its own (`Broadcast/de.lproj` and `en.lproj`, the
  same keys in both). `node scripts/check-strings.mjs` must say 0 before a commit. The people who read them are no technicians: one sentence, what to do, a button.
- Text grows with the size the person chose and is never cut (no fixed height, no `lineLimit` for a sentence); whatever is tapped is 44 points high (`tapArea`). The
  address of a server is shown with `Text(address:)` (MatKit) or `AddressSentence` only: iOS would hyphenate it, and that is the address of somebody else.
- What changes on the page without a tap on it is said to VoiceOver as well (`announce` in `RootView.swift`): who watches, the connection, a note, a refusal, what the form
  says. A new text of that kind needs a line there; what must not be missed is `important`.

## Building and testing (from the PC, Git Bash; on the Mac mini in /Volumes/Data/Development/MatDeskMobile/ios)

```bash
scripts/mac.sh package                                           # swift test of DeskHost
QUICKDESK_LIVE_SERVER=https://desk.matcloud.info scripts/mac.sh package   # + register/attach live
QUICKDESK_LIVE_SERVER=http://127.0.0.1:7093 QUICKDESK_LIVE_TEXTS=3 …      # + LiveTests.testTextsGoBothWaysWithARealSupporter: says ID and password, lets EVERYBODY in and sends
                                                                 #   each text back (a test server through `ssh -R`; `swift test` holds its output back: xcrun xctest shows the ID at once)
scripts/mac.sh test                                              # app unit tests in the simulator
scripts/mac.sh screenshots                                       # every state as a picture (then fetch-screenshots → build/screenshots); an iPad:
SIM_UDID=<an iPad> SCREENSHOT_CLASS=IPadScreenshotTests scripts/mac.sh screenshots
scripts/mac.sh archive                                           # Release for a device, unsigned; check-release.sh first, then checks the extension is inside
bash scripts/check-release.sh QUICKDESK_                         # also on the PC: no hook of the tests ships, every API with a required reason is in PrivacyInfo.xcprivacy
```

The tour (`UITests/`) shows made-up states (`QUICKDESK_DEMO`, `AppModel.demo`, DEBUG only): a new state of the page gets one there and a line in `ScreenshotTests.pages`.
ReplayKit does not run in the simulator: a real session needs a device. The App Store (texts, pictures, notes for App Review): `store/`, `scripts/store-shots.sh`, docs/RELEASE.md. Never two iOS runs at once on the Mac mini (one simulator for all repos).
