# Contributing

## How it fits together

| Folder | What it is |
|---|---|
| `src/dylib` | The add-on Radian loads |
| `src/dylib/StdPatch` | Everything a tweak uses. `StdPatch.h` is the whole API |
| `src/dylib/Patches` | The tweaks, one folder each |
| `src/dylib/Settings` | Adds the Tweaks page to the pages Radian draws |
| `src/dylib/SafeMode`, `Updates`, `Test`, `DevTools` | What their names say |
| `src/passkey` | Asks Safari for a passkey, for the Passkeys tweak |
| `src/passwords` | Runs a browser Apple has approved, without a window, to ask Apple Passwords for the Passwords tweak |
| `src/radianpatch` | Puts the add-on into Radian, takes it out, and handles updates |
| `get.sh`, `install.sh` | Install the latest release, or build and install this folder |
| `radian-cli` | The `radian` command, a changed copy of Ardia's |
| `cli` | The `radiantweaks` command |

The design follows [DiaTweaks](https://github.com/JaceThings/DiaTweaks). It has no license, so don't copy its code. Two things are different because Radian is:

- **Only Sparkle is patched.** Radian's iCloud and keychain access depend on its developer's signature, so its executable has to stay as it is.
- **Radian updates itself.** It has no public downloads, and only updates a copy that matches its signature. Its developer is fine with RadianTweaks getting past that, so `Updates/SelfUpdate.m` makes the check cover only Radian's executable. Radian then installs updates as usual, and `radianpatch finish-update` puts the tweaks into the new one before it opens. If a new Radian checks itself in another way, `radianpatch update-radian` still works: it puts the original back, opens it, and patches again once Radian has updated.
- **The access check is off limits.** Whether someone has access to Radian is checked separately. Don't touch it.

## Adding a tweak

`make patch NAME=HideFooButton` starts one in `src/dylib/Patches`. It then has a switch in Settings, a place in `radiantweaks list` and in the tests.

- To hide something, set `.hides` to its view class. To find that, run `defaults write com.radiantweaks devTools -bool YES`, reopen Radian and choose **Help > RadianTweaks: Copy View Tree**.
- `.section` is the page it's on: **Sidebar**, **Tabs & Gestures**, **Search**, **Websites** or **Agents**. Give it an `.order` between those of its neighbors there. A new section also needs an icon, in `Category` in `Settings/Page.swift`.
- Give it an icon in the style of Radian's own. `.color` goes by topic, and `.glyph` is SVG on a 44 by 44 grid: white 3 wide rounded lines, at least 6 from the edge, with what's around the main shape at 50 to 60% opacity. Never fade the main shape itself, except under a slash. `Settings/Icons.swift` draws the rest. `scripts/inspect icons Tweaks` takes a picture of the page.
- For an option of another tweak, set `.partOf` to that tweak's key. They share a card. Options have no icon, like Radian's.
- If another tweak leaves it nothing to do, set `.pointlessWith` to that tweak's key. Its switch is then greyed out while the other one is on.
- For anything else, add hooks with `RTHook` in `.install`, change open windows in `.apply`, and list the classes it needs in `.classes`. If it needs something that isn't a class, check for that in `.available`. Give it a `.verify` that looks at Radian's views, not at your own hooks.
- To change a value Radian passes to its SwiftUI views, use `RTChangeEnvironment`. `Updates.m` does. To replace a macOS function Radian calls, use `RTReplaceFunction`.
- To run a script in web pages, use `RTInstallPageScript`. `Passkeys` and `Passwords` do. Pages can send it anything, so check what arrives, and ask `findOrigin:` or `findURL:` which site it's from. Never send `Runtime.enable`: sites can tell, and some captchas turn people away for it.
- Everything must build with Apple's Command Line Tools alone (no full Xcode). Avoid Xcode-only Swift macros like `@State` (use `private typealias Stored = State` and `@Stored`), `@Generable`, and `@Guide`. CI builds with `DEVELOPER_DIR=/Library/Developer/CommandLineTools` to enforce this.
- Radian's class names go in `StdPatch/Radian.h`.

## Pull requests

Open one pull request per tweak, so each can be reviewed, tried and merged without waiting for the others. A tweak's own options belong in the same one, and so do changes to shared code that only it needs. Fixes to different tweaks go in separate ones too.

In your first one, add yourself to `Settings/Contributors.swift`, with a picture in the folder next to it. The Tweaks page then thanks you.

## The command line

`radian-cli` is the `radian` command, in TypeScript. `scripts/get-bun` downloads the version of [Bun](https://bun.sh) that `make` builds it with, into `build/bun`. In Radian, `Patches/CommandLine` answers it. It has two parts:

- `Control.m` is a socket file only you can open. It lists and changes tabs, folders and spaces, and gives out the port and token of the other part. A method is one `RTAddMethod`.
- `DevTools.m` is a DevTools connection over `StdPatch/CEF.h`. It doesn't use Radian's own remote debugging, which asks for permission each time, and it never shows a program a private window.

`Agents.m` is the option that keeps agents to their own tabs. Anything new that programs can see or change has to go through `RTTabsForAgents` and `RTSavedForAgents`, or refuse with `agents_apart`.

`tests/command-line.sh` tests both ends. To bring over a fix from [Ardia's tool](https://github.com/ardia-browser/plugins), compare it with the commit in `radian-cli/README.md`. The tool is Apache licensed. The Ardia browser is GPL, so don't copy its code.

## Testing

Nothing here touches your own Radian. Tests use a separate copy in `build/test`, and only one is open at a time. It stays behind your desktop, except in `tests/passkeys.sh`, which needs it in front for a few seconds.

- `make check` runs without Radian. It tests the patcher on a stand-in app.
- `make test` tries every tweak, alone and in pairs, in the copy. It also uses the `radian` command on test pages, signs in to a test page with a stand-in for Safari, and has Radian's installer update a stand-in app with tweaks in it.
- `scripts/test-copy --open` opens the copy to try things yourself.
- `scripts/inspect page Tweaks Sidebar "Hide Add Tab Button"` presses things in Settings and saves pictures of the result.

## Releasing

When a new Radian is out, run `make test` with it and put its version in `tested-with`. People on an older Radian then see that there's a new one.

Then tag it: `git tag v0.1.0 && git push origin main v0.1.0`. GitHub checks and builds it, and leaves a draft release. Publish the draft to offer it to everyone. GitHub's machines don't have Radian, so `make test` only runs on your Mac.

Commits look like `fix(dylib): keep the button hidden after a resize`. Never commit anything from inside Radian.
