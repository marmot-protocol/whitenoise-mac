# Agent Notes

Notes for automated agents working in this repo. Keep this file current when the
build/test workflow, the branch and release flow, or the MarmotKit boundary changes. People
should start with [CONTRIBUTING.md](CONTRIBUTING.md); everything below applies to them too.

## Branches, pull requests and releases

- **Work branches from `develop`, and pull requests target `develop`.** `master` is production:
  it changes only through a `release/YYYY.MM.DD` pull request (branched from a soaked `develop`
  commit/tag with the Stable MarmotKit pin, CalVer version/build bump, and release notes update)
  merged via a **regular merge commit**, or a production hotfix. Never open a feature pull
  request into `master`, and never merge `develop` into it wholesale.
- **Never commit version bumps, build-code bumps, or release changelogs on `develop`.** Staging
  builds stamp `CURRENT_PROJECT_VERSION` at build time only. Retire `testflight/*` tags; use
  `staging/YYYY.MM.DD` bookmark tags on `develop` and annotated `vYYYY.MM.DD` (or
  `vYYYY.MM.DD-build.<N>`) tags on `master`.
- **MarmotKit channel follows the branch.** `develop` pins the daily Release Candidate
  (`just sync-rc`); `master` pins Stable only (`just promote-stable`), and the CI step
  "MarmotKit release channel" (`scripts/ci/check-marmotkit-channel.sh`) fails a pull request
  into `master` that pins anything else. Do not move the pin as a side effect of other work;
  never hand-edit `Vendored/MarmotKit`, rerun the script instead.
- **Production release is build-once, soak, promote-without-rebuild.** Merging `release/YYYY.MM.DD`
  into `master` triggers `.github/workflows/mac-production-release.yml` (gated by the
  `apple-production-signing` environment) to upload `whitenoise-mac (Production)` to Production
  TestFlight for internal soak. Once soak passes, run `just tag-release` on `origin/master`
  and push the annotated `v*` tag to trigger `.github/workflows/mac-appstore-publish.yml`,
  which promotes that exact already-uploaded TestFlight build in App Store Connect (no rebuild)
  and creates the GitHub Release, then merge `master` back into `develop` (keeping `develop`'s
  RC pin).
- **The daily bump PR** (`automation/marmotkit-rc`, from the "MarmotKit RC bump" workflow) is
  the place to fix call sites a `minor` RC breaks: read `rc/integration-notes.md` and the PR's
  list of breaking UniFFI changes, push fixes to that branch. The workflow stops replacing the
  branch once it holds commits by anyone else.
- **Local-first verification and CI split.** GitHub Actions macOS runner capacity is limited, so
  `mac-ci.yml` (credential-free) runs two lanes behind the single required `"PR Checks"` status:
  - **PRs targeting `develop`**: lightweight `Static checks` only (`just checks`: lint,
    localizations, MarmotKit channel, project sanity) on 1 macOS runner (~1–2 min, 5 min cap).
    **PR CI on `develop` does not run unit tests or Release builds**
    (except the automated `automation/marmotkit-rc` bump PR, which runs `Full CI`).
  - **Post-merge `develop`/`master` pushes, PRs targeting `master`, `automation/marmotkit-rc`
    bump PRs, daily schedule, and manual dispatch**: single-lane `Full CI` on 1 macOS runner
    (serial: static checks → unit tests → Release build). `develop` and `master` each take one
    runner at a time: a run that has started finishes, and of the pushes that arrive meanwhile only
    the newest gets the next run. The daily run and PRs targeting `master` also build the Direct
    target (`just build-direct`), the one the notarized DMG ships from.
