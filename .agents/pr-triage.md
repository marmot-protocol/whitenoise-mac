# Pull request triage

This repository's rules for the
[`pr-triage`](https://github.com/erskingardner/agent-tools/tree/master/skills/pr-triage) skill.

## Decided before

What we do not want, or want in one certain way, and why. A rule covers what it names and no more. If you
know a reason that the decision did not consider, say so on the pull request or on an issue.

- **No Android patterns.** We use the standard interactions of the platform, for example no floating
  button that scrolls to the top (marmot-protocol/whitenoise-ios#1483,
  marmot-protocol/whitenoise-ios#1487).
- **Search across all chats uses MDK's query** (#1384). The app does not page back through every chat to
  look for a match itself (marmot-protocol/whitenoise-ios#1523). Search inside one chat is a different
  thing: it reads the history of that chat.
- **The account and chat state that #1375 lists belongs in MDK**, not in a new store of this app: the
  notification mode of a chat, nicknames, hidden messages, quick reactions, chat folders and a few more.
  Then all White Noise apps share it (#1359). The stores that the app already has stay until each one
  has moved.
- **Nothing in an invitation loads by itself before it is accepted**: no media, no link preview, no
  avatar, no group image. A download would show a stranger that this Mac is online, and hand their file
  to the decoders. Media and pictures load on a click (#1312).
- **No automatic NIP-05 network lookup while typing** in New Chat, Compose or Add Member — neither for a
  bare domain (`example.com`) nor for `name@domain`. In a private messenger, typing text must not contact
  unknown servers; keep live local name search and offer an explicit on-demand lookup row/button that
  sends the request only when clicked (#1396).
- **Full CI stays one job for now.** macOS runners are scarce, and a second job doubles what every push
  needs (#1265, #1461). The coverage comparison was removed because it only added noise (#1265).
- **This repository holds product code, tests and shared design decisions.** Apart from `AGENTS.md`, the
  design skills and the rules in `.agents/`, agent setups stay outside, and so do MCP configurations,
  demo fixtures and screenshot automation (#1166, #1167, #1168).

## Needs a maintainer's decision

- Backups of the chat history (#1429). The Android app must not upload them to Blossom servers until
  there is a better design (marmot-protocol/whitenoise-android#6247).
- A thread view, or replies more than one level deep. Today, a message from an app with threads is shown
  as an ordinary reply (#1073), and marmot-protocol/mdk#2787 is an open request.
- A new store in this app for account or chat state that #1375 does not list.

## Automated pull requests

- `automation/marmotkit-rc` ("Pin MarmotKit …"): the
  [`bump-marmotkit`](https://github.com/erskingardner/agent-tools/tree/master/skills/bump-marmotkit)
  skill looks after it. Only report its state.

## Checks

- Green does not mean tested: pull requests into `develop` only get static checks, and the tests run
  after the merge ([CONTRIBUTING.md](../CONTRIBUTING.md)). If a change to code, tests or the build does
  not say how `just precommit` went, ask.
