# CLAUDE.md

Guidance for working in this repository. Keep it in sync with the code. Commands and paths below are relative to `ios/` (`cd ios`); `docs/` is at the root.

## What this is

**QuickDesk for iOS** – the host program of MatDesk (remote support) on iPhone and iPad: shows ID and password, asks before every access, lets a supporter WATCH the
screen (ReplayKit; iOS allows no remote control). `android/` is the second step. The concept, the decisions and what is open: `docs/CONCEPT.md` (German). The wire
the host speaks, with references into Matgate: `docs/HOST-WIRE.md`. The plan of the whole product: Matgate `docs/thixdesk-plan.md`, step 17.

Name **QuickDesk** ("QuickDesk iOS" only under the about lines), product MatDesk (Matthix.Apps `docs/NAMING.md`). Bundle `info.schmoldt.quickdesk`, extension
`info.schmoldt.quickdesk.broadcast`, app group `group.info.schmoldt.quickdesk`, link scheme `quickdesk://open/<code>` (the code of the desktop file name), icon = MatDesk's
(`node tools/icon-system/render.mjs MatDesk <dir>` in Matthix.Apps → `Resources/Assets.xcassets`), accent #9333EA (fill), text #7E22CE / #B57BFF.

## The shape

- `Packages/DeskHost` (Swift package, no UIKit, `swift test` on the Mac): `AgentWire` (Matgate `Mat.Desk.Server/Wire/AgentWire.cs`), `QuickDeskTarget` (MatDeskDesktop
  `QuickDeskName.cs`), `PcKey` (Matgate `PcKey.cs`, vector from .NET in the tests), `DeskServerAPI` (info, `POST /api/desk/quick`, design), `DeskHandshake` (Mat.Agent
  `DeskHandshake.cs` for a host that is only watched), `ScreenStream` (screen.open/ack/key/config/monitor, flow control: 3 unanswered, 3 s), `Encoders`
  (`FrameConverter` rotate+scale with VideoToolbox, `H264Encoder` Constrained Baseline with SPS/PPS before every IDR, `TileEncoder`), `Tiles` (bgrx-zlib), `HostSocket`
  (URLSessionWebSocketTask), `QuickDeskHost` (register → attach → hello → serve, reconnect), `Bridge` (app ↔ extension: JSON in the app group + Darwin notifications).
  Port rule: a change of the wire is made in Matgate first; keep names and behaviour of the C# originals.
- `App/`: `AppModel` (target from the link / master / typed address, registration, config for the extension, status, question, answer), `RootView` (ID, password,
  "Bildschirm freigeben" = `RPSystemBroadcastPickerView`, red bar, the FIXED question with default "Ablehnen", design, server line).
- `Broadcast/SampleHandler.swift`: the extension is the host while the broadcast runs (the app is suspended in the background); before that the APP's host
  (`QuickDeskHost` role `.app`, no picture) holds the connection while QuickDesk is open, and a session allowed there becomes `approval.json` for the extension
  (docs/CONCEPT.md › 2). The app never hangs up because the extension lives: the server moves the session only from an open socket and closes the app's itself
  (`HostTurn` in `Bridge.swift`, `TakeoverTests` with a small desk server); `QuickDeskHost.refresh` sends the last picture again while one is owed (ReplayKit is
  silent while the screen stands still). In the background the app's host is held 20 s (`AppModel.scene`). Questions go to the app (status.json +
  Darwin knock + a notification); no answer within `DeskHandshake.answerTime` = no. ≤ 50 MB: no MatKit, no SwiftUI there.

## Rules

- The question, the red bar, the server's address large, "Bereitgestellt mit MatDesk": fixed – a design (step 16) adds texts, never changes these.
- Every session is "view": the hello says `viewmode` + `viewonly`, `desk.accepted` says `view`, `desk.requestControl` gets `unsupported`.
- No picture leaves the device before a session is accepted.
- English keys in the code, German in `Resources/de.lproj/Localizable.strings`; `node scripts/check-strings.mjs` must say 0 before a commit.

## Building and testing (from the PC, Git Bash; on the Mac mini in /Volumes/Data/Development/MatDeskMobile/ios)

```bash
scripts/mac.sh package                                           # swift test of DeskHost
QUICKDESK_LIVE_SERVER=https://desk.matcloud.info scripts/mac.sh package   # + register/attach live
scripts/mac.sh test                                              # app unit tests in the simulator
scripts/mac.sh archive                                           # Release for a device, unsigned, checks the extension is inside
```

ReplayKit does not run in the simulator: a real session needs a device. Never two iOS runs at once on the Mac mini (one simulator for all repos).
