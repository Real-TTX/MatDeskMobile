# Releasing QuickDesk for iOS

The account, the team key and `~/.appstoreconnect/matmobile.env` on the Mac mini are shared by all mobile repositories: their steps are in
[MatGateMobile `docs/RELEASE.md`](https://github.com/Real-TTX/MatGateMobile/blob/main/docs/RELEASE.md). Commands run in `ios/`.

## What QuickDesk has in the account (team Matthias Schmoldt, 2U22ALD472; made 21.12.2026)

- App IDs `info.schmoldt.quickdesk` (the app) and `info.schmoldt.quickdesk.broadcast` (the ReplayKit extension), both explicit, each with the
  capability App Groups and `group.info.schmoldt.quickdesk` ticked – by hand in the portal, the API key cannot assign app groups.
- The app in App Store Connect: [QuickDesk](https://appstoreconnect.apple.com/apps/6850226892/testflight), Apple ID 6850226892, bundle ID
  `info.schmoldt.quickdesk`, primary language German, SKU `quickdesk-ios`, and the internal test group "Intern" (all builds) with the account
  holder – without a group nobody sees the builds.
- For the App Store: see the last section. The pages the app links to (matthix.de/matdesk-datenschutz and /matdesk-privacy) have a section about iPhone and iPad
  (`#iphone`) since 26.12.2026.

The supporter app **MatDesk** for iOS is registered the same way: App ID `info.schmoldt.matdesk` with `group.info.schmoldt.matdesk`, App Store
Connect "MatDesk – Fernwartung" ("MatDesk" alone is taken in the store; the home screen still says MatDesk), Apple ID 6850227185, SKU `matdesk-ios`,
group "Intern". Its code does not exist yet.

## Every upload

```bash
scripts/mac.sh archive      # unsigned Release with the extension: compiles, checks the bundles – no account needed
scripts/mac.sh testflight   # the same signed and uploaded (one upload at a time on the Mac, for every app repository)
```

Both begin with `scripts/check-release.sh QUICKDESK_` (it runs on the PC, too): the hooks of the tests stay inside `#if DEBUG`, and every API with a required reason is named in
the `PrivacyInfo.xcprivacy` of its bundle. Before them: `package`, `test` and a look at the pictures of `screenshots` (CLAUDE.md).

The build number is the UTC time (`20261221.930`); App Store Connect needs 5–15 minutes before the build shows in TestFlight.

## The App Store

Version 1.0 is in the App Store since 28.12.2026. Every further version is a **draft** first; submitting is a step of its own, on the word of the owner.

| | |
|---|---|
| `store/texts.mjs` | name, subtitle, promotional text, keywords, description, the headings of the pictures, the categories and the notes for App Review – German (primary, "Sie") and English (UK). `node store/texts.mjs` checks Apple's limits and prints them. A change is made here first |
| `ios/scripts/store-shots.sh` | `build`, then `shoot de` and `shoot en`: the raw pictures, `UITests/StoreScreenshotTests` on simulators of their own, with the made-up states of `AppModel.demo` (no server) |
| `store/render.mjs` | puts the headings above the raw pictures from `ios/build/store` (Playwright's headless shell) |
| `store/shots/<language>/` | the pictures as they are uploaded: `iphone63-*` (1206 × 2622) and `ipad13-*` (2752 × 2064); Apple fits them to the other devices |
| `Development/Tools/DemoServers` | the demo server `demo-quickdesk.schmoldt.it`, its account for the reviewers and `asc-draft.sh quickdesk texts,review,pictures` (enters the draft) |

- The reviewers play both sides: QuickDesk on the device, the supporter in a browser on a computer. The steps are in `common.reviewNotes`; they were walked through with the
  app's own host (`LiveTests.testTextsGoBothWaysWithARealSupporter`) on 26.12.2026. The broadcast itself needs a device: ReplayKit does not run in the simulator.
- Privacy policy and support: pages of the maker, each language its own (`urls` in `store/texts.mjs`): `https://matthix.de/matdesk-datenschutz#iphone` and `https://matthix.de/matdesk#iphone`, in English `https://matthix.de/matdesk-privacy#iphone` and
  `https://matthix.de/matdesk-en#iphone`.
- Still to be answered by the owner before a submission: the age rating, App Privacy, the content rights, price and countries; the trader status of the EU (DSA) holds for the
  whole account. And the build of the version has to be chosen.
- A new version: `MARKETING_VERSION` and `common.version` in `store/texts.mjs` get the new number (Apple wants both to be the same, and takes no further build of a version that is in the
  store), `whatsNew` says what changed. Upload the build, then `asc-draft.sh quickdesk version,texts,build` (makes the version; Apple takes over the pictures, the notes and the account of the
  one before) and `asc-release.sh quickdesk submit`.
