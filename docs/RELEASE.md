# Releasing QuickDesk for iOS

The account, the team key and `~/.appstoreconnect/matmobile.env` on the Mac mini are shared by all mobile repositories: their steps are in
[MatGateMobile `docs/RELEASE.md`](https://github.com/Real-TTX/MatGateMobile/blob/main/docs/RELEASE.md). Commands run in `ios/`.

## What QuickDesk has in the account (team Matthias Schmoldt, 2U22ALD472; made 21.12.2026)

- App IDs `info.schmoldt.quickdesk` (the app) and `info.schmoldt.quickdesk.broadcast` (the ReplayKit extension), both explicit, each with the
  capability App Groups and `group.info.schmoldt.quickdesk` ticked – by hand in the portal, the API key cannot assign app groups.
- The app in App Store Connect: [QuickDesk](https://appstoreconnect.apple.com/apps/6850226892/testflight), Apple ID 6850226892, bundle ID
  `info.schmoldt.quickdesk`, primary language German, SKU `quickdesk-ios`, and the internal test group "Intern" (all builds) with the account
  holder – without a group nobody sees the builds.
- Later, for the App Store: a note for App Review that QuickDesk only lets a supporter WATCH (ReplayKit, started by the person, a question before every
  session, a red bar while it runs) and a test server with an ID they can try. The pages the app links to (matthix.de/matdesk-datenschutz and /matdesk-privacy) speak
  only of Windows and macOS so far: they need a section for iPhone and iPad first.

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