- **Verification workflow (mandatory for agents and developers):**
  1. **While iterating — targeted + dependent tests:** Run `just checks` and use
     `just test-only <Suite...>` to run the test suites for the files you changed *plus* the
     dependent suites that cover your change's blast radius (see the blast-radius table in
     [Building and testing](#building-and-testing)).
  2. **Pre-PR verification gate:** After reviews / merge verdicts are in and right before opening
     (or merging) a PR, run the full local gate `just precommit` (`just checks`, full `just test`,
     `just build-release`) and report anything that failed rather than calling it done. Because
     `develop` PR CI is static-only, local `just precommit` is the real pre-merge gate. If you
     touched `Core/SoftwareUpdater.swift` or the Direct target's settings, run `just build-direct`
     too.
- The whole flow, GitHub Environments, secrets, and hotfixes:
  [docs/release-flow.md](docs/release-flow.md).

## macOS design skills

- For Mac UI, UX, interaction, copy, or component work, read
  [.agents/skills/wn-mac-design/SKILL.md](.agents/skills/wn-mac-design/SKILL.md).
  Use the [macOS UI patterns guide](docs/macos-ui-patterns.md) for concrete HIG/API
  choices, component grouping, interaction, and motion. Keep White Noise's iOS
  monochrome identity, feature organization, and terminology, with the guide's
  explicit native Mac adaptations for windows, panes, and desktop input. Colour
  themes and accent pickers are deferred; light/dark appearance is a separate preference.
- For a requested Mac design review, also read
  [.agents/skills/wn-mac-design-review/SKILL.md](.agents/skills/wn-mac-design-review/SKILL.md).
  This is a focused design review, not the iOS multi-reviewer workflow.
- Skills and issue acceptance criteria do not authorize builds, app operation,
  accessibility QA, commits, pushes, or GitHub publication. Follow the current
  user's permissions; default to source review and lightweight checks.

## Running the app

- When validating the macOS app, keep exactly one `White Noise Dev` instance running (the Debug
  build; an installed `White Noise` and the `White Noise Staging` app are separate processes and
  may run alongside it). Do not use `open -n`; before relaunching, quit or terminate the existing
  `White Noise Dev` process, then launch a single replacement through Xcode or `just run`.
  Never quit or relaunch an installed `White Noise`: it is the user's real app.

## Build flavors

The app builds as **production** (scheme `whitenoise-mac (Production)`, configuration `Release`,
`dev.ipf.whitenoise.mac`), **direct** (scheme `whitenoise-mac (Direct)`, target
`whitenoise-mac-direct`, configuration `Release`, `dev.ipf.whitenoise.mac` with Sparkle 2 for
notarized DMG distribution — Debug uses `development` flavor so it never touches a real install),
**development** (scheme `whitenoise-mac (Production)`, configuration `Debug`,
`dev.ipf.whitenoise.mac.dev`, product `White Noise Dev`) or **staging** (scheme
`whitenoise-mac (Staging)`, configurations `Debug-Staging`/`Release-Staging`,
`dev.ipf.whitenoise.mac.staging`, product `White Noise Staging`). Flavor values live in
`Config/AppBuild.xcconfig` (production defaults), `Config/Direct.xcconfig`, `Config/Direct-Dev.xcconfig`,
`Config/Development.xcconfig` and `Config/Staging.xcconfig`; the app reads its flavor from the
`WhiteNoiseBuildFlavor` Info.plist key through `Core/AppFlavor.swift`.

- Production's bundle id, product name, Application Support directory (`White Noise`), keychain
  services and URL scheme (`marmot`) are what existing installs use. Never change them.
- A new on-disk root or keychain service must be named through `AppFlavor`, not a literal: an
  unsigned build (`just run`) is unsandboxed and the login keychain is shared by service name, so
  the bundle id alone does not keep staging or development off production's data.
- Debug is never production, so a Debug build (Xcode, `just run`, the unit-test host, a
  `-uiFixture` launch) cannot read or write a real install. Debugging against real data needs a
  Release build.
- Unit tests run against the development flavor (`AppFlavorTests` asserts the host is
  development). The test host never bootstraps its own workspace (`AppLaunchConfiguration
  .isUnitTestHost`): it opens no Marmot root and connects to no relay, and every test builds its
  own workspace on a fake runtime (the one exception is `RealCoreStartupTests`, which intentionally
  boots a real `MarmotClient` in an isolated temp root with `.invalid.test` endpoints under the
  development flavor to guard real-core startup).
- `just run`, `just run-staging` and `just test` sign with the developer's own Apple Development
  identity when the keychain has one (`LOCAL_SIGNING` in the `justfile`), with no entitlements,
  sandbox or hardened runtime, so the build behaves as unsigned but macOS keeps what it granted
  `White Noise Dev` (Removable Volumes for a checkout on an external disk, notifications) across
  rebuilds; an ad-hoc build forgets every grant on the next rebuild, and an unattended run stalls on
  the prompt. `WN_UNSIGNED=1`, or no identity (CI), builds unsigned as before. Over SSH, unlock the
  login keychain first (`security unlock-keychain ~/Library/Keychains/login.keychain-db`), or
  `codesign` fails. Prefer `just test` to a hand-written `xcodebuild … CODE_SIGNING_ALLOWED=NO`
  locally, for the same reason.
- `just run` / `just reset-dev` build and wipe the development app, `just run-staging` /
  `just reset-staging` the staging app; `just sanity` asserts all three flavors' identities.
- Build, run and test as the development flavor by default (`just run`, the main scheme's Debug,
  `just test`): it is the one flavor whose data belongs to no tester or user, so it is safe on any
  Mac whatever else is installed. Use staging only for a reason — a second instance beside
  `White Noise Dev` (two devices of one account, for linking), or checking a staging build — and
  never run production to develop or test.

## Building and testing

Use the `just` recipes for local builds and tests (`justfile` mirrors `.github/workflows/mac-ci.yml`):

```sh
# Fast static checks (what develop PR CI runs: lint, locales, sanity, channel-check)
just checks

# Targeted unit test suite(s) or function(s) during iteration (fails loudly if 0 tests match)
just test-only TimelineTests TranscriptTableViewTests
just test-only 'TimelineTests/someTestName()'

# Faster multi-suite iteration: build once, then retest without rebuilding (~4s vs ~35s)
just build-tests
just test-retest TimelineTests TranscriptTableViewTests

# Direct Swift Testing runner (~1s per non-GUI suite; works even over headless SSH without testmanagerd)
just test-fast ChatListTests
just test-fast --build AccountTests

# Full unit test suite (PR test plan, arm64)
just test

# Full local pre-PR verification gate (checks, test, build-release)
just precommit
```

Do not block a shell tool call in `gh run watch`, `gh pr checks --watch`, or `while ... sleep`
polling loops to wait on CI or background jobs — use asynchronous PR watching (`watch_pull_request`)
or check status on demand instead.

`just test` and `just test-only` sign with `LOCAL_SIGNING` (your local Apple Development identity
when present, with `ENABLE_APP_SANDBOX=NO` and no entitlements) so macOS preserves Removable
Volumes TCC grants across rebuilds and avoids Seatbelt sandbox errors when tests touch the repo
or temp roots. **Never use `CODE_SIGNING_ALLOWED=NO` for local unit-test runs** — unsigned/ad-hoc
or sandboxed local test runs drop TCC grants on every rebuild and hit Seatbelt errors. Reserve
`CODE_SIGNING_ALLOWED=NO` for headless CI runners and Release smoke builds (`just build-release`,
`just build-direct`).

Local `just` build/test recipes also pass `BUILD_CACHE_ARGS` (automatically skipped on CI):
Xcode compilation caching (`COMPILATION_CACHE_ENABLE_CACHING=YES`) plus a shared SwiftPM
`SourcePackages` cache (`~/Library/Caches/whitenoise-mac/SourcePackages`) so fresh git worktrees
reuse the downloaded MarmotKit/Sparkle artifacts and rebuilds hit Xcode's CAS cache. Opt out
with `WN_COMPILATION_CACHE=0` or `WN_SOURCE_PACKAGES_DIR=""`.

Each test gets two minutes (`defaultTestExecutionTimeAllowance` in `TestPlans/PR.xctestplan`); the
slowest takes about 25 seconds on CI. One that waits forever is then named and stopped, instead of
holding the run for Xcode's default of ten.

For headless/CI or direct `xcodebuild` invocations (Apple Silicon / `arch=arm64`):

```sh
# Build the app (unsigned / CI smoke)
xcodebuild -scheme "whitenoise-mac (Production)" -configuration Debug build CODE_SIGNING_ALLOWED=NO

# Build the unit-test target without running (catches test-only breakage)
xcodebuild -scheme "whitenoise-mac (Production)" -configuration Debug build-for-testing CODE_SIGNING_ALLOWED=NO

# Run UI performance tests (requires macOS UI automation permissions)
xcodebuild test -scheme "whitenoise-mac (Production)" -configuration Debug -testPlan UIPerformance \
  -destination 'platform=macOS,arch=arm64'
```

### Xcode 26 (CI) vs newer local Xcode

GitHub Actions `Full CI` runs on `macos-26` (Xcode 26 / Swift 6.2) with
`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, while local machines may run newer Xcode releases
(e.g. Xcode 27.2) whose compiler is more permissive in three places. Because `develop` PR CI runs
static checks only, these compile locally and fail post-merge `Full CI` unless avoided up front:

1. **Mark extensions and nested types on `nonisolated` types explicitly `nonisolated`.** Under
   Swift 6.2 with default `MainActor` isolation, an unannotated `extension` of a `nonisolated` type
   (such as `FakeMarmotRuntime+*.swift`) — and any nested/helper `struct`, `Codable` type, or FFI
   subclass inside it — defaults to `@MainActor`. Annotate both the `extension` and its nested
   helper types `nonisolated`.
2. **Do not rely on synthesized memberwise `init` with a plain `private var` property on a
   `struct`.** Even when the `private var` has a default value, Swift 6.2 synthesizes the
   memberwise initializer as `private`, blocking same-file callers (such as a parent view in the
   same file). Use `fileprivate var` or write an explicit `init` instead.
3. **Do not make a view's longest expression longer.** Xcode 26 stops with "unable to type-check this
   expression in reasonable time" where Xcode 27 compiles without a word: one more `.onChange` on
   `MessengerShellView.body` was enough. Put the modifier on the smaller view it is about, and compute
   a key or a condition before the expression instead of in it.

Unit tests live in `whitenoise-macTests/`, split by domain across `TimelineTests`,
`ChatListTests`, `GroupsTests`, `MediaTests`, `SettingsTests`, `AccountTests` and
smaller focused suites, with shared fakes and helpers in
`whitenoise-macTests/Support/`.

Expand from your direct unit tests to dependent suites based on change blast radius:

| Changed area | Direct & dependent suites to run during iteration |
| --- | --- |
| `Core/` (workspace, runtime, stores, migrations, notifications) | Direct `*Tests` for the edited type + `AccountTests`, `ChatListTests`, `TimelineTests`, `StorageRootIsolationTests`, `RealCoreStartupTests`, `AppLanguageTests` |
| `Features/Conversation/`, `Views/Conversation/`, `Views/Composer/` (transcript, composer, reactions, polls, search) | `TimelineTests`, `TranscriptTableViewTests`, `ConversationActionsAndRichMediaTests`, `ConversationObservationIsolationTests`, `ConversationSearchTests`, `MessageReactionsTests`, `PollTests` |
| `Features/ChatList/` & `Features/NewChat/` | `ChatListTests`, `ChatListSearchTests`, `ChatListSelectionTests`, `ChatListWidthTests`, `SplitDividerLockTests`, `DirectChatChooserTests`, `MemberResolutionReportTests` |
| `Features/AddToGroup/`, `GroupChangeAdvisory/`, `GroupDisband/`, `GroupInfoEdit/`, `GroupImage/`, `GroupsInCommon/` | `GroupsTests`, `GroupChangeAdvisoryFlowTests`, `GroupDisbandTests`, `GroupInfoEditTests`, `GroupDetailsPermissionsTests`, `ChatListTests` |
| `Features/Attachments/`, `Stickers/`, `CustomEmoji/`, `EmojiSets/`, `WebImageSearch/`, media caches | `MediaTests`, `LargeAttachmentTests`, `AttachmentHandoffTests`, `OutgoingMediaAttachmentPolicyTests`, `StickerTests`, `CustomEmojiTests`, `TimelineTests` |
| `Features/Settings/`, `Features/Devices/` | `SettingsTests`, `SettingsAppPagesTests`, `SettingsDevicesStorageRelaysViewTests`, `SettingsProfileTests`, `DeviceLinkingTests`, `ManageStorageViewModelTests`, `RelayConfigurationTests`, `AccountTests` |
| `Features/Onboarding/`, `Session/`, account/profile | `OnboardingTests`, `OnboardingCoordinatorTests`, `AccountTests`, `AccountScopeTests`, `ProfileKeysViewModelTests`, `SignOutSheetExitTests` |
| `Features/Safety/` | `ModerationReportTests`, `BlockedLeaveTests`, `AccountRecoveryStatusTests`, `RefusedIntentNoticesTests`, `GroupsTests`, `TimelineTests` |
| `Features/Agents/`, `Features/Dictation/`, `Features/Forwarding/` | `AgentItemTests`, `DictationControllerTests`, `ForwardingTests`, `TimelineTests` |
| Shared `Views/`, `Models/`, `Localizable.xcstrings`, `Config/` | Affected feature suites + `just checks` (`just locales`, `just sanity`) |

Before opening or merging a PR (after reviews / merge verdicts), always run the full local gate
`just precommit` (`just checks`, full `just test`, `just build-release`). The remaining serialized
tests share global state, and order-dependent or cross-domain breakage only shows up in a full pass.

If you invoke `xcodebuild test-without-building` directly with `-only-testing:`, three details
decide whether the filter matches anything, and only one of them is loud when it is wrong:

- The **target** is hyphenated — `whitenoise-macTests`. The underscored spelling
  fails the build outright.
- The **suite** is the Swift type — `TimelineTests`, or `whitenoise_macTests`
  (underscored) for what remains of the original serialized suite. A wrong suite
  name exits **0** with `Executed 0 tests`, which looks exactly like a pass.
- The function name **keeps its trailing `()`**, quoted so the shell does not
  glob it. Without the parentheses the filter selects nothing, silently.

Pass `-testPlan PR` explicitly for predictable unit-test selection (`PR` is the
`whitenoise-mac (Production)` scheme's default test plan, separate from `UIPerformance`).
Never trust the exit code of a raw filtered run — grep the log for `Executed [0-9]* test`
(or use `just test-only`, which enforces this automatically).

UI performance tests live in `whitenoise-macUITests/`, are isolated in the
`UIPerformance` test plan, and launch the app with the DEBUG-only
`-uiFixture heavy-chat` argument for deterministic chat/search/media data. The fixture
(`Core/UIFixtureWorkspace.swift`) runs the app's real bootstrap, account scope and
conversation window over `FakeMarmotRuntime`, so it opens on the heavy chat's transcript. The
transcript is an `NSTableView`: find it as `app.tables["conversation.transcript"]`.
The same plan (it takes the whole UI-test target) also runs the one functional UI test,
`ReadMoreUITests`, which opens the fixture's newest message with Read more; it finds controls
by accessibility identifier (`message.readMore`) and launches with `-AppleLanguages (en)`, so the
dev app's persisted language does not break it.

## Test isolation on disk

Tests write real files, so every on-disk root a test double hands out is isolated
per test and per process by default — see `whitenoise-macTests/Support/TestStorageRoot.swift`.

- `FakeMarmotRuntime(accounts:)` reports a `storageRootPath` unique to the running
  test. `WorkspaceState` builds a `HiddenMessageFileStore`, `PinnedChatFileStore`,
  `ContactNicknameFileStore` and `DirectPeerMemoryFileStore` under it for every store
  the test did not inject, so a test that forgets to inject one now reads an empty
  directory instead of another test's records. Two doubles built during the *same*
  test still share a root, which is what a relaunch test needs. Pass
  `storageRoot: .explicit(path)` only to share a directory on purpose.
- `MessageMediaDiskCache.shared` — the default for `WorkspaceState`'s `mediaDiskCache`
  parameter, which almost no test overrides — resolves to a per-process temporary
  directory and a fixed in-memory key under a test run, never to the user's real
  Application Support directory or Keychain. A test that asserts on cache contents
  should still build its own with `MessageMediaDiskCache.makeIsolated()`.
- `AppPreferencesStore.makeDefaultForCurrentProcess()` — the default for `WorkspaceState`'s and
  `AccountScope`'s `preferences` parameter — returns an in-memory `EphemeralUserDefaults`-backed
  store under a test run (and for `-uiFixture` launches and previews), never touching
  `UserDefaults.standard` or creating `.plist` files in `~/Library/Preferences`. Pass an explicit
  `AppPreferencesStore(defaults: EphemeralUserDefaults())` to share preferences across a relaunch
  test.
- The plaintext scratch (`MediaPlaybackTempStore`, `OutgoingMediaMetadataTempStore`,
  `PickedMediaFile`, `MediaUploadSourceFiles`) likewise resolves to a per-process temporary root
  under a test run (`MediaProtectedTempDirectory.applicationSupport`), and `MediaScratch.purge()` —
  which every `bootstrap()` calls — does nothing there, since parallel suites are using it. Test a
  purge with directories of its own.
- `RealCoreStartupTests` is the one integration test that boots a real `MarmotClient` rather than
  `FakeMarmotRuntime`. It asserts `AppFlavor.current == .development` before constructing
  `MarmotClient`, resolves an isolated per-test temporary storage root
  (`MarmotStorageRoot.resolve(baseURL:)`), injects reserved `.invalid.test` relay and telemetry
  endpoints (`relay.invalid.test`, `otlp.invalid.test`, `audit.invalid.test`) with `nil` tokens so
  tests never contact real relays or telemetry hosts, and calls `shutdownAndClose()` during cleanup.
- Do not reintroduce a fixed shared path. Isolation that has to be remembered is
  isolation that gets forgotten; `StorageRootIsolationTests` guards these properties.

## No test hooks in app code

- No new `…ForTesting` / `testing…` members, and no `#if DEBUG` blocks that exist only so tests
  can pause, replace or inspect something. Take the dependency as an `init` parameter with the
  production default (a `Hooks` struct of no-op closures, a clock, a transport), and inject a test
  double from the test. A Debug-only hook means the test checks code that does not ship, and a
  Debug-only `await` gives Debug and Release different concurrency.
- Previews, `DebugSupport/` (the fake runtime and UI fixture), intentional build flags
  (`TelemetryBuildConfig`) and the test-process storage isolation above are fine. A value a test
  must scope across code it cannot reach through an initialiser is a `@TaskLocal`, never a mutable
  static (`AppLanguage.systemLocaleOverride`, a task-local that only tests set, is the
  documented exception to the first rule).

## Localization

All user-facing strings live in the single String Catalog
`whitenoise-mac/Localizable.xcstrings` (source language `en`; the target
languages are whatever `knownRegions` in `project.pbxproj` lists). Edit it
through Xcode's catalog editor — it is machine-owned, and hand-editing the
nested `substitutions` of a plural entry corrupts it easily.

`just locales` (CI step "Localization coverage", part of `just precommit`) fails
when any language is incomplete. It reports a per-language coverage percentage
and flags entries that are missing, still `state: "new"`, empty, `stale`, or
have a broken plural `substitutions` set; `needsReview` is a warning unless you
pass `--strict`. Keys with no words in them (`"%lld / %lld"`, `"99+"`) are
skipped automatically — `just locales --verbose` lists them — and marking a key
"Don't Translate" in Xcode (`shouldTranslate: false`) also excludes it.

The app looks strings up through `L10n` (`string` and `plural`), which Xcode's
extractor cannot see, so every key is `extractionState: "manual"`. A key added
without it passes the check until Xcode next saves the catalog, which then marks
it `stale` even though the code still uses it; give every new key `manual` when
you add it.

## Test coverage

`just coverage` is an optional local diagnostic (not part of `just precommit` or CI) that reports
Swift line coverage for the app target from the `TestResults.xcresult` bundle `just test-coverage`
leaves behind (`just test` runs with `-enableCodeCoverage NO`, matching CI, so `just test-only` and
`just test` share the same compiled build without invalidating DerivedData). Only first-party source
under `whitenoise-mac/` counts; the MarmotKit bindings and the test bundle are separate targets and
are filtered out. A file whose header carries `// coverage:ignore-file` is excluded entirely — reach
for that only when a file genuinely cannot be exercised from a test.

Two things the number will not tell you. Files xccov never reports are *not* counted as 0%: they
are compiled into no instrumented target, which is a target membership problem rather than a
testing one, so `just coverage` warns about them separately. And coverage says nothing about
whether a test asserts on real behavior (executing code paths without checking outcomes still
raises line coverage).

## Project structure is filesystem-synchronized

`whitenoise-mac.xcodeproj` uses `PBXFileSystemSynchronizedRootGroup`, so source
files under `whitenoise-mac/`, `whitenoise-macTests/`, and
`whitenoise-macUITests/` are picked up automatically by path. **Adding a new
`.swift` file under one of those roots requires no `project.pbxproj` edit** —
just write it under the right directory and it joins the target on the next
build.

## The MarmotKit / MDK FFI boundary

- The Rust core lives in the [mdk](https://github.com/marmot-protocol/mdk)
  workspace (formerly "darkmatter"). The app consumes it through one pinned,
  published release: `Vendored/MarmotKit/Package.swift` declares the macOS
  XCFramework as a remote `binaryTarget` (URL + SwiftPM checksum), and the
  generated UniFFI Swift bindings are tracked next to it. **No mdk checkout is
  needed to build**, and nothing binary is committed.
- To move to another core release: `just sync-bindings <version-or-full-sha>`.
  The script verifies the binary checksum, generated Swift source hash,
  separately checksummed privacy manifest, and the release manifest's
  `source_sha` and distribution metadata before installing anything, then
  rewrites the pin and stamps `Vendored/MarmotKit/MARMOT_VERSION`. `just sanity`
  cross-checks every stamp, re-hashes the vendored `MarmotKit.swift` and
  `PrivacyInfo.xcprivacy`, and verifies the Swift package resource declaration
  — so never hand-edit generated release artifacts, re-run the sync instead.
- Device linking (Settings → Devices and the link sheets, `Features/Devices/`) runs on MDK's device
  groups, which every MarmotKit open has on since 0.18.0 (`newWithConfiguration`; there is no off
  switch). `MarmotRuntime.deviceGroupsEnabled` is always true for `MarmotClient` and exists so
  tests can run the fake without linking. `White Noise Dev` and `White Noise Staging` keep separate roots and keychain services, so the two
  can sign in to one account on one Mac and link to each other.
- **Release channels** ([docs/release-flow.md](docs/release-flow.md)). `develop` (where work lands, and
  where staging builds are cut) pins MDK's daily Release Candidate, `marmotkit-vX.Y.Z-rc.N`:
  `just sync-rc` reads `rc-meta:rc/latest.json` (schema 2), checks every asset against its sha256,
  and is a no-op when the RC is already pinned; the "MarmotKit RC bump" workflow runs it daily and
  opens one PR into `develop`. `master` ships to production and pins Stable `marmotkit-vX.Y.Z`
  only (`scripts/ci/check-marmotkit-channel.sh` fails a PR into master otherwise):
  `just promote-stable` swaps the RC for the Stable release MDK promoted from it, and refuses one
  built from other source. RCs (like the retired dated nightlies) are deleted upstream after 30
  days. A `minor` RC can break the bindings: read `rc/integration-notes.md` and fix the call sites
  in the bump PR.
- Every `Marmot` construction, tests included, passes White Noise's deployment (required since
  0.14.0): the app goes through `AppFlavor.current.marmotDeployment()`, which is
  `marmotDeploymentWhiteNoise()` untouched for production. Its keychain service is
  `com.marmot.whitenoise`, the one existing installs and `MarmotAccountKeychain` use, so never
  substitute the neutral deployment; staging only moves it to `com.marmot.whitenoise.staging`.
  `MarmotStorageRoot` excludes the Marmot root from backups: MDK keeps device-bound account
  databases and encrypted `media/` files there, and a restored copy is unreadable.
- Group changes (invite, remove, admin, profile, image, retention, and the admin step-down before
  a leave) can fail with the advisory `GroupCatchingUp` or `GroupCommitUndelivered`. Run them
  through `GroupChangeAdvisoryRetry` (`Core/GroupChangeAdvisory.swift`): ask, acknowledge only
  after consent, retry once. Acknowledgements admit one attempt and are not persisted; choosing
  Wait is a note, not an error. Each `GroupChangeAdvisoryPrompter` has exactly one alert host —
  the account's shared one (`AccountScope.groupChangeAdvisory`) is hosted in `ContentView` for
  pane changes, and a sheet that makes a change owns and hosts its own, because a window cannot
  alert from under a sheet and an unanswered prompt holds the change open.
- Group reports (`reportMessage`) are visible to the group's members, so a direct chat has none.
  Report (in groups *and* direct chats) and Block and Report also send a private copy to the White
  Noise team through `submitModerationReport` (`Features/Safety/ModerationReporter.swift`), only on
  explicit user action. MDK sends only the reported key, the reason and the optional explanation;
  never add message, group or relay ids. Block and Report sends `other` with no explanation, and
  only once the block is confirmed. The destination is the `WN_MODERATION_REPORT_PUBKEY` build
  setting (staging key in Debug, production in Release), installed with
  `configureModerationReporting` so a bad key hides the options instead of failing startup. Gate
  every report-to-White-Noise affordance on `ModerationReporter.isAvailable`; Block itself never
  depends on it. Retained outcomes (`AcceptedPending`, `CompletionUnknown`) are queued and retried
  by MDK: show them as waiting, never resubmit, and never report to the group twice on a retry.
- Since 0.17.0 `createGroupWithOptions` and `inviteMembersDetailed` go ahead with the members MDK can
  reach and report every requested account in `memberOutcomes`; there is no all-or-nothing mode over
  the FFI, so never probe the roster with repeated attempts. Read the result through
  `MemberResolutionReport` (`Core/MemberResolutionReport.swift`): a missing group id / invite summary
  means nothing changed (mark the unreachable, keep the composer or sheet open); otherwise open the
  chat and name the people left out. `incomplete` is a relay read that did not finish, never an
  "unreachable" mark. `startDirectConversation` stays all-or-nothing and still throws.
- `MissingKeyPackage` (and the `obsoleteKeyPackage` outcome) carries a reason: `obsoleteOnly`
  recipients are on White Noise with an outdated app, so they get "needs to update" copy
  (`ChatCreationFailure.needsAppUpdate`), never the invite prompt or the "not on White Noise yet"
  mark.
- The audit source (`setAuditLogSource`, `TelemetryBuildConfig.auditLogSource()`) is held in memory
  only and a recorder keeps the source it opened with, so it is set on every launch before accounts
  come online. The v4 whole-file upload is gone since 0.17.0.
- Documents open in another app (and Shared Media → Save As copies) from MDK's
  `openAttachmentHandoff` lease on the original slot (`Core/AttachmentHandoff.swift`), not a host
  plaintext export; in-app display and playback stay on `readAttachmentAsset`. Release the lease
  once the surface is done (idempotent; retry `Io`/`StorageClosed` on whichever runtime is open).
  Cancel a copy only through its `MediaFileTransferControlFfi`, never by cancelling the awaiting
  task. Only bytes MDK holds no slot for (an own send still going out) use the host export.
- Outgoing attachments may reach MDK's 512 MiB blob limit (`Core/MediaFileUpload.swift`). Read
  picked files through `PickedMediaFile` (an unlinked, mapped clone), never into resident memory;
  images keep the 50 MB `maxImageSourceBytes` because they are decoded. The composer refuses an
  attachment that would take one send past `maxFileMediaCiphertextBytes()`. No attachment is
  uploaded to Blossom ahead of Send (Send runs one atomic `uploadMedia*WithClientToken(send: true)`
  call). Attachments over the 50 MB `maxInlineAttachmentBytes` skip the host media cache, and their
  message goes through `uploadMediaFilesWithClientToken` (anything smaller keeps the byte upload).
- Composer drafts go through `ComposerDraftStore` (`Core/ComposerDraftStore.swift`). An
  attachment's bytes cross the FFI once: a small one inline on its first save, one over the inline
  cap as a file MDK copies into the draft (`stageMessageDraftAttachmentFile`, run as the
  attachment's task in `pendingMediaUploadTasks` so removing or sending it cancels the copy). Save
  with `saveMessageDraftInputsIfRevision`, never the whole-list save: name a held attachment
  `.retained`, and since MDK keeps every attachment a save leaves unnamed, remove a dropped one
  with an explicit `.removed`; a file still copying in is left unnamed. A file-backed attachment
  is restored from `openMessageDraftAttachmentHandoff` through a mapped clone, never read whole.
  Clearing the draft (an empty composer, or Send) releases its files and discards a copy in flight.
- `OutgoingMessages` (`Core/OutgoingMessages.swift`) owns the texts, photos and files that the composer
  and forwarding send, in every chat and profile: from Send until MarmotKit has them, and in the open chat
  until their row from MarmotKit takes their place. Whatever has to happen to a message on its way belongs
  there, once for all kinds. Three kinds have no bubble while they are sent, and wait for MarmotKit
  instead: a GIF, sticker or poll (`ComposerPickerSend`), a text with custom emoji
  (`CustomEmojiComposerSend`), and a reply from a notification (`NotificationActionHandler`).
- MDK upgrades a chat's encryption by replacing its group (a ReInit): the old id leaves the chat list,
  and every call given it answers for the successor. MDK moves what it stores itself (drafts, pins,
  mutes, read position). What the app keeps under a group id moves in
  `migrateHostLocalStateForReinitSuccessor`, so add new per-chat state there. A chat missing from the
  list without a successor may be in quarantine and come back: delete what is stored for a chat only
  where the app deletes the chat, never because it left the list.
- Received content is untrusted: the sender picks an attachment's bytes, declared type and file
  name, and MDK checks none against another. Decode peer bytes only through
  `MediaContentSniffer` (`Core/Media/MediaContentSniffer.swift`): images must sniff and ImageIO-detect
  as JPEG, PNG, GIF, HEIF, WebP or AVIF, and audio/video must start with an MP4/QuickTime, MP3,
  ADTS or WAVE signature before AVFoundation sees them. Automatic media download follows
  `MediaAutoDownloadPolicy`: never for a pending invitation or a blocked sender, whose media waits
  for a click. That covers everything fetched from a server the sender chose, and each of these
  paths checks the policy itself, so a new one must too: attachments and voice notes
  (`MessageMediaAttachmentChrome`, `MessageVisualMediaViews`), link and Nostr event previews
  (`showsPreviews`: none, whatever Show Link Previews says), GIFs (`RemoteGiphyMediaView`'s
  `isHeld`, whatever the GIF setting says), stickers (`StickerLoadPolicy`, even an installed pack's),
  custom-emoji reaction artwork (`CustomEmojiImageStore.loadReactions`), and profile pictures fetched
  by URL (`ProfileImageAvatarView` fetches none of a blocked person's; `ContentView` and the
  Settings window, a scene of its own, set `BlockedUsersViewModel.mediaPolicy`). Until the block list has loaded anyone may be blocked,
  so all of these hold everyone else's content (`MediaAutoDownloadPolicy.isBlockListKnown`,
  `BlockedUsersViewModel.knownBlockedAccountIDs`); never read an unloaded list as empty. A pending
  invitation's avatars (its chat row, header, Chat Info and transcript) draw
  a hand on the initials disc and are neither decoded nor requested until clicked
  (`holdingInviteImages`, `InviteImageReveals` on `AccountScope`); the click itself requests them
  (`AccountScope.loadInvitationPictures`), since an MDK that holds them fetches nothing until asked.
  Requesting an avatar is what makes MDK fetch it and keep it fresh, so decide every request through
  `AvatarDemand`: a blocked person's picture (a blocked member, a blocked peer's chat avatar) is
  read if MDK already holds it but never requested. Until MDK's own hold ships, MDK still acquires
  the chat-row avatar itself, which no host setting prevents. A received file opens in another app only after `AttachmentOpenSafety` passes
  (otherwise the user confirms, told the kind macOS will open it as), its card labels the type by
  extension, and every file handed off or saved is quarantined through `FileQuarantine`. Links
  from message Markdown stay behind `MarkdownLinkPolicy` and `handleMessageLinkOpen`; there is no
  WebView, and adding one needs a security review first.
- Avatars come from MDK only. Where a snapshot carries an avatar asset (chat rows, the conversation
  header, identity sidecars) draw its bytes through `AvatarAssetStore` / `AvatarAssetReads`. Where
  only a kind:0 `picture` URL exists, `ProfileImageAvatarView` fetches it through
  `downloadProfileImage` (`Core/ProfileImageLoader.swift`, runtime installed by the app shell) and
  decodes on the host; when MDK cannot serve it, the initials stay. Never add a URLSession or
  `RemoteImageLoader` fallback for a profile picture: that loader is for Giphy, link previews and
  image search. `disablePublicAvatarAcquisition` stays off, as on iOS, because the retained
  assets depend on it.
- Settings → Storage → Manage Storage (`ManageStorageViewModel`) reads MDK's attachment storage
  figures and removes in bulk. Bulk removals report counts, not hashes, so every removal runs the
  shell's `attachmentsDidChange` hook, which clears the host media cache.
- When a chat is deleted from this Mac, MDK leaves the app's decrypted copies of its photos and files
  to the app. Delete a chat through `ChatDeletion` (`Core/ChatDeletion.swift`), or call the account
  scope's `chatWasDeleted` hook for it.
- The account list (`WorkspaceState.accounts`) is MDK's, mirrored by `AccountRoster`
  (`Core/AccountRoster.swift`), its only writer. After changing an account, call
  `accountRoster.reload(from:)` instead of reading `listAccounts` and saving the result: reloads
  install in order, so a read taken before MDK changed an account (an unlink from another device,
  say) can never land after a newer one. Decide what to show next from `accounts` after the reload,
  not from a list you read yourself.
- Show a `MarmotKitError` to the user through `UserFacingError.message(for:)`, never its
  `localizedDescription`. Its switch is exhaustive on purpose: a new core error case fails the
  build until it has copy.
- Custom emoji (`Features/CustomEmoji/`) are the one place an uploaded media reference is sent
  later rather than in the upload call: upload with `send: false`, then `sendTaggedMedia` /
  `reactWithMedia` naming each image with an `["emoji", shortcode, locators[0]]` tag. Never fetch a
  tag URL, never reuse a reference in another chat, and re-encrypt once on `MediaReferenceStaleEpoch`.
  Stickers (`sendSticker`) and emoji sets live on `AccountScope`. Loading a sticker or a set preview
  contacts a server the author chose, so that happens only on a deliberate action or for an installed
  pack.
- The built-in emoji (`CustomEmojiBuiltins`: `:marmot:`, `:wn:` and the `:marmot_*:` expressions)
  ship as asset data sets with the same PNG bytes as White Noise for iOS. `:marmot:` and the
  expressions are 128 px pixel art; `:marmot_classic:` is the previous 72 px `:marmot:`. Keep them
  byte-identical with iOS, never revert to match a client still on the classic image. Product
  names (Marmot, White Noise) are spoken untranslated; the expressions' VoiceOver names are catalog
  keys.
- The published macOS XCFramework is `aarch64-apple-darwin` only — there is no
  Intel or universal build upstream, so the app stays arm64-only.
- `MarmotRuntime` (in `Core/MarmotClient.swift`) is the `nonisolated` protocol the app calls.
  `MarmotClient` is MarmotKit's generated `Marmot`, opened with White Noise's options, and
  `FakeMarmotRuntime` stands in for it. **Adding an FFI method means adding it to the protocol,
  spelled as MarmotKit spells it, and to the fake.** `MarmotClient` needs a method of its own only
  where the app asks differently, such as reading a subscription; one that shares its name with
  MarmotKit's calls that one through `super`. `FakeMarmotRuntime` is split across
  `DebugSupport/FakeMarmotRuntime.swift` and domain extensions in
  `DebugSupport/FakeMarmotRuntime+*.swift` (all `#if DEBUG` and `// coverage:ignore-file`; keep the
  class, new extensions, and nested helper types `nonisolated` so Swift 6.2 default `MainActor`
  isolation does not trap them); the rest of the fake and UI-fixture support lives alongside them in
  `whitenoise-mac/DebugSupport/`. Tests use the fake through `FakeMarmotRuntime(accounts:)`, which
  keeps the per-test storage root.
- Projection subscriptions are owned below `Session/AccountScope.swift` and use
  cancellation-aware `nextCancellable()` bridges. Since 0.16.0 MarmotKit generates five of them
  (chat list, chat-list window, account attention, conversation window, block list); the
  vendored `CancellableProjectionNext.swift` keeps only the ones it does not, and each must be
  deleted there when the generated source starts declaring it. Prepared chat rows, account
  attention, conversation windows, transfer snapshots, block lists, and
  onboarding snapshots are complete replacements; do not merge them with an
  older snapshot or restart per-row enrichment.
- The chats of `WorkspaceState` (`activeChats`, `archivedChats`) are a copy of MarmotKit's list for
  everything outside the sidebar. A list gets in only through `applyPresentedChatListSnapshot`, which
  drops one older than the list it has (`ChatListReading`). A chat this app has just created is there
  before that (`insertCreatedChatIfNeeded`), until the next list takes its place. When a name or a
  picture arrives later, `redrawChats` makes all other chats again from the newest list. Do not patch a
  chat in place: a second way to make one has to agree with `ChatItem.init(presented:)` in every detail,
  and did not.
- Nothing tells the app who joined, left or became an admin of a group while its chat is closed. The
  open chat reads its group again when MarmotKit's header changes (`FollowsGroupChanges`), and the
  lists that look through many groups (Groups in Common, Add to Group) ask `GroupMemberIds` each time
  they are shown. `groupMemberDetailsCache` is as old as the last read of that group: good enough to
  name whom a message mentions or to suggest people in New Chat, not to answer who is in a group.
- MarmotKit 0.10.4 upgrades account databases through migrations 57–89, 0.11.0
  through 90–98, 0.12.0 through 99–101, 0.13.0 through 102–107, 0.14.0 through 108–116
  (plus the directory cache from schema 1 to 2), and 0.15.0 through 117–153, 160–180, 200 and 201
  (schema 116 → 201). 0.16.0 leaves account databases alone but moves `shared.sqlite3` from
  schema 3 to 4, which 0.15.0 refuses. 0.17.0 moves account databases through 202–207 (schema
  201 → 207), which 0.16.0 refuses. 0.18.0 moves account databases through 208–216 (schema
  207 → 216), `shared.sqlite3` from 4 to 5 and the directory cache from 2 to 3, which 0.17.0
  refuses. 0.19.0 moves account databases through 217–218 (schema 216 → 218), which 0.18.0
  refuses. 0.20.0 (which introduced agent items, multi-device readiness/auto-activation and Gen-3
  recovery) moves them through 219–233 (schema 218 → 233), which 0.19.0 refuses. After it, each
  release again refuses what a later one has opened: 0.21.0 ends at account schema 237; 0.22.0 at 240
  (`shared.sqlite3` 7, directory cache 5); 0.23.0 at 247 (directory cache 6); 0.24.0 at 264; 0.25.0-rc.4
  at 268 (`shared.sqlite3` 9, directory cache 7). Check
  `Vendored/MarmotKit/MARMOT_VERSION` for the branch's current pin (on `develop` at `8af93b3c`,
  `marmotkit-v0.25.0-rc.4`). An older app must not
  reopen an upgraded database (0.10.4 refuses a 0.11.0 one with `UnsupportedSchemaVersion`; locally that
  shows as a `storage_backend` startup error after a branch switch). 0.14.0 also rekeys every
  database once to a raw SQLCipher key, which 0.13.0 cannot open at all, so the only way back is a
  copy of the account directory taken before the upgrade; see
  `docs/MarmotKit-0.10.4-migration.md`, `docs/MarmotKit-0.11.0-migration.md`,
  `docs/MarmotKit-0.12.0-migration.md`, `docs/MarmotKit-0.14.0-migration.md`,
  `docs/MarmotKit-0.15.0-migration.md`, `docs/MarmotKit-0.16.0-migration.md`,
  `docs/MarmotKit-0.17.0-migration.md`, `docs/MarmotKit-0.18.0-migration.md`,
  `docs/MarmotKit-0.19.0-migration.md` and `docs/MarmotKit-0.20.0-migration.md`.
