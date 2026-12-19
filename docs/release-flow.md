# Release flow and MarmotKit channels

White Noise for macOS follows the unified cross-platform release architecture shared with
`whitenoise-ios` and `whitenoise-android`.

MDK publishes MarmotKit on two channels:

- **Release Candidates** (`marmotkit-vX.Y.Z-rc.N`), one a day at most, each written to
  `rc-meta:rc/latest.json` only after Canary, simulator-nightly, convergence-hardening and every
  artifact build pass. They are GitHub pre-releases and **upstream deletes them after 30 days**.
- **Stable** (`marmotkit-vX.Y.Z`), promoted by hand from one verified RC (MDK's
  `promote-release.yml`): built from a release commit whose parent is that RC's source commit and
  which changes only release metadata. Stable releases are permanent.

White Noise for macOS keeps a strict channel boundary between branches:

| Branch | Pins | Builds | Bundle ID |
| --- | --- | --- | --- |
| `develop` (default) | Latest RC (`just sync-rc`, daily) | `whitenoise-mac (Staging)` (`Release-Staging`) + local `White Noise Dev` | `dev.ipf.whitenoise.mac.staging` |
| `master` (production) | Stable only (`just promote-stable`, CI-enforced) | `whitenoise-mac (Production)` (`Release`) | `dev.ipf.whitenoise.mac` |

## Day to day: `develop`

- Feature branches start from `develop` and merge back into it.
- **Never commit version bumps, build-number bumps, or release changelogs on `develop`.** Staging
  builds stamp `CURRENT_PROJECT_VERSION` at build time only.
- The **MarmotKit RC bump** workflow (`.github/workflows/marmotkit-rc-bump.yml`) runs
  `just sync-rc` daily. When `rc/latest.json` names a new RC it opens, or refreshes, one PR into
  `develop` (`automation/marmotkit-rc`), with the impact, the breaking UniFFI changes, the storage
  migrations and a link to MDK's integration notes. A rerun with no new RC changes nothing.
- A `patch` RC with no breaking UniFFI changes should merge as is once CI is green. A `minor` RC
  may not compile: check out the bump branch, read
  [rc/integration-notes.md](https://github.com/marmot-protocol/mdk/blob/rc-meta/rc/integration-notes.md),
  fix the call sites on that branch, then merge.
- `just sync-rc` locally does the same thing by hand. It refuses to run on `master`.

## Nightly Staging builds (`develop`)

- `.github/workflows/mac-staging-nightly.yml` runs nightly on `develop` (and via
  `workflow_dispatch` on `develop`) using the `apple-staging-signing` environment.
- It stamps `CURRENT_PROJECT_VERSION` at build time (`YYYYMMDD.<run_number>`, never committed),
  leaves `MARKETING_VERSION` unchanged, archives & exports `whitenoise-mac (Staging)`
  (`Release-Staging`) via Xcode Cloud Signing, and uploads to Staging TestFlight
  (`dev.ipf.whitenoise.mac.staging`).
- By default it pushes a lightweight `staging/YYYY.MM.DD` (or `staging/YYYY.MM.DD-<run>`)
  bookmark tag on that `develop` commit. Legacy `testflight/*` tags are retired.
- A staging tag can only be rebuilt while its RC exists (30 days).

## Shipping to production: `master`

App versions use CalVer (`YYYY.MM.DD`). Production releases are **build-once, soak,
promote-without-rebuild**:

1. Choose a soaked `develop` commit or `staging/YYYY.MM.DD` tag to ship, and note its RC (say
   `0.20.0-rc.4`).
2. Confirm MDK has promoted **that exact RC** to Stable. If MDK promoted a different RC, pin that
   RC on `develop`, cut and test a new staging build, and start again.
3. Branch `release/YYYY.MM.DD` from that soaked commit/tag:
   - Run `just promote-stable` (`scripts/promote-stable.sh`) to swap the RC pin for the Stable
     MarmotKit release promoted from it (`Vendored/MarmotKit/MARMOT_VERSION`). `promote-stable`
     refuses any Stable release whose source is not the RC's source or the single release commit
     on top of it, and prints how many generated Swift lines changed (expect version strings at
     most).
   - Bump `MARKETING_VERSION` (`YYYY.MM.DD`) and `CURRENT_PROJECT_VERSION` on both the
     `whitenoise-mac` and `whitenoise-mac-direct` targets (verify with
     `python3 scripts/ci/read-app-version.py --target whitenoise-mac --target whitenoise-mac-direct`).
   - Update release notes (`CHANGELOG.md` when present).
   - Run `just precommit` and open a PR into `master`.
4. CI (`MarmotKit release channel`) fails any PR into `master` that pins anything but Stable.
5. **Merge into `master` with a regular merge commit** (not squash or rebase) so `master` keeps a
   clean 1st-parent release history and back-merges to `develop` stay conflict-free.
6. Merging to `master` triggers `.github/workflows/mac-production-release.yml`:
   - First verifies `scripts/ci/check-marmotkit-channel.sh master` without touching credentials.
   - Then (after `apple-production-signing` reviewer approval) builds `whitenoise-mac (Production)`
     (`Release`) ONCE with the committed version/build and uploads to **Production TestFlight**
     for a 2–4 day internal soak (no App Store submission).
   - If QA finds a bug during soak, land a fix PR on `master` with `CURRENT_PROJECT_VERSION + 1`;
     merging it uploads the updated TestFlight build.
7. Once internal soak passes, check out `origin/master` and run `just tag-release`:
   - Verifies `HEAD == origin/master` and Stable MarmotKit, reads `MARKETING_VERSION` and
     `CURRENT_PROJECT_VERSION`, creates an immutable annotated `vYYYY.MM.DD` tag (or
     `vYYYY.MM.DD-build.<N>` for a same-day rebuild before App Store release), and prints the
     `git push origin <tag>` command.
8. Push the tag (`git push origin <tag>`). This triggers `.github/workflows/mac-appstore-publish.yml`:
   - Verifies the tag is annotated, its commit is an ancestor of `origin/master`, MarmotKit is
     Stable, and the tag matches `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`.
   - **Does NOT rebuild:** uses `scripts/ci/asc-promote.py` to locate that exact already-uploaded
     TestFlight build in App Store Connect, attaches it + release notes to the App Store version,
     and creates the GitHub Release for the tag. Final submission for App Store Review remains a
     manual click in App Store Connect.
9. Merge `master` back into `develop` (regular merge commit), keeping `develop`'s RC pin (the next
   daily RC bump or `just sync-rc` moves `develop` onto the latest RC).

