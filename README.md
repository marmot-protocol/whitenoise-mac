# White Noise for macOS

A native macOS client for **Marmot Protocol** — MLS-based end-to-end encrypted
group messaging over Nostr. White Noise is a SwiftUI app that wraps the
[mdk](https://github.com/marmot-protocol/mdk) Rust core (the MLS/CGKA
engine) through the `MarmotKit` framework, giving you sovereign, private
communications in a single-window Mac experience.

> Bundle identifier: `dev.ipf.whitenoise.mac` · Display name: **White Noise**

## Status

Early-stage client. The UI surface (chat list, conversations, composer,
settings) is functional, organized into `Session/` (`AccountScope`),
`Features/` view models, and the legacy `WorkspaceState` shell; the
cryptographic and protocol heavy lifting lives in the Rust core surfaced via
`MarmotKit`.

## Requirements

- **macOS 15.6+** (deployment target; the app is sandboxed and arm64-only)
- **Xcode** with the Swift 6 toolchain (project compiles in Swift 5 language
  mode against the Swift 6 tools)
- Apple Silicon Mac — the published `MarmotKit` XCFramework ships
  `aarch64-apple-darwin` only; there is no Intel or universal build upstream
- Network access on the first build, to fetch the pinned `MarmotKit`
  XCFramework. **No mdk checkout is needed** — see
  [Updating MarmotKit bindings](#updating-marmotkit-bindings).

## Repository structure

```text
.
├── AGENTS.md                  Rules and notes for agents (and a good read for people)
├── CONTRIBUTING.md            Branches, pull requests, checks: how work lands
├── Config/                    Build settings & secrets (xcconfig + Info.plist)
│   ├── AppBuild.xcconfig       Shared build settings (production flavor, Release)
│   ├── Development.xcconfig    Development flavor overrides (Debug)
│   ├── Staging.xcconfig        Staging flavor overrides (Debug-Staging / Release-Staging)
│   ├── AppSecrets.xcconfig.example  Template for local-only secrets (gitignored copy)
│   └── Info.plist              App bundle metadata + telemetry keys
├── docs/                      Release flow, MarmotKit migration notes, UI patterns
├── justfile                   Every build, run, test and check command (`just --list`)
├── scripts/
│   ├── sync-rc.sh              develop: pins the latest verified MarmotKit RC
│   ├── promote-stable.sh       master: swaps the RC for its promoted Stable release
│   ├── sync-bindings.sh        Pins any published mdk release (both of the above use it)
│   └── ci/                     The checks CI runs (lint, locales, sanity, channel, coverage)
├── Vendored/
│   └── MarmotKit/              SwiftPM package wrapping the Rust core
│       ├── Package.swift        Pins the remote XCFramework by URL + checksum
│       ├── Sources/MarmotKit/   Generated UniFFI Swift bindings (tracked)
│       └── MARMOT_VERSION        Provenance of the pinned release (tracked)
├── whitenoise-mac/            App target source
│   ├── whitenoise_macApp.swift  @main entry; single `Window` scene
│   ├── ContentView.swift        Root view
│   ├── Session/                 Per-launch and per-account lifetime (AccountScope, SessionState)
│   ├── Features/                Self-contained feature slices & view models
│   ├── Core/                    App services & the bridge to MarmotKit
│   ├── DebugSupport/            DEBUG-only fake runtime & UI fixtures
│   ├── Models/                  Domain models (ChatModels.swift, MessageItem.swift, …)
│   ├── Views/                   SwiftUI views (MessengerShellView.swift, …)
│   ├── Assets.xcassets          Colors, accent color, image assets
│   ├── AppIcon.icon             App icon source
│   ├── Localizable.xcstrings     String catalog (localization)
│   └── whitenoise-mac.entitlements  App sandbox + network client entitlements
├── whitenoise-macTests/       Unit tests
├── whitenoise-macUITests/     UI performance & functional tests
└── whitenoise-mac.xcodeproj/  Xcode project
```

### Core layer (`whitenoise-mac/Core/`)

| File | Responsibility |
| --- | --- |
| `MarmotClient.swift` | Bridge protocol/runtime into the Rust core; `nonisolated` so FFI calls run off the main thread. |
| `WorkspaceState.swift` | Legacy shell observable state (selection, drafts, sheet flags); frozen for new feature state (see `AGENTS.md`). |
| `MarmotMapping.swift` | Maps Rust/FFI value types into app value types (`struct` projections, not view models). |
| `RemoteImageLoader.swift` | Off-main remote image loading + downsampling + caching (an `AsyncImage` replacement). |
| `AppLanguage.swift` / `L10n.swift` | In-app language selection and localized string lookup. |
| `NativeAppearanceController.swift` | Light/dark appearance control. |
| `TelemetryBuildConfig.swift` | OTLP telemetry + audit-log build configuration (tokens injected at build time). |
| `ConversationTranscriptExport.swift` | Chronological JSON export of inner Marmot/Nostr events for debugging. |

## Building and running

1. **Clone the repo** and open it in Xcode:

   ```sh
   git clone https://github.com/marmot-protocol/whitenoise-mac.git
   cd whitenoise-mac
   open whitenoise-mac.xcodeproj
   ```

   `MarmotKit` resolves through the local SwiftPM package in
   `Vendored/MarmotKit`, whose binary target points at a pinned, checksummed
   XCFramework on the mdk releases page. SwiftPM downloads it on the first
   build and caches it, so a fresh clone builds with no mdk checkout at all.

2. **(Optional) configure local secrets.** Telemetry/audit-log tokens and the
   GIPHY API key (`GIPHY_API_KEY_WN_MAC`, which turns on GIF search) are
   build-time secrets. Copy the example and fill in values if you have them —
   the real file is gitignored and the app builds fine without it:

   ```sh
   cp Config/AppSecrets.xcconfig.example Config/AppSecrets.xcconfig
   # edit Config/AppSecrets.xcconfig
   ```

3. **Select the `whitenoise-mac (Production)` scheme** and build/run (⌘R) on a "My Mac"
   destination. Running it builds Debug, the `White Noise Dev` app; Product → Archive builds
   production. Archive `whitenoise-mac (Staging)` for a staging build.

### Production, development and staging

The Mac app builds in three flavors that install side by side:

| | Production | Development | Staging |
| --- | --- | --- | --- |
| Scheme | `whitenoise-mac (Production)` (Archive) | `whitenoise-mac (Production)` (Run, Test) | `whitenoise-mac (Staging)` |
| Configurations | `Release` | `Debug` | `Debug-Staging`, `Release-Staging` |
| App | `White Noise.app` | `White Noise Dev.app` (shown as "WN Dev", purple icon) | `White Noise Staging.app` (shown as "WN Staging", blue icon) |
| Bundle ID | `dev.ipf.whitenoise.mac` | `dev.ipf.whitenoise.mac.dev` | `dev.ipf.whitenoise.mac.staging` |
| Application Support | `White Noise/` | `White Noise Dev/` | `White Noise Staging/` |
| Keychain services | `com.marmot.whitenoise`, `dev.ipf.whitenoise.media-cache` | the same with a `.dev` suffix | the same with a `.staging` suffix |
| URL scheme | `marmot` | `marmot-dev` | `marmot-staging` |
| Moderation reports | production key | staging key | staging key |

Development and staging share no data with production, so they can be deleted
and rebuilt from scratch to test flows (onboarding, sign-in, migrations) without
touching your real account. A Debug build never reads or writes an installed
White Noise; debugging against real data needs a Release build. From the
command line:

```sh
just run             # build Debug and launch White Noise Dev
just reset-dev       # wipe every byte of development data
just run-staging     # build Debug-Staging and launch White Noise Staging
just reset-staging   # wipe every byte of staging data; production is untouched
```

Unit tests run against the development flavor, and the test host never opens
a Marmot root or connects to a relay of its own.

> The app uses a single `Window` scene (not `WindowGroup`) intentionally —
> app-wide shell state lives in one shared `WorkspaceState`, so multi-window is
> disabled by design (no ⌘N).

## How work lands

Day-to-day work happens on **`develop`**, and **`master`** is what ships to the App Store:

| Branch | MarmotKit pin | Builds | Pull requests from |
| --- | --- | --- | --- |
| `develop` | the latest Release Candidate, bumped daily | `White Noise Dev`, `White Noise Staging` | feature branches, the daily RC bump |
| `master` | Stable only (CI enforces it) | production | release branches cut from a staging tag |

Branch from `develop`, open your pull request into `develop`, and run `just precommit`
first. [CONTRIBUTING.md](CONTRIBUTING.md) has the details, and
[docs/release-flow.md](docs/release-flow.md) covers staging builds and production releases.

## Updating MarmotKit bindings

You rarely do this by hand. On `develop`, the **MarmotKit RC bump** workflow opens a pull
request each day mdk publishes a new Release Candidate. To do the same locally, or to promote
a release:

```sh
just sync-rc          # develop: pin the latest verified RC (no-op when already pinned)
just promote-stable   # release branch: swap the RC for the Stable release mdk promoted from it
```

`sync-rc` reads mdk's `rc-meta:rc/latest.json`, refuses anything that fails its contract, checks
every asset against the SHA-256 listed there, and prints the RC's impact. A `minor` RC can
change the bindings, so read mdk's
[integration notes](https://github.com/marmot-protocol/mdk/blob/rc-meta/rc/integration-notes.md)
and fix the call sites in the bump pull request. RCs are deleted upstream after 30 days, so
only `develop` pins them.

Nothing is built locally and nothing binary is committed. `Vendored/MarmotKit`
pins one immutable, published mdk release: `Package.swift` carries the release
id, tag, and SwiftPM checksum of the macOS XCFramework, and the generated
UniFFI Swift bindings are tracked alongside it. To move to another release:

```sh
just sync-bindings 0.19.0                                    # a Stable release
just sync-bindings 0.20.0-rc.4                               # a Release Candidate
just sync-bindings 235c8ade2920414679e59d7a5f1a0e78651756a4  # a master snapshot
```

The script downloads the macOS XCFramework, the shared generated Swift source,
and the release manifest, then refuses to install anything unless two checks
pass: `swift package compute-checksum` matches the published
`.swiftpm-checksum`, and the Swift source matches its `sha256` in
`checksums.txt`. Given a full SHA rather than a version, it additionally
requires the manifest's `source_sha` to equal the SHA you asked for — a tagged
version carries no SHA to compare against, so that check only applies to the
snapshot form. It then rewrites the pin in `Package.swift` and stamps
`MARMOT_VERSION` and `MarmotKitVersion.swift` from the manifest, including the release's
channel (`stable`, `rc`, `nightly` or `snapshot`).

Requires only `curl` and Xcode command-line tools — no Rust toolchain, no mdk
checkout. `scripts/ci/macos-sanity-checks.sh` verifies that the pin in
`Package.swift` and the provenance in `MARMOT_VERSION` still agree, and that
the vendored `MarmotKit.swift` still hashes to the `swift-vendored-sha256`
stamped next to it, so hand-editing either the pin or the generated source
fails CI. `scripts/ci/check-marmotkit-channel.sh` fails a pull request into `master` that
pins anything but a Stable release.

The generated `MarmotKit.swift` is platform-independent: it is the same source
`whitenoise-ios` vendors from the same release, save for the trailing
whitespace the install step strips.

## Testing

Run the tests from Xcode (⌘U) or from the command line:

```sh
just checks      # lint, localizations, project sanity and MarmotKit channel; what develop PR CI runs
just test-only   # targeted unit test suite(s) for fast iteration (e.g. just test-only TimelineTests)
just test        # the full unit test suite (PR test plan)
just precommit   # full local verification gate (checks, test, build-release, analyze)
```

- `whitenoise-macTests/` — the unit-test target, in the `PR` test plan.
- `just test` and `just run` sign with your own Apple Development identity when your keychain
  has one, so macOS keeps the permissions it granted `White Noise Dev` across rebuilds; set
  `WN_UNSIGNED=1` to build unsigned. `AGENTS.md` explains running a single test.

When validating the running app, keep exactly one `White Noise Dev` instance
alive (see `AGENTS.md`): do not use `open -n`; quit/terminate the existing
process before relaunching. Never quit an installed `White Noise`: it is the
real app.

## Security & privacy

White Noise runs in the macOS **App Sandbox** with a minimal entitlement set:
network client access (for Nostr relays) and read/write access to user-selected
files. End-to-end encryption, group state, and key management are handled by
the Marmot/MLS core in `MarmotKit` rather than in app code.

## License

This project is licensed under the GNU Affero General Public License v3.0
(AGPL-3.0). See [LICENSE](LICENSE) for the full text.