- NIP-22 thread messages (kind 1111) are chat. MDK marks each one with `thread` (root and parent,
  kept on a deleted row) on timeline records and reply previews, and counts it wherever kind 9
  counts: unread, mentions, read position, notifications, search, author edits. Recognise one by
  `MessageItem.isThreadMessage(kind:thread:)`, never by parsing its tags; a kind 1111 without
  `thread` is a custom event. The Mac has no thread view, so it draws a thread message as an inline
  reply and answers any row with `replyToMessage`, not `sendThreadMessage`. Admin removal stays
  kind 9 only.
- AI agents (marmot-agents) send one kind-1201 item per turn, tool call, approval, plan and so on;
  MDK applies their edits and keeps one row per item with its latest version
  (`TimelineMessageRecordFfi.agentItem`, read into `MessageAgentContext`/`AgentItem` in
  `Core/AgentItem.swift`). Never follow the edits yourself. A kind-1201 row with no `agentItem` is
  an old-shape item: show its plain content as a simple row. Answers and controls are kind 1202
  sent through `sendCustomEventWithClientToken` (`AgentRequest`, `AgentRequestLedger` on
  `AccountScope`): a press stays pending until some item version lists its event id in `settles`.
  Secret answers (`containsSecret == true`) instead go through
  `sendCustomEventToMembersWithClientToken` restricted to the local account and asking agent, and
  `AgentRequestLedger` reconciles post-admission `.refusedNewMembers` by retracting the pending
  entry and surfacing the terminal-fallback copy.
  `AgentTranscript` (`Features/Agents/`) moves a subagent's items and comments into its `task`
  row's thread when that row is loaded, and leaves them in the main chat otherwise. MDK decides
  every agent alert (`alerts`, `["phase","commentary"]`, kind 1202); the app adds none. The agent's
  words are ordinary kind 9 with a `turn` tag, so today's `wn-agent` answers render unchanged.