A production hotfix branches from the `v*` tag on `master`, keeps the Stable pin, increments
`CURRENT_PROJECT_VERSION` (and `MARKETING_VERSION` if needed), merges into `master` via a regular
merge commit, soaks in Production TestFlight, tags with `just tag-release`, and merges `master`
back into `develop`.

## Direct DMG distribution & Sparkle 2 auto-updates

In addition to the Mac App Store (`whitenoise-mac`), the project ships a Developer ID–signed,
notarized `.dmg` with Sparkle 2 auto-updates from a separate target (`whitenoise-mac-direct`,
scheme `whitenoise-mac (Direct)`):

- **Strict App Store isolation:** `whitenoise-mac` (Mac App Store, TestFlight, Staging, and Dev)
  does **not** link or embed `Sparkle.framework`, does **not** set `SUFeedURL` / `SUPublicEDKey`,
  and omits the `"Check for Updates…"` menu item. Only `whitenoise-mac-direct` links Sparkle 2 and
  compiles with `DIRECT_DISTRIBUTION`.
- **Shared sandbox container:** `whitenoise-mac-direct` (`Release`) uses the same bundle ID
  (`dev.ipf.whitenoise.mac`), Team ID (`V8U75D7Q49`), and App Sandbox (`ENABLE_APP_SANDBOX = YES`)
  with Sparkle's sandbox XPC installer (`SUEnableInstallerLauncherService = true` +
  `Config/whitenoise-mac-direct.entitlements`), so users can switch between App Store and Direct
  DMG builds without losing data. Local `Debug` builds of `whitenoise-mac (Direct)` use
  `Config/Direct-Dev.xcconfig` (`development` flavor) so local debugging never touches a real
  install.
- **Automated release workflow (`.github/workflows/mac-dmg-release.yml`):**
  - Triggers on `v*` tags on `master` (and `workflow_dispatch` with a `tag` input).
  - Runs `scripts/ci/build-dmg.sh` on `macos-26` (`apple-production-signing` environment):
    archives `whitenoise-mac (Direct)` (`Release`), exports with `method=developer-id`, verifies
    `codesign --verify --deep --strict` and entitlements, packages `White Noise.app` +
    `/Applications` symlink into `White-Noise-<version>-arm64.dmg`, signs and notarizes the DMG
    with `xcrun notarytool submit --wait`, staples & validates Gatekeeper (`stapler` + `spctl`),
    writes `.sha256`, and signs the DMG with Sparkle's `sign_update` (EdDSA key passed over stdin).
  - Attaches both the versioned `White-Noise-<version>-arm64.dmg` (for `appcast.xml` and archives)
    and a stable-named `White-Noise-macOS-arm64.dmg` (plus `.sha256` checksums for both) to the
    GitHub Release for the tag, so the website download button can permanently point to
    `https://github.com/marmot-protocol/whitenoise-mac/releases/latest/download/White-Noise-macOS-arm64.dmg`.
  - Updates `appcast.xml` via `scripts/ci/update-appcast.py` and deploys it to GitHub Pages at
    `https://marmot-protocol.github.io/whitenoise-mac/appcast.xml`.

## Data isolation

The flavors keep separate data. The development app (`dev.ipf.whitenoise.mac.dev`) and the
staging app (`White Noise Staging`, `dev.ipf.whitenoise.mac.staging`) each have their own
container/root and keychain service, so an RC's one-way schema migration never touches production
data (`dev.ipf.whitenoise.mac`). Production only ever opens a database with a Stable release.

