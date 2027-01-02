# RadianTweaks

Small tweaks for [Radian](https://radian.to), with a page of their own in its settings.

Unofficial, and not affiliated with Lustral Studio. Needs Apple silicon and macOS 27.

## Install

1. Install Radian and open it once.
2. Open **Terminal** (press ⌘Space and type its name), paste this and press Return:

   ```sh
   curl -fsSL https://raw.githubusercontent.com/super-original/RadianTweaks/main/get.sh | sh
   ```

Radian closes and opens again on its new Tweaks page, in **Radian > Settings > Tweaks**. Every tweak starts off.

macOS can stop you at two points:

- **“Possible malware, Paste blocked”** comes up for any command if you don't use Terminal much. It's a good warning to take seriously: [this is what the command runs](get.sh). If you trust it, choose **Paste Anyway**.
- **Terminal would like to modify apps on your Mac.** Allow it, since that's how the tweaks get into Radian. If you said no, turn Terminal on in **System Settings > Privacy & Security > App Management**.

To remove everything, choose **Remove RadianTweaks** at the bottom of the Tweaks page.

## Liquid Swipe Navigation

Turn on **Liquid Swipe Navigation** in **Tweaks → Tabs & Gestures**. Swipe back or forward and the arrow stretches out from the edge of the page. Release when it comes free to navigate, or slide back to cancel. Radian controls the threshold and trackpad feedback. With Reduce Motion on, Radian keeps its usual indicator.

## Tab Hover Previews

Turn on **Tab Hover Previews** in **Tweaks → Tabs & Gestures**. Choose which details to show when you pause over a tab. The thumbnail comes from Radian’s last snapshot, so tabs that are on screen don’t have one. Hovering keeps sleeping tabs asleep. With **Window Bezel** enabled, the thumbnail has a small inset. Otherwise it reaches the top and sides of the preview.

**Estimated memory** shows the main renderer’s footprint from CEF’s task manager. It can include shared work or leave out other processes. Missing details are omitted. If none of the selected details are available, the preview stays hidden.

## Icon Picker

Turn on **Icon Picker** in **Tweaks → Tabs & Gestures**. Right-click a tab and choose **Change Icon…**, or Option-click a tab or folder in the sidebar. You can also right-click a folder and click the icon beside its name. Search for an icon or browse by category, then click one to use it.

Click the color circle to pick a color. Folders keep their original shape and shading. Choose **Folder only** to keep the color and remove the symbol. The star saves or removes a favorite. You can keep up to five. **Apply** saves the color, and **Restore** brings back the original icon. Choices stay on this Mac.

## Smart Search Shortcuts

Turn on **Smart Search Shortcuts** in **Tweaks → Search**. For a site named **YouTube**, try `y`, `yo` or `yt`, then press **Tab** and type your query. The editor shows which shortcuts are available. Radian’s Tab activation must be on. A space after a suggested shortcut keeps ordinary typing intact.

Suggestions use the first one or two characters and the initials. They are computed locally from configured sites. Radian’s own matches come first, followed by saved shortcuts. If two sites suggest the same word, neither claims it.

To choose your own words, open **Search → Website Search** with a browser window open. Add or edit a site and separate shortcuts with commas, like `youtube, video, yt`. Edit the list to change or remove a word. Radian keeps the first shortcut. The others are stored locally by site ID, ignore case and follow Radian’s Tab and Space preferences while the tweak is on.

## Search Router

Search Router starts off. Turn it on in **Tweaks → Search** to send a query to AI with `!ai` or **Option-Return**. Choose a provider from the **AI Search** dropdown: **ChatGPT** (default), **Gemini**, **Claude**, or **Perplexity**.

The separate **Route Questions Automatically** toggle starts off. When enabled, [Swift Search Router 0.2.1](https://github.com/manavo-o/swift-search-router/tree/0.2.1) handles English queries and common typos locally on your Mac. It can misclassify queries. Use **Shift-Return** or `!g` to bypass it and search normally.

ChatGPT, Gemini, and Claude open their regular homepage with a one-time ID that the script strips from the address bar, select web search (and Instant on ChatGPT when available), clear a restored draft (with a **Copy previous draft** button), and send only when the account and composer stay unchanged with no attachments. Perplexity receives queries via URL, which may appear in history. Private windows are excluded.

## Ask This Page

Turn on **Ask This Page** in **Tweaks → Search**. Press **⌘F** and type a question. When Find finishes with no matches, **Ask** replaces the “No matches” badge and arrows to give you more typing room. You can keep typing without searching the page again. Change or delete the original unmatched text to resume Find. Click Ask or press Return to ask Apple Intelligence on your Mac. If there are matches, Return still steps through them.

A short answer comes out from under the find bar, with the exact quote it’s from. Click the quote to go to it on the page. Edit the question to start over or press Escape to close Find. The tweak reads the page only when you ask. It can read the page title, selected text, the current heading, rendered text, image descriptions and visible same-origin frames, up to two million characters. It doesn’t analyze image pixels. For long pages it selects passages that fit the model’s context window, so it can miss details. Check the source before relying on an answer.

## Passkeys

Apple only lets browsers it has approved use passkeys, and Radian isn't one yet. With **Passkeys** on, a small Safari window asks for them instead, with your passkeys from Apple Passwords. If Safari wasn't open, it closes again afterwards.

It needs two things turned on, and tells you if one is missing:

- **Allow JavaScript from Apple Events**, in Safari's settings under **Developer**. That tab shows up after you turn on **Advanced > Show features for web developers**. Any app you allow to control Safari can then run scripts on its pages.
- Permission to control Safari, which macOS asks for the first time. It calls RadianTweaks `safari-passkey`. If you said no, turn it on in **System Settings > Privacy & Security > Automation**.

Suggesting passkeys while you type in a field, and passkeys in a frame inside another site, don't work. If you have an extension that does the same thing, turn it off.

## Passwords

Apple only shares passwords with browsers it has approved, and Radian isn't one yet. With **Passwords** on, RadianTweaks asks through one that is: whichever of Chrome, Edge, Brave, Vivaldi, Helium, Chromium (ungoogled), Firefox, Zen, LibreWolf and Waterfox you have installed. It runs a copy of it without a window, with a profile of its own, so your own browser and its data aren't touched. The copy takes no space until that browser updates.

Click a login or verification code field and choose **iCloud Passwords** to start the background browser. Enter the 6-digit code macOS shows you. By default, the browser stays open until you quit Radian or turn **Passwords** off. It uses about 200 to 300 MB of memory.

Turn on **Disconnect After 1 Minute of Inactivity** to free that memory between logins. The browser quits a minute after you last use Passwords. The next time you choose **iCloud Passwords**, it starts again and macOS asks for a new code.

Turn on **Enter Verification Code Automatically** to let Radian read the 6-digit code from Apple's verification window and submit it on your behalf. It is off by default, asks for your explicit confirmation when turned on, and requires granting Radian Accessibility permission in **System Settings > Privacy & Security > Accessibility**. Pairing it with **Disconnect After 1 Minute of Inactivity** avoids keeping a background browser running between logins without having to retype codes. If Accessibility permission is missing or reading the code fails, Radian falls back to the manual code prompt.

The menu isn't part of the page, so sites never see what's in it, and programs that use the `radian` command can't fill a password. They can read one you've filled in, like anything else on a page. Logins in private windows are never saved.

## Screen Time

With **Screen Time** on, the sites you visit count in **System Settings > Screen Time**, like Safari's do. A site you set a limit for there is covered when its time is up, and its sound stops. A site you block there is covered right away.

If you share Screen Time across devices, your other ones show these sites too. Clearing Radian's history also clears them. Private windows are never counted, and limits don't apply in them, but blocked sites stay blocked.

## Command Line

With **Command Line** on, agents and scripts on your Mac can use Radian with the `radian` command: read and fill in pages in background tabs, with the sites you're signed in to, and organize tabs, folders and spaces.

```sh
radian open example.com --read
radian tabs
radian skills install   # teaches your agents the command
radian --help
```

It's a trimmed copy of [Ardia's command line tool](https://github.com/ardia-browser/plugins), made to work with Radian. Some things have other names: a group is a folder of saved tabs, and a profile is a space.

While it's on, any program running as you can see and change every page you're signed in to. Web pages, other people on your Mac and other computers can't get in, and private windows are left out.

**Keep Agents in Their Own Folder** limits that to tabs agents opened. Those go in an Agents folder, and closed ones don't pile up in it. Your other tabs, history and pinned tabs, and Radian's menus are off limits. Drag a tab out of the folder to keep it for yourself. It stops agents that use the `radian` command from getting into your tabs, but their own tabs are signed in to the same sites, and it's no protection from a malicious program on your Mac.

## The `radiantweaks` command

The same switches, for your terminal. Changes show up in Radian straight away. If it isn't found, add `~/.local/bin` to your `PATH`.

| Command | What it does |
|---|---|
| `radiantweaks list` | Shows the tweaks and which are on |
| `radiantweaks on "Hide Add Tab Button"` | Turns tweaks on. `off` and `toggle` work the same way |
| `radiantweaks pause`, `resume` | Turns every tweak off, and back on |
| `radiantweaks export tweaks.json`, `import` | Saves which tweaks are on, and loads them again |
| `radiantweaks status`, `doctor` | Shows what's installed, and fixes it |
| `radiantweaks update` | Installs the latest RadianTweaks |
| `radiantweaks update-radian` | Updates Radian |
| `radiantweaks restore` | Puts the original Radian back. `--purge` deletes RadianTweaks too |

## Updating

**Radian** updates like it always does, and the tweaks are in the new version when it opens. If a future Radian can't update with tweaks in it, **Settings > Tweaks** has a button that opens the original to update, then puts the tweaks back.

**RadianTweaks** updates by itself when Radian quits. To get a new one right away, use **Check Now** in **Settings > Tweaks**. To turn automatic updates off, use **Update RadianTweaks Automatically** there.

## If something goes wrong

If Radian crashes twice in a row, the next launch has every tweak off. Turn them back on in **Settings > Tweaks**. If it still crashes, RadianTweaks leaves itself out completely.

If an update changes something a tweak needs, that tweak turns itself off and says so in Settings.

If the Tweaks page is gone, run the line from [Install](#install) again. Your choices are kept.

## Building it yourself

This needs Apple's developer tools (`xcode-select --install`), and [Rust](https://rustup.rs) for the `radiantweaks` command:

```sh
git clone https://github.com/super-original/RadianTweaks.git
cd RadianTweaks
./install.sh
```

Then quit and reopen Radian. It doesn't update by itself this way: run `git pull && ./install.sh` in that folder, or the line from [Install](#install) to switch to releases.

## What it changes

Radian's copy of the Sparkle framework gets one extra line that loads the add-on, and a signature made on your Mac. Radian's own executable isn't touched, so your access and iCloud keep working. The original framework, the add-on and a log are in `~/Library/Application Support/RadianTweaks`.

The add-on runs inside your browser with everything Radian is allowed to do, like using your camera, microphone and iCloud. Any software running as you could replace it. Only install it if you're fine with that.

## License

[MIT](LICENSE). The `radian` command is a changed copy of Ardia's, under the [Apache License 2.0](radian-cli/LICENSE). [Its readme](radian-cli/README.md) lists the changes and the other software in it. How **Passwords** pairs with Apple's helper comes from [iCloud Passwords for Firefox](https://github.com/au2001/icloud-passwords-firefox), also under the [Apache License 2.0](src/passwords/extension/LICENSE).

The [Dooicons](https://dooicons.vercel.app/) Stroke icons are included under the [MIT license](src/dylib/Patches/IconPicker/LICENSE.txt).
