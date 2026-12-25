# Debug Screens

A window in White Noise Dev that shows any state of a part of the app: the app's real screens over
made-up data. Open it from **Window → Debug Screens**.

## This branch is never merged

`ui-debug-views` is a long-lived branch. It has no pull request and must not be merged into `develop`
or any other branch that ships. Fixes to the app go on their own branch, cut from `develop`.

To bring it up to date, merge `develop` into it. Never rebase it, so it never needs a force-push:

```sh
git fetch origin
git merge origin/develop
```

## Only made-up data

The repository is public: no real names, keys, chats or screenshots of them. The window runs on
`FakeMarmotRuntime` with throwaway storage, and never reads or changes White Noise Dev's profiles,
chats, keys or notifications. It follows only the app's language.

## Folders

- `Shared/`: the window, the list of parts, and the made-up profiles every part uses.
- `Onboarding/`, `Recovery/`, `Linking/`: one folder per part, with that part's states and data.

To add a part, make a folder with a `DebugPart` and add it to `DebugParts.all` in
`Shared/DebugParts.swift`. To remove one, delete its folder and its entry there. Parts don't use each
other's code.

## Names

Every state has one name, such as "Sign In: wrong key". Use it in screenshots and issues; **Copy
Name** in the window copies it. The small id beside some names is the design council's id for the
same state.
