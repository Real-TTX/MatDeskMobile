# Desk-Host-Draht (QuickDesk als Host, Nachbau)

Gelesen aus Real-TTX/MatGate dev (12b6498, 20.12.2026). Pfade beziehen sich auf das MatGate-Repo; `ThixDesk/` meint Real-TTX/MatDeskDesktop. Rahmen: `[u32 BE Länge des Kopfs][JSON-Kopf UTF-8][Nutzlast]`, eine binäre WebSocket-Nachricht je Rahmen (`Mat.Desk.Server/Wire/AgentWire.cs`). Seit MatGate#51 sagt ein Handy-Host zusätzlich `viewonly` (siehe CONCEPT.md › 4), seit MatGate#58 auch `handover`: Der Server zieht eine zugelassene Sitzung auf eine neue Verbindung desselben Geräts um (§2a Nr. 8, CONCEPT.md › 2). Seit MatGate#86 (Matgate 0.96.0) auch `text`: Text zwischen dem Supporter und der Person (§2a Nr. 9 und 10, CONCEPT.md › 2).

## 0. Ground rules of the wire

| Rule | Detail | Ref |
|---|---|---|
| Header JSON | `{"id":<long>,"kind":"req"\|"res"\|"evt","op":"...","error":"..."?,"data":{...}}`. camelCase, case-insensitive read (JsonSerializerDefaults.Web), nulls omitted. `id` is 0 for events. | AgentWire.cs:21-61 |
| Max message | **4 MiB** header+payload, either direction. A bigger message from the host makes the server's `ReceiveAsync` throw `InvalidDataException` → **the whole attach link drops** (every session). Keep H.264 key frames well below 4 MiB. | AgentWire.cs:52, 104-107; AgentLink.cs:279 |
| `session` in data | Every host→server `screen.*` / `desk.*` event MUST carry `data.session` = the session id; the server routes by it and silently drops events without/unknown session. | AgentLink.cs:262 |
| Session id | `^[A-Za-z0-9-]{8,64}$` (anonymous ones: `"a"+32 hex`). | ScreenOps.cs:11; DeskAnonymous.cs:85 |
| Requests | Only one request the server ever sends a desk host: `screen.open` (req, needs a `res` with the same `id`, `kind:"res"`, `op:"screen.open"`). Timeout 60 s. A `res` with `"error":"text"` → viewer gets `screen.error {message:text}` and the session ends. `hello` as req is also answered by the C# host (Connection.cs:80-83) but the desk server never sends it. Unknown req → answer `res` with `error`. | AgentLink.cs:58,153-178; DeskRelay.cs:533-541; Connection.cs:73-104 |
| Events | Everything else is `evt`. Unknown ops: ignore (the C# host ignores them). | Connection.cs:39-57 |
| WS | `GET wss://<server>/api/desk/attach`, `Authorization: Bearer mdq_...`; 401 on connect = token forgotten → re-register (`POST /api/desk/quick`). C# uses WS keep-alive 20 s. | DeskHost.cs:641-660 |

## 1. hello (host → server, first frame, evt)

Built in `agent/Mat.Agent/Connection.cs:106-133`, parsed in `Mat.Desk.Server/Wire/AgentLink.cs:303-343`.

```json
{"id":0,"kind":"evt","op":"hello","data":{
  "protocol":"1", "version":"0.1.0", "name":"Annas iPhone", "machine":"Annas iPhone", "user":"",
  "os":"iOS 18.2", "platform":"ios-arm64", "autoUpdate":false, "canUpdate":false,
  "plugins":[{"id":"screen","kind":"screen","title":"Bildschirm","microphone":false,"gamepad":false}],
  "deskFeatures":["viewmode","viewonly","handover","text"]}}
```

| Field | Needed? | What the server does with it |
|---|---|---|
| `name`,`version`,`machine`,`user`,`os` | read via safe `Text()`; logged only | AgentLink.cs:327-332, 132/143. The list shown to viewers uses the **QuickRequest** `name`/`os`, not the hello (DeskRegistry.cs:373,1222). |
| `platform` | optional; default `"win-x64"` | Only used by `OsOf()` for *installed devices* (prefix win/osx/linux → windows/macos/linux, else `hello.os.ToLowerInvariant()`), DeskRegistry.cs:1282-1288. Irrelevant for a quick host. Send e.g. `ios-arm64`/`android-arm64`. |
| `autoUpdate`,`canUpdate` | **if present must be JSON bool** (`GetValue<bool>()` throws otherwise → hello fails, link rejected) | AgentLink.cs:333-334 |
| `plugins[]` | **required: one entry with `kind:"screen"`**. Checked only after desk.accepted; missing → viewer gets `screen.error "This host does not share its screen."` | DeskRelay.cs:495-498 |
| plugin `id`,`kind`,`title` | strings (`GetValue<string>`, wrong type throws) | AgentLink.cs:318-321 |
| plugin `microphone`,`gamepad` | optional, **bool if present** | AgentLink.cs:323-324; AgentPlugin.cs:41-49 |
| plugin `variants` | omit | AgentLink.cs:310-314 |
| `deskFeatures[]` | strings, max 16, dedup | AgentLink.cs:338-340; see §5 |

Hello must arrive within **15 s** of the WS opening or the attach is dropped (AgentLink.cs:141). If the registration was replaced/expired the socket is closed right after (DeskRelay.cs:62-67).

## 2. Server → host messages of one session (in order)

All `evt` except `screen.open`. Server side: `Mat.Desk.Server/DeskRelay.cs` (ServeViewerAsync 89-329, OpenWhenAcceptedAsync 478-542, HostListener 748-828). C# host side: `agent/Mat.Agent/Desk/DeskHandshake.cs`, `DeskGate.cs`, `Screen/ScreenPlugin.cs`.

### 2a. Handshake

| # | Op (dir) | Data (exact keys) | Host must |
|---|---|---|---|
| 1 | `desk.hello` (S→H) | `{session, viewer, server, inviteOwner, picture, quality, mode, anonymous?, limit?, text?}` — `inviteOwner` bool (always present, false default), `picture` "tiles"\|"h264", `quality` e.g. "auto", `mode` "view"\|"control", `anonymous` only present when true, `limit` int seconds or null/absent, `text:true` only when the viewer takes texts and the host said `text` (row 9). Record `DeskHello` DeskTypes.cs:286-292; sent DeskRelay.cs:189-200. | If already serving another session → `desk.denied busy`. If locked (3 wrong pw, 30 s) → `desk.denied password`. If `anonymous:true` and host did not advertise `anonymous` → `desk.denied declined`. Else: `inviteOwner:true` (and not anonymous) → skip password, ask the person; otherwise send `desk.auth`. Same session greeting twice → ignore. (DeskHandshake.cs:383-451) |
| 2 | `desk.auth` (H→S→V) | `{session, passwordRequired:true, attemptsLeft:3}` (`DeskAuth`, DeskTypes.cs:296-299; DeskHandshake.cs:806-807) | Server relays only before decision (DeskRelay.cs:754-760). Not mandatory — server never requires it. |
| 3 | `desk.password` (V→S→H) | `{session, password}` (server strips everything else; drops >100 chars) DeskRelay.cs:212-221 | Constant-time compare with the 6-char session password (alphabet `ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789`, DeskHandshake.cs:40-56). Wrong: `tries++`; <3 → `desk.auth` with `attemptsLeft = 3 - tries`; ==3 → `desk.denied password`, lock new hellos 30 s. Right → ask person. Ignore password for wrong session/step or >100 chars. (DeskHandshake.cs:453-503) |
| 4 | `desk.accepted` (H→S) | `{session, mode, until?}` — `mode` "view"\|"control" (host decides; server takes **min(requested, host's)** → host answering "view" forces view), `until` ISO-8601 DateTimeOffset only for limited (anonymous) sessions. DeskTypes.cs:306-309; server DeskRelay.cs:761-769, 679-686. | Send after the person says yes. |
| 4' | `desk.denied` (H→S) | `{session, reason}` reason ∈ `password`,`declined`,`busy` (anything else is mapped to `declined`) DeskRelay.cs:789-793 | On no / busy / lock. A no also takes back what an earlier yes to the same viewer still allows (`Bridge.allowed`, `Bridge.approval`): else their next connection came in unasked. |
| — | answer timeout | Server waits **3 min** after `desk.hello`; then viewer gets `denied timeout` and host gets `desk.bye`. DeskRelay.cs:43,201,578-591 | Leave the end to the server: only it says `timeout` ("nobody answered"), whatever the host sends becomes `declined` ("said no"). The host's own time is longer (`DeskHandshake.answerTime`, 200 s), for when that bye does not come. |
| 5 | `desk.mode` (H→S) | `{session, mode, reason}`; reasons passed through: `granted`,`revoked`,`declined`,`timeout`,`unsupported` (others → granted/revoked by mode). Only after accepted. DeskRelay.cs:772-785; DeskTypes.cs:342-353 | Answer to `desk.requestControl`, or person takes control back (`view`,`revoked`). |
| 6 | `desk.requestControl` (S→H) | `{session}`. Only forwarded when session is accepted, mode is view, and host has `viewmode` but not `viewonly` (then the server answers `unsupported` itself). DeskRelay.cs:224-232, 401-424 | View-only host, for a server from before `viewonly`: reply `desk.mode {session, mode:"view", reason:"unsupported"}` (accepted by server, DeskRelay.cs:778). C# behaviour: ask person (60 s timeout → `timeout`, no → `declined`, 10 s pause after no), already control → resend `granted` (DeskHandshake.cs:606-708). |
| 7 | `desk.bye` (S→H) | `{session}`. Sent when the viewer socket ends (always for quick hosts, after `screen.close` if the screen was open). DeskRelay.cs:295-312 | End question/session; drop state, and the person's permission with it: for this session and for the viewer's next connection (`Bridge.allowed`, `Bridge.approval`). A lost attach connection = bye for every session on it (DeskGate.cs:308-322) – only the permission stays, two minutes for the session: the server can bring it back, see 8. |
| 8 | `desk.handover` (S→H) | `{session, viewer, mode, screen?, text?}` — `text` as in `desk.hello`, `screen` = the data of the viewer's `screen.open`, left out while that is not open. DeskTypes.cs:218-221, 421-425; sent DeskRegistry.cs:509-541 | An **accepted** session moved to this connection: another one with the same token took the socket over (QuickDesk's app → its broadcast extension), or the host is back after a broken one. Only when the hellos of the old AND the new connection said `handover`; a question that is still open does not move. **The server's word opens nothing:** the host goes on only when the person allowed exactly this session on this device (`DeskHandshake.adopt`), else it answers `screen.ended {session, reason:"closed"}` and sends no picture. Going on: no `desk.accepted`, no `res`; with `screen` the host sends `screen.desk.features`, `screen.monitor` and a key picture, `seq` from 1 again. The server keeps the `screen.open` only, not what the viewer changed since with `screen.config`: after a broken connection the host goes on with what it last heard (`QuickDeskHost.wish`), and the broadcast's host, which never heard it, begins as the screen was opened. If the server keeps the changes too one day, its word is the newer one, and `wish` can go. |

| 9 | `desk.text` (S↔H) | `{session, id, text}` (`DeskText`, DeskTexts.cs). `id` by the sender, `[A-Za-z0-9-]{1,64}`; at most 10 000 UTF-16 units; the server cleans it (`DeskTexts.Clean`: `\n` as line end, no control characters but the tab, no halves of a surrogate pair, no marks that turn the direction of writing). Only in an accepted session, for a host with `text` in its hello and a viewer with `text:true` in `desk.hello` (never an anonymous one); at most 20 a minute in each direction. | From the viewer: clean it once more (`SessionText.clean`), show it to the person and answer (row 10) — a text whose `id` is known already is answered, not shown again. To the viewer: only a text the person sent, and only when the hello or the handover said `text:true`. Never write a text to a log or into a notification. |
| 10 | `desk.textState` (S↔H) | `{session, id, state, reason?}` (`DeskTextState`): `received` (the receiver has it), or `refused` with `unsupported`, `not_accepted`, `empty`, `too_long`, `too_many` (the server says it, or the receiver). | Without an answer after 10 s (`SessionText.answerTime`) the text did not arrive; sent again it keeps its `id`. A server from before 17 C drops both ops and says nothing. |

Server-to-viewer `desk.mode {reason:"start"}` after accept is synthesised by the server (DeskRelay.cs:702) — the host does not send it.

Other `desk.*` the server may send only if the host advertised the matching feature: `desk.relay` (relay), `desk.offerPermanent`/`desk.permit`/`desk.permanentCancel` (permanent). See §5.

### 2b. Screen (after desk.accepted)

| Op | Kind | Data | Notes |
|---|---|---|---|
| `screen.open` | **req** (needs res) | `{session, picture, maxWidth, quality, resolution, fitWidth, fitHeight, monitor?, selfMark?, viewOnly?}`. `monitor` only if viewer chose ≥0. In view mode: `viewOnly:true`, `resolution:"native"`, `fitWidth:0`, `fitHeight:0`. DeskRelay.cs:502-533 | Defaults from the viewer URL: picture "tiles" if none given (DeskEndpoints.cs:622-626), quality "auto", resolution "native", maxWidth 2560, monitor -1. C# clamps maxWidth 640..7680; quality→fps low 20 / medium 30 / else 60; bitrate per 1080p low 1.5 / medium 4 / else 8 Mbit (ScreenPlugin.cs:790-806, 1286-1305). `res.data` is forwarded **verbatim** as `screen.ready` (DeskRelay.cs:535). After the res the C# gate sends `screen.desk.features` (DeskGate.cs:205-210). |
| `screen.config` | evt | any of `{monitor, maxWidth, quality, fps, resolution, fitWidth, fitHeight, fitUser, selfMark, picture}` (`picture` "tiles"\|"h264" switch). In view mode the server strips `resolution/fitWidth/fitHeight` (ViewOnly.cs:166-171). | ScreenPlugin.cs:1727-1771. A phone host can ignore resolution/fit; honour `picture`, `quality`, `maxWidth`. |
| `screen.ack` | evt | `{session, seq}` — the highest picture the viewer has *shown*; cumulative (host keeps max). | ScreenPlugin.cs:1671-1703 |
| `screen.key` | evt | `{session}` — send an IDR (with SPS/PPS) next. | ScreenPlugin.cs:381-383, 1722-1725 |
| `screen.close` | evt | `{session}` (server strips nothing; the host ignores any `reason` from outside, DeskGate.cs:269-273). Sent before `desk.bye` when the viewer left. | Stop capture. C# then emits `screen.ended {reason:"closed"}` (harmless; viewer is gone). |
| `screen.input` | evt | see below. **Dropped by the server in view mode** (ScreenOps.cs:35-38, DeskRelay.cs:258-276). | ScreenPlugin.cs:1925-2004 |
| others the viewer may send | evt | `screen.audio {on, codec}`, `screen.windows {}` (browser sends it right after ready), `screen.window`, `screen.sas`, `screen.clip.*`, `screen.pad`, `screen.mic`, `screen.usb.*`, `screen.lan.request/stop`. List: ScreenOps.cs:13-32. Server drops non-small frames (>64 KiB) except clip/mic/usb data (ScreenOps.cs:52-71). | Minimal host: ignore all. (No answer to `screen.windows` = "this host lists no windows".) |

Flow control (host side, ScreenPlugin.cs:744, 1154-1165, 1307-1322): `seq` is a per-session counter **starting at 1** (the browser does not ack seq 0: `if (sequence)` AgentScreenPage.cs:503). Do not send when `sent - acked >= 3`. If no ack for **3 s** while blocked: set `acked = sent` and force a key frame. The 3 s begin with the last ack or, when everything was acked, with the next picture that goes out: a screen that stood still is no viewer that does not answer (`ScreenStream`; the C# host still counts from the last ack alone, and when the clock is set back its picture stands still until the clock has caught up). Tiles share the same seq/ack counter. Server-side safety net: the viewer is cut off when >2000 frames or >32 MiB are queued for it (DeskRelay.cs:837-839).

`screen.input` shapes (sent by the browser AgentScreenPage.cs:1644-1689, 1741, 2251-2255, 2385; parsed ScreenPlugin.cs:1925-2004; flags `d`/`e` must be JSON bool or the input is dropped, ScreenInput.cs):

| `t` | Fields | Meaning |
|---|---|---|
| `m` | `x, y, w, h` (ints) | absolute pointer in the coordinate space of `screen.monitor width/height`; `w/h` = the size x/y were computed for → host scales `x*W/w`. No `w/h` = take as is. |
| `b` | `b` (0 left, 1 middle, 2 right, 3/4 X1/X2), `d` bool | button down/up (InputInjector.cs:58-68) |
| `w` | `dy`, `dx` (clamped ±1200; wheel units, 120 = one notch) | scroll |
| `k` | `s` (PC set-1 scan code, low byte), `e` bool extended, `d` bool, `ks`, `ag` | key |
| `u` | `text` (≤4096 chars) | type text |
| `r` | — | release everything held |

There is **no touch event type**: phone/tablet viewers translate touch to `m`+`b` (AgentScreenPage.cs:584-600 "touchpad"/"direct" pointer modes). A touch-capable mobile host must map `m`/`b 0` → tap/drag itself.

## 3. Host → viewer (all evt except screen.ready, all with `session`)

| Op | Data | Payload | Who reads it |
|---|---|---|---|
| `screen.ready` (= res of screen.open) | `{session, monitor, width, height, monitors:[{index,name,width,height,primary,left,top}], microphone, gamepad, input}` — C# ScreenPlugin.cs:240-254, 148-165. `microphone`/`gamepad` strings ("ok"/"off"/"nodriver"...), `input` "ok"\|"blocked". Browser also reads optional `attached, clipImage, clipFiles, audio, qualityColours, fewerColours` (AgentScreenPage.cs:1367-1423). | none | Browser: `remote.width/height = width/height`, fills monitor menu (missing list ok). ThixDesk: `Allocate(width,height)` (DeskScreen.cs:659-667). For a phone: `monitor:0`, one monitor entry `primary:true,left:0,top:0`, `audio:false`, `clipFiles:false`, `clipImage:false`, and `input:"ok"`, also when it can only be watched: "blocked" is only for a Mac that swallows mouse and keys, and the browser lays its note `noInput` over the picture (MatDesk's viewer has no words for it: a dark area with nothing on it, until 22.12.2026 over every iPhone). `microphone` and `gamepad` are optional for the browser: without them it offers neither, with "off" it shows the button of the microphone and speaks of "the settings of the agent". A phone leaves them out. |
| `screen.monitor` | `{session, monitor, width, height, monitorWidth, monitorHeight, monitorName, monitorLeft, monitorTop, primary, monitors[], window:"", videoWidth, videoHeight, picture:"h264"\|"tiles", modes:[], saved, resolution, resolutionHeld:"", selfView:false}` (ScreenPlugin.cs:1355-1423). `width/height` = **input/coordinate space**; `videoWidth/videoHeight` = encoded size. Optional `resizable:false` (browser). | none | Sent when the encoder is (re)made, i.e. at start and on every size change, **before** the first frame of the new size. `picture` is what the viewer goes by (ThixDesk switches decoder, DeskScreen.cs:669-677, 1013-1027). `modes` <2 entries hides the resolution menu (AgentScreenPage.cs:1442-1445). |
| `screen.monitors` | `{session, monitors, monitor?}` | none | optional |
| `screen.video` | `{session, seq, key, width, height}` (+`picture:"pyrowave"` only on LAN, never via server — ScreenOps.cs:41-43) ScreenPlugin.cs:1307-1322 | H.264 **Annex B** access unit | see below |
| `screen.tiles` | `{session, seq, key (whole screen), format:"bgrx-zlib", x, y, width, height, screenWidth, screenHeight}` | zlib (RFC 1950) of rows `width*4` bytes BGRX, no gaps (ScreenTiles.cs) | ThixDesk only (DeskScreen.cs:687-694, 970-1000). **The browser viewer has no `screen.tiles` handler** (AgentScreenPage.cs:1356-1625). |
| `screen.pointer` | `{session, x, y, visible}` (monitor space) ScreenPlugin.cs:1647-1669 | none | optional (a phone has no pointer: omit) |
| `screen.cursor` | `{session, x, y}` hotspot | PNG | optional |
| `screen.desk.features` | `DeskSessionFeatures` → `{session, clipboard, files, audio, maxFileBytes, maxFiles, usb, lan, text?}` (+`usbReason`,`lanReason` if non-null; `text` only when true) DeskTypes.cs:363; DeskGate.cs:654-668 | none | optional; without it viewers show none of the switches. Minimal: all false/0. With `text:true` a viewer offers "send text", when the server lists `text` as well. |
| `screen.ended` | `{session, reason}` — `closed` (person ended / bye), `time_limit` (anonymous limit), `taken` (another viewer took it). Reason format `[a-z_]{1,32}`. ScreenPlugin.cs:325-347, 422-424; DeskRelayTypes.cs:169-178 | none | Ends the viewer (browser closes its socket → server sends `screen.close` + `desk.bye`). This is how a host ends an accepted session itself (C# host sends no desk.* for that, DeskGate.cs:83-104). When its connection goes as well (the end of the broadcast), the word has to be out before the socket closes, also one that was sent off right before (`QuickDeskHost.endSharing`, at most 1 s; the same for `desk.denied`): else the server only sees a connection that broke, and the viewer reads `screen.error` "The connection to the host was lost." |
| `screen.error` | `{message}` | none | Normally produced by the **server** (failed screen.open, lost host); a host reports open failure as `res.error` instead. |
| `screen.status` | `{session, state, message?}` state ∈ `unavailable`,`ok`,`nosound`,`switching`,`nocad`,`nopads`,`clipfailed`,`error` | none | optional (e.g. `unavailable` while ReplayKit paused, `ok` when back) AgentScreenPage.cs:1540-1569. QuickDesk: `error` with a message after five pictures in a row that could not be made, `ok` with the next one that could. |
| `screen.stats` | `{session, fps, kbps, rtt, agentMs, encoder, fpsLimit}` once a second | none | optional |

### H.264 requirements (`screen.video`)
- Annex B start codes, **one access unit per message**, `key:true` iff it contains an IDR (NAL 5).
- **Every key frame must carry SPS (7) + PPS (8) in-band in front of the IDR**: the browser configures WebCodecs without `description` and derives the codec string `avc1.PPCCLL` from the SPS bytes found in the key payload (AgentScreenPage.cs:465-474, 547-561); the C# encoder prepends them when the encoder does not (H264Encoder.cs:246-250).
- Profile: C# sets **Baseline (66)**, no B-frames, low-latency, CBR, IDR only on demand (H264Encoder.cs:55-60,154). Use Constrained Baseline (`42e0xx`/`42c0xx`); tests expect `avc1.42C0xx` (tests/unit/Video.Tests/EncoderTests.cs:170). Level must cover the size. No B-frames (browser decodes with timestamp = seq*33333, no reordering).
- `width/height` in each key frame's data = encoded size; the browser reconfigures the decoder when codec or size changes on a key frame and crops output to that size (AgentScreenPage.cs:489-494, 547-558). Even dimensions (C# rounds down to even, Nv12.cs:11-14).
- First frame of a session (and after every size change) must be a key frame; the browser acks and asks `screen.key` for a delta that arrives unconfigured (AgentScreenPage.cs:562-566). On decode error it resets and sends `screen.key`; ThixDesk falls back to tiles after repeated failures (`screen.config {picture:"tiles"}`, DeskScreen.cs:1105-1118).
- Video may be smaller than `screen.monitor width/height` (C# halves when width > maxWidth); both viewers stretch it to the monitor size (ThixDesk DeskScreen.cs:1063-1090).

## 4. Required vs optional (view-only host, later touch)

| Item | View-only host | Touch later |
|---|---|---|
| hello with `plugins:[{kind:"screen"}]` | required | same |
| `deskFeatures:["viewmode","viewonly"]` | strongly recommended (see below) | `["viewmode"]` |
| `handover` in the hello, `desk.handover` | needed where two hosts take turns on one registration (iOS: app and extension) and to go on after a broken connection | optional |
| desk.hello → desk.auth/password → desk.accepted/denied | required (auth may be skipped only for `inviteOwner`) | same |
| desk.bye handling | required | same |
| desk.requestControl → `desk.mode {mode:"view",reason:"unsupported"}` | required if `viewmode` advertised (else the viewer waits forever for an answer); with `viewonly` only an older server asks | answer per person's choice |
| screen.open res (= screen.ready) | required, `input:"ok"` | same |
| screen.monitor (+ again on rotation) | required (picture + sizes) | same |
| screen.video H.264 | required for the browser | same |
| screen.tiles | optional; needed only for a ThixDesk without H.264 library (it asks `picture=tiles` and stays black on H.264-only). If unsupported, always report `picture:"h264"` in screen.monitor. | — |
| screen.ack / screen.key / screen.close | required | same |
| screen.ended | required to end a session from the device | same |
| screen.input | ignore (server drops it in view anyway) | map `m`/`b`/`w`/`u`/`k`/`r` |
| `text` in the hello and in `screen.desk.features`, `desk.text`, `desk.textState` | optional: text to and from the person, on a device that shares no clipboard | not needed where the clipboard is shared |
| screen.desk.features, status, stats, pointer, cursor | optional | — |

**Without `viewmode`:** the server treats the host as "pre-modes": a viewer asking `mode=view` is refused with `desk.denied view_unsupported` (DeskRelay.cs:181-185) and the viewer must reconnect as control; `desk.requestControl` is answered by the server itself with `desk.mode unsupported` (DeskRelay.cs:417-421); lists show `viewMode:false` (DeskRegistry.cs:79; DeskTypes.cs:47-53). The control session then gets input forwarded (host just ignores it).

**Forcing view (existing mechanism):** advertise `viewmode`, and answer every `desk.hello` with `desk.accepted {session, mode:"view"}` regardless of the requested mode — the server takes the lower mode (`SessionState.Start`, DeskRelay.cs:679-686), tells the viewer `desk.accepted mode:"view"` + `desk.mode start` and from then drops all input (ScreenOps.cs:35-38). The C# host itself always echoes the requested mode (DeskHandshake.cs:548, 809) — host-side downgrade is allowed by the contract ("the host may give less", DeskRelay.cs:677) but unused by C#. `desk.mode reason:"notallowed"` is server-only (devices, DeskRelay.cs:403-409); a host should use `unsupported` (or `declined`). With `viewonly` (§5) the server does all this itself; the host still answers `view`, for a server that does not know it.

## 5. deskFeatures (host hello) — all opt-in

| Value | Constant | Enables | Without it |
|---|---|---|---|
| `viewmode` | DeskApi.HostFeatureViewMode (DeskApi.cs:80) | viewers may ask "view"; host gets `desk.requestControl` | §4 above |
| `viewonly` | HostFeatureViewOnly (MatGate#51) | the device can only be watched: the server starts every session in `view`, asks for `view` in `desk.hello`, answers `desk.requestControl` itself; the list says `viewOnly` | the host forces view, §4 above |
| `handover` | HostFeatureHandover (DeskApi.cs:138, MatGate#58) | an accepted session moves to the next connection of the same registration (`desk.handover`, §2a) | the session ends with the connection it is on |
| `text` | HostFeatureText (MatGate#86) | `desk.text` and `desk.textState` in both directions (§2a rows 9 and 10); `text:true` in `desk.hello` and `desk.handover` when the viewer takes texts | the server answers the viewer's text `refused unsupported` and drops the host's |
| `anonymous` | HostFeatureAnonymous (DeskApi.cs:99) | server sends anonymous viewers (`desk.hello anonymous:true, limit`); host must show "ANONYME VERBINDUNG" and end after limit (`screen.ended time_limit`) | `POST /api/desk/anonymous` answers `host_too_old` (DeskAnonymous.cs:76-79); host never sees anonymous |
| `relay` | HostFeatureRelay (DeskApi.cs:100) | server may send `desk.relay {session, relay, ticket, expires}` (DeskRelayTypes.cs:44) → host opens a second WS at `<relay>/r/{session}` with the ticket and serves that session there; failure → `desk.relayFailed {session, reason}` | sessions always on the attach socket (DeskAnonymous.cs:92) |
| `permanent` | HostFeaturePermanent (DeskApi.cs:84) | `desk.offerPermanent`/`permit`/`permanentCancel` ↔ `desk.permanentReply`/`permitResult` (install agent) | viewer's offer refused `host_unsupported` (DeskPermanentAccess.cs:73) |
| `usb` | HostFeatureUsb (DeskApi.cs:112) | USB/IP of the viewer (`screen.usb.*`) | viewers only offer when `screen.desk.features.usb` is true; server would still pass `screen.usb.offer` (ScreenOps.cs:22-23) — ignore it (C# answers `screen.usb.state blocked off`, DeskGate.cs:736-745) |
| `lan` | HostFeatureLan (DeskApi.cs:125) | step 15 direct PyroWave link (`screen.lan.request/offer/state/stop/use`) | the server still forwards `screen.lan.request` (not gated on the feature, ScreenOps.cs:27, 47); a viewer gives up when nothing answers (DeskTypes.cs:361-362). Ignore it. |

A minimal host that can only be watched sends `["viewmode","viewonly"]`; QuickDesk for iOS sends `["viewmode","viewonly","handover","text"]` (`QuickDeskHost.deskFeatures`, a test in `ConnectingTests` holds it to this table). Server-side `DeskInfo.features` (screen, h264, viewmode, pcid, lan, invites...) are the *server's* list, not the host's (DeskApi.cs:76).

Registration (`POST /api/desk/quick`, DeskTypes.cs:23-34): `{name, os, version, invite?, pcKey?, link?}`. `pcKey` (43-char base64url HMAC, PcKey.cs:12) optional — omit for a random short-lived id; invalid → 400 `bad_pckey`, busy → 409 `id_in_use` (retry without key). `expiresIfIdle` = seconds the id lives without connection (C# clamps 10..3600, DeskHost.cs:599).

## 6. Size / orientation

- Nothing in the wire assumes landscape. Limits: `maxWidth` from viewer (browser: `min(3840, max(1280, longest screen side × DPR))`, AgentScreenPage.cs:1140-1146; default 2560); C# halves only when **width** > maxWidth (ScreenPlugin.cs:1066) — a portrait phone is never halved. Hard limit is only the 4 MiB message.
- Size may change mid-session: C# host drops the encoder, sends a fresh `screen.monitor` (new `width/height/videoWidth/videoHeight/monitors`) and then a key frame with the new `width/height` (ScreenPlugin.cs:1040-1145, 1355-1423). Browser: updates `remote` on screen.monitor, reconfigures the decoder on the next key frame with a different size (AgentScreenPage.cs:1424-1464, 547-558). ThixDesk: reallocates on screen.monitor (DeskScreen.cs:669-673) and on a tile with other `screenWidth/screenHeight` (DeskScreen.cs:978-984). So rotation = `screen.monitor` + IDR. Moves in flight carry `w/h`, so the host can rescale old coordinates.
- Also optionally update `screen.monitors` (list) — not required.

## 7. OS values

- Quick host OS = `QuickRequest.os`, stored cleaned (no control chars, ≤20 chars, lower-cased) with fallback `"?"` (DeskRegistry.cs:373, 1330-1339); shown in `DeskSessionEntry.os` (DeskRegistry.cs:1222). No enum, no validation. C# QuickDesk sends `windows`/`macos`/`linux` (DeskHost.cs:751).
- Server-side enums are only: `OsOf()` for installed devices (prefix win/osx/linux else raw `os`, DeskRegistry.cs:1282-1288); QuickDesk *download* systems `windows`/`macos` (Matgate/Web/EndpointMapping.Desk.cs:21-22; QuickDeskFiles) — unrelated to what a host reports; permit/device requests clean `os` to `[A-Za-z0-9]{≤16}` lowercase (DeskService.cs:465, DeskPermanentAccess.cs:315).
- Viewers: ThixDesk maps `macos`→"macOS", `windows`→"Windows", **anything else is shown as is** (ThixDesk/src/MatDesk/Pages/StartPage.cs:696; MatDesk.Core/Business/MyComputers.cs:84). No icon switch found. Matgate's web UI has no desk host list (only AgentScreenPage, which never reads os). The MatDesk web checkout here is empty (README only), so its list UI was not checked.
- => `"ios"` / `"android"` break nothing; they appear verbatim ("ios") in ThixDesk unless ThixDesk adds a mapping.

## Minimal session trace (view-only phone)

```
H→S evt hello {..., plugins:[{id:"screen",kind:"screen",title:"Bildschirm"}], deskFeatures:["viewmode","viewonly","handover","text"]}
S→H evt desk.hello {session:"S", viewer:"Max", server:"Support", inviteOwner:false, picture:"h264", quality:"auto", mode:"view", text:true}
H→S evt desk.auth {session:"S", passwordRequired:true, attemptsLeft:3}
S→H evt desk.password {session:"S", password:"Ab3xYz"}
   (ask the person)
H→S evt desk.accepted {session:"S", mode:"view"}
S→H req screen.open id=1 {session:"S", picture:"h264", maxWidth:2560, quality:"auto", resolution:"native", fitWidth:0, fitHeight:0, viewOnly:true}
H→S res screen.open id=1 {session:"S", monitor:0, width:1179, height:2556, monitors:[{index:0,name:"iPhone",width:1179,height:2556,primary:true,left:0,top:0}], input:"ok", audio:false, clipFiles:false, clipImage:false}
H→S evt screen.desk.features {session:"S", clipboard:false, files:false, audio:false, maxFileBytes:0, maxFiles:0, usb:false, lan:false, text:true}
H→S evt screen.monitor {session:"S", monitor:0, width:1179, height:2556, monitorWidth:1179, monitorHeight:2556, monitorName:"iPhone", monitorLeft:0, monitorTop:0, primary:true, monitors:[...], window:"", videoWidth:1178, videoHeight:2556, picture:"h264", modes:[], saved:"1179x2556", resolution:"native", resolutionHeld:"", selfView:false}
H→S evt screen.video {session:"S", seq:1, key:true, width:1178, height:2556}  + [SPS][PPS][IDR]
S→H evt screen.ack {session:"S", seq:1}   ... (≤3 unacked)
S→H evt desk.requestControl {session:"S"} → H→S evt desk.mode {session:"S", mode:"view", reason:"unsupported"}  (only from a server that does not know "viewonly")
S→H evt desk.text {session:"S", id:"7f3a", text:"https://…"} → H→S evt desk.textState {session:"S", id:"7f3a", state:"received"}   (the same the other way round)
end by viewer: S→H screen.close {session:"S"}, desk.bye {session:"S"}
end by phone:  H→S screen.ended {session:"S", reason:"closed"}  (viewer closes → server sends screen.close + desk.bye)
```

The session moves (iOS: allowed in the app H1, then the person shares the screen and the broadcast extension H2 connects):

```
H2→S attach with H1's token, evt hello {..., deskFeatures:[..., "handover", "text"]}   (the server closes H1's socket)
S→H2 evt desk.handover {session:"S", viewer:"Max", mode:"view", text:true, screen:{picture:"h264", maxWidth:2560, quality:"auto", ...}}
   (did the person allow S on this device? if not: H2→S evt screen.ended {session:"S", reason:"closed"}, and no picture)
H2→S evt screen.desk.features, screen.monitor, screen.video {session:"S", seq:1, key:true, ...}
```
