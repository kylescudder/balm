# Balm

A native, keyboard-driven SwiftUI client for **Jira Cloud** — built for a fast, Linear-style workflow on macOS and iOS.

Balm is **vendor-neutral**: your Jira site, projects, and credentials are all configured at runtime via Atlassian OAuth. Nothing organisation-specific is hardcoded, so any team can point it at their own Jira Cloud instance.

## Features

- Board and list views with full keyboard navigation
- Issue detail with rich ADF rendering (formatting, colours, tables, images)
- In-app image viewer for attachments
- Create, transition, assign, and edit issues
- Comments, attachments (upload + preview), labels, sprints, links
- Offline-aware, OAuth 2.0 (3LO) authentication

## Install (macOS)

Via [Homebrew](https://brew.sh):

```sh
brew tap kylescudder/tap
brew install --cask balm
```

> **A note on signing:** Balm is currently signed ad-hoc (not notarised with an Apple Developer ID). The cask strips the Gatekeeper quarantine flag on install (via a `postflight_steps` step) so the app launches normally. Once a Developer ID + notarisation pipeline is in place this won't be necessary.

To update:

```sh
brew upgrade --cask balm
```

## Build from source

Requirements: macOS 15+, Xcode 16+, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), and [Bun](https://bun.sh).

For a first checkout, run the idempotent setup script. It checks the required tools, creates local configuration files from their examples, installs the site and BFF dependencies, and generates the Xcode project:

```sh
./setup.sh
```

The equivalent manual Xcode setup is:

```sh
cp Config/Secrets.xcconfig.example Config/Secrets.xcconfig
xcodegen generate     # generates Balm.xcodeproj from project.yml
open Balm.xcodeproj    # build & run the "Balm" scheme
```

The app entry point and resources live in `Balm/`. Shared logic lives alongside them in the `BalmCore` Swift package (`Balm/BalmCore`) and can be built/tested independently:

```sh
swift build --package-path Balm/BalmCore
swift test --package-path Balm/BalmCore
```

CI runs the same tests on an iOS simulator and checks the result bundle, so a run that skips tests or silently loses them fails. To reproduce that locally:

```sh
cd Balm/BalmCore
xcodebuild test -scheme BalmCore-Package \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -resultBundlePath ../../build/BalmCore.xcresult
cd ../..
bun Scripts/e2e/verify-xcresult.ts --minimum 228 --bundle BalmAuthTests build/BalmCore.xcresult
```

The tests replace only the network (`Tests/BalmTestSupport`) and the Keychain (in-memory storage). The real `TokenStore`, `AtlassianOAuth`, `JiraClient` and view models run unchanged. The BFF's response fixtures in `Server/tests/fixtures` are decoded by the Swift auth tests too, so a change to the BFF's response shape fails on both sides.

### Auth backend (BFF)

OAuth token exchange requires a small backend (Atlassian's `/oauth/token` needs the client secret, which must never ship in the app). It lives in `Server/` and runs on [Bun](https://bun.sh):

```sh
cd Server
cp .env.example .env.local   # fill in your Atlassian OAuth app's CLIENT_ID + CLIENT_SECRET
bun install
bun run src/index.ts
```

Register your own OAuth 2.0 (3LO) app at <https://developer.atlassian.com/console/myapps/>. Native build configuration lives in the git-ignored `Config/Secrets.xcconfig`, copied from `Config/Secrets.xcconfig.example`; set its `ATLASSIAN_CLIENT_ID` and `BALM_BFF_BASE_URL`, then use the same client ID plus the client secret in `Server/.env.local`. The client secret must stay server-side and must never be added to the xcconfig or the app bundle.

## Releases

Tagged releases (`vX.Y.Z`) are built by CI (`.github/workflows/release.yml`) and published to [GitHub Releases](https://github.com/kylescudder/balm/releases) as a zipped universal (`arm64` + `x86_64`) `.app`.

## License

Licensed under the [MIT License](LICENSE).

Copyright © 2026 Kyle Scudder.

### Automatic auth deployment

Every push to `main` tests and publishes the auth backend, then deploys its
verified image to the host and checks the live revision. The marketing site also deploys on main through its own Access-protected pipeline
(see [marketing deployment](Site/README.md#deployment)). Native app releases remain separate. See [host deployment and rollback](deploy/README.md).