- Start a direct chat with `startDirectConversation` (both accounts founding admins, retry-safe),
  not `createGroup` plus a promotion. The one exception is an explicitly requested *additional*
  direct chat with someone, which that call would answer with the existing one.
- 0.11.0 hosts must surface and let the user dismiss "history may be incomplete"
  notices: a parked loss keeps the account's transport cursor fenced until dismissed.
  `HistoryNoticesViewModel` on `AccountScope` owns this, re-reading on the runtime's
  `historyNoticesChanged` event.
- FFI value records that cross from a background task to the main actor
  no longer need app-side `Sendable` conformances: since UniFFI 0.29 the
  generated module declares (checked) `Sendable` on them itself, which is why
  `Core/MarmotConcurrency.swift` is gone. If a new FFI type is rejected as
  non-`Sendable`, check the generated `MarmotKit.swift` before adding a
  retroactive conformance here — a duplicate is a build warning, not a fix.
  Conversions from FFI types into the app's own value types live in
  `Core/MarmotMapping.swift` — those projections are `struct`s, not view models.

## Architecture

The app is mid-refactor out of a `WorkspaceState` god object. Everything below is a contract for
**new** code — existing code is migrated one feature at a time, never swept — and none of it is
gated. The test monolith has been split by domain, `Session/AccountScope.swift` and `Features/`
are in place, and the remaining `WorkspaceState` state (including global `lastError` and legacy
reset helpers) is being retired one slice at a time.