## GitHub Environments, secrets, and rulesets

`mac-ci.yml` stays completely credential-free. Release workflows run
`scripts/ci/archive-and-upload.sh`: they archive with ad-hoc signing (`CODE_SIGN_STYLE=Manual
CODE_SIGN_IDENTITY=-`) so `whitenoise-mac.entitlements` (including `com.apple.security.app-sandbox`)
are embedded without minting ephemeral Development certificates, export via Xcode Cloud Signing
(`method=app-store-connect`, `destination=export`, `signingStyle=automatic`,
`manageAppVersionAndBuildNumber=false`, `-allowProvisioningUpdates`, authenticated with an
**Admin**-role App Store Connect API key — no `.p12` certificates or `.provisionprofile` files
required), expand the `.pkg` and verify `com.apple.security.app-sandbox` with `codesign`, and
upload the verified `.pkg` with `xcrun altool`.

> **Security note on `ASC_API_KEY_*` scope:** These three secrets are currently provisioned as
> `marmot-protocol` org secrets scoped to `whitenoise-ios` and `whitenoise-mac`. Because GitHub
> org secrets are readable by any branch workflow in those repos (outside environment protection),
> moving them into `apple-staging-signing` and `apple-production-signing` environment secrets
> (ideally with separate revocable keys) provides stricter branch and reviewer isolation.

### GitHub Environments

| Environment | Allowed refs | Protection |
| --- | --- | --- |
| `apple-staging-signing` | `develop` branch only | None |
| `apple-production-signing` | `master` branch + `v*` tags | Required reviewer (`@erskingardner`) |
| `github-pages` | `v*` tags (GitHub Pages deployment) | Configured by GitHub Pages (source: **GitHub Actions**) |

### Secrets and variables

| Scope | Name | Purpose |
| --- | --- | --- |
| Repo variable | `APPLE_TEAM_ID` | Apple Developer Team ID (`V8U75D7Q49`) |
| Environment variable (`apple-staging-signing`, `apple-production-signing`; optional) | `ASC_APP_ID` | Numeric App Store Connect Apple ID for that flavor; passed as `altool --apple-id` to skip `list-apps` lookups |
| Org secret (`marmot-protocol`) | `ASC_API_KEY_P8_BASE64` | Base64-encoded App Store Connect API `.p8` key (Cloud Signing + ASC API) |
| Org secret (`marmot-protocol`) | `ASC_API_KEY_ID` | App Store Connect API Key ID |
| Org secret (`marmot-protocol`) | `ASC_API_ISSUER_ID` | App Store Connect API Issuer UUID |
| Repo secret | `MARMOTKIT_BUMP_TOKEN` | Fine-grained PAT (contents + pull-requests write) for `.github/workflows/marmotkit-rc-bump.yml` — a PR opened with `GITHUB_TOKEN` starts no CI workflows |
| Both environments | `OTLP_TOKEN_WN_MAC`, `AUDIT_LOG_TOKEN_WN_MAC`, `GIPHY_API_KEY_WN_MAC` | Written to `Config/AppSecrets.xcconfig` in CI |
| Environment secret (`apple-production-signing`) | `DEVELOPER_ID_CERT_P12_BASE64`, `DEVELOPER_ID_CERT_PASSWORD` | Base64-encoded `Developer ID Application` `.p12` (team `V8U75D7Q49`) and export password for Direct DMG signing |
| Environment variable (`apple-production-signing`) | `SPARKLE_PUBLIC_ED_KEY` | Sparkle EdDSA public key (base64), embedded in Direct builds as `SUPublicEDKey` |
| Environment secret (`apple-production-signing`) | `SPARKLE_PRIVATE_ED_KEY` | Sparkle EdDSA private key (base64), passed to `sign_update --ed-key-file -` to sign Direct DMGs for `appcast.xml` |

### Rulesets

- `develop` is the default branch, so pull requests target it and GitHub runs scheduled workflows
  (`marmotkit-rc-bump.yml`, `mac-staging-nightly.yml`) from its copy.
- **Branch ruleset (`Protect master and develop`):** covers both branches by explicit name (a
  ruleset targeting "the default branch" would leave `master` unprotected when the default moved):
  no deletion or force-push, pull requests only, `PR Checks` required, `merge` allowed.
- **Branch ruleset (`Require signed commits on all branches`):** every branch requires signed
  commits. The RC bump workflow commits through GitHub's API (`scripts/ci/signed-commit.py`) and
  marks its commits with a `MarmotKit-RC-Bump: true` trailer so it can tell them from hand-made
  commits.
- **Tag rulesets:**
  - `Protect release and staging tags` (`staging/*`, `v*`): blocks deletion and force-update.
  - `Restrict v* release tag creation` (`v*`): restricts creation to release maintainers
    (org admins, repo admins, repo maintainers).
