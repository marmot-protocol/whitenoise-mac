# Debug Screens

White Noise Dev can show any state of a part of the app, over made-up data. Open it from
**Window → Show Debug Screens**.

- A small window at the side lists the states. It says what the chosen one is called and when people
  see it, and copies its name.
- A second White Noise window shows the chosen state. It is the app's own main window, with made-up
  profiles and chats, and everything in it can be used. Sheets open over the chats, Welcome is the
  small card, and Devices opens in a Settings window.

⌥⌘↓ and ⌥⌘↑ go to the next and the previous state, and ⌥⌘R starts the chosen one over. The arrow keys
work in the list too. **Copy Test Value** has a key and a signer link to paste.

## This branch is never merged

`ui-debug-views` is a long-lived branch. It has no pull request and must not be merged into `develop`
or any other branch that ships. Fixes to the app go on their own branch, cut from `develop`.

To bring it up to date, merge `develop` into it. Never rebase it, so it never needs a force-push:

```sh
git fetch origin
git merge origin/develop
```

## It is the app, not a copy of it

The second window runs the app's own views, workspace and session, so a change to the app shows here
too. Only what stands behind them is made up: `FakeMarmotRuntime` answers instead of MarmotKit.

`Shared/DebugApp.swift` puts the pieces together as `whitenoise_macApp.swift` and
`WorkspaceState.bootstrap()` do. When those two change, change it too. `DebugScreensTests` opens every
state and fails when one no longer shows where people see it.

Two things differ from White Noise Dev itself: Touch ID is answered for you, and ⌘, still opens White
Noise Dev's own Settings. Use the profile menu in the second window for its own.

## Only made-up data

The repository is public: no real names, keys, chats or screenshots of them. Debug Screens keeps what
it stores in temporary folders, and never reads or changes White Noise Dev's profiles, chats, keys or
notifications. It starts in the language and the appearance White Noise Dev is set to. While the second
window is open, the appearance chosen in the list applies to all of White Noise Dev; closing the window
puts it back.

## Folders

- `Shared/`: the windows, the made-up app and chats, and the list of parts.
- `Onboarding/`, `Recovery/`, `Linking/`: one folder per part, with that part's states and data.

A state is a `DebugScenario`: where the app opens, what is made up behind it, and what is pressed once
it is on screen. To add a part, make a folder with a `DebugPart` and add it to `DebugParts.all` in
`Shared/DebugParts.swift`. To remove one, delete its folder and its entry there. Parts don't use each
other's code.

## Names

Every state has one name, such as "Sign In: wrong key". Use it in screenshots and issues; **Copy
Name** copies it. The small id beside some names is the design council's id for the same state.