**Nothing connects before the user can choose a route.** Opening a Marmot runtime fixes
MarmotKit's network policy for the whole process. On an empty root (`RuntimeLaunchGate`: a first
launch, or after "Delete All Local Data") `bootstrap()` shows onboarding without a runtime, and
`clientForAuthentication()` opens it when the user signs in or signs up. Until then nothing may
build a runtime, run the relay probe (`startConnectivityMonitoring()` waits) or start Sparkle
(`SoftwareUpdateController.startIfAllowed()` runs once a runtime exists). That per-launch state,
and the proxy setting saved before the first runtime opens, lives on `LaunchRoute`, not on
`WorkspaceState`. The app's own requests follow `HostNetworkRoute`; anything that can't follow a
proxy (Sparkle, the relay probe) stays off under one.

**The layer direction is `App → Session → Features → Core`, and nothing below reaches up.** `App` is
the shell that composes everything (`whitenoise_macApp`, `ContentView`). `Session` owns per-launch
and per-account lifetime. `Features` are self-contained panes that own their own state. `Core` is
view-agnostic services and value types. A `Core` type never imports a feature, and no layer reads
the layer above it.

Where the tree actually stands, measured at `8af93b3c` — quote these numbers rather than guessing,
and never write a rule's target as though it were already true:

