# Contributing to White Noise for macOS

How a change gets from an idea to the App Store. The [README](README.md) covers building and
running; [AGENTS.md](AGENTS.md) holds the rules the code follows (architecture, MarmotKit
boundary, localization, tests) and is worth reading whether or not you are an agent.

## Branches

| Branch | What it is | MarmotKit |
| --- | --- | --- |
| `develop` | Where work lands. Staging builds are cut from here. | the latest Release Candidate, bumped daily |
| `master` | What production ships. Changes only through releases and hotfixes. | Stable only |
| `feature/…`, `fix/…`, any name | Your work, branched from `develop` | whatever `develop` has |
| `release/YYYY.MM.DD` | A soaked staging commit/tag on its way to production | Stable, after `just promote-stable` |
| `automation/marmotkit-rc` | The daily RC bump, opened by a workflow | the new RC |

So, for nearly everything:

```sh
git switch develop && git pull
git switch -c fix/composer-paste
# …work…
just precommit
git push -u origin fix/composer-paste   # then open a pull request into develop
```

## Pull requests

- **Target `develop`.** A pull request into `master` that pins a Release Candidate fails CI's
  "MarmotKit release channel" check; that is on purpose.
- **Run `just precommit` before you push.** Pull requests into `develop` run only fast static
  checks on CI (`just checks`), while the full suite runs post-merge in a single lane on `develop`
  (and on PRs into `master`). Running `just precommit` locally — lint, localizations, project
  sanity, MarmotKit channel, full unit tests, and a Release build — is the pre-merge gate. While
  iterating, use `just test-only <Suite...>` for fast targeted runs.
- **"PR Checks" must be green.** It is the one required status.
- **Look up what was decided before** you build a feature: [.agents/pr-triage.md](.agents/pr-triage.md)
  lists what we do not want, or want in one certain way, and why.
- **Describe the problem and the fix** in a few plain sentences: what was wrong for a person
  using the app, and why this change fixes it.
- Every user-facing string needs every target language translated (`just locales`); every new view
  needs a `#Preview`. AGENTS.md lists the rest.

## The daily MarmotKit bump

mdk publishes at most one verified Release Candidate a day. The **MarmotKit RC bump** workflow
pins it on `automation/marmotkit-rc` and opens (or refreshes) one pull request into `develop`,
with the RC's impact, its breaking binding changes and its database migrations.

- A **`patch`** RC with no breaking changes merges once CI is green.
- A **`minor`** RC may not compile. Check out `automation/marmotkit-rc`, read mdk's
  [integration notes](https://github.com/marmot-protocol/mdk/blob/rc-meta/rc/integration-notes.md),
  fix the call sites there, and merge. Once the branch has your commits the workflow stops
  replacing it and comments on the pull request when a newer RC is out; `just sync-rc` on the
  branch moves it along.
- `just sync-rc` does the same on your machine.

RCs migrate account databases one way. Test them with `White Noise Dev` or
`White Noise Staging`, which never touch production's data.

## Staging and production

Cut staging builds from `develop` and tag each one you hand out (`staging/YYYY.MM.DD`). To ship
one, branch `release/YYYY.MM.DD` from that soaked commit/tag, run `just promote-stable`, bump
`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` and release notes, and open a pull request into
`master` (merged via a regular merge commit). Once TestFlight soak passes, run `just tag-release`
on `origin/master`, push the annotated `v*` tag, and merge `master` back into `develop`.
[docs/release-flow.md](docs/release-flow.md) has every step, including what to do when mdk
promoted a different RC from the one you tested.

## Privacy

White Noise is a private messenger. Never log message text, keys, group ids or other content,
in the app, in tests or in scripts.