| | Today (`8af93b3c`) |
| --- | --- |
| `WorkspaceState` family | 12,830 lines across 30 files (`WorkspaceState.swift` + 29 `WorkspaceState+*.swift`) |
| `@Environment(WorkspaceState.self)` reads | 88, spread over 53 files |
| computed `var …: some View` (excluding `body`) | 24 |
| `#Preview` blocks | 475, against 930 `View` structs |
| mutable `…Generation` stored properties | 28 in app code (19 in `WorkspaceState.swift`; plus 1 fixture string in `DebugSupport/`) |
| `*ViewModel` types | 50 (49 under `Features/`) |
| `Session/`, `Features/`, `AccountScope` | `Session/` (5 files, incl. `AccountScope`), `Features/` (176 files across 26 slices) |

The rules, in the order they are most often broken:

- **`WorkspaceState` is frozen.** Never add a stored property to it, never add a feature method to
  it, and never add another `WorkspaceState+*.swift` file — its 30 files are a ceiling, not a
  running total. New feature state goes on a `@MainActor @Observable final class <Feature>ViewModel`
  in its own file under `Features/` (see `ConversationViewModel`, `ChatListViewModel`,
  `DeviceLinkingViewModel`, `RelaySettingsViewModel`, `ManageStorageViewModel`).
- **Account-scoped state goes on `AccountScope`** (`Session/AccountScope.swift`), an object whose
  lifetime is one signed-in account, so switching accounts destroys the state instead of running a
  reset checklist against it; injectable app preferences go through `AppPreferencesStore`. Do not
  grow the remaining `resetActiveAccountUIState()` or `resetAccountScopedGroupAndNewChatUIState()`
  helpers on `WorkspaceState` — both are legacy teardown checklists scheduled for deletion.
- **A new `…Generation` counter needs a written reason, at the declaration, why cancelling the
  owning scope's task cannot do the job.** Hand-rolled staleness tokens are a failure mode this
  refactor exists to remove: a trailing fire-and-forget task steals the counter, the test passes
  locally, and it flakes only in CI. Any new one without that comment is a review rejection.
- **A feature view takes its model through `init`** — e.g. `let model: RelaySettingsViewModel`,
  `ConversationViewModel`, `ChatListViewModel`, or `DeviceLinkingViewModel` — not `@Environment`.
  `@Environment(WorkspaceState.self)` is reserved for the app shell. A dependency that is invisible
  in the initialiser is one nobody can substitute, making views untestable and unpreviewable.
- **Every new view gets a `#Preview`.** If you cannot write one, the view depends on something it
  should not; fix the dependency rather than skip the preview. This is the cheapest possible check
  that the rule above was actually followed.
- **No new computed `var …: some View`.** Extract a `View` struct instead. A computed property
  shares its parent's observation set, so it re-renders whenever anything the parent reads changes;
  a struct observes only what it is given.
