# blip

<img src="blip.png" alt="blip app icon" width="128" height="128">

blip is a macOS launcher for installed apps. Search expands from the notch on the display under your pointer, or from the top center on displays without a notch. You can start typing immediately. Up to three matches appear below the search field.

## Try it

1. Download `blip-macOS-arm64.zip` from the [latest release](https://github.com/bgar324/blip/releases/latest) on an Apple silicon Mac with macOS 13 or later.
2. Unzip it, move `blip.app` to `/Applications`, then open it. It starts without a Dock icon or window.
3. Press ⌘Space, type part of an app name, then press Return. Use ↑ and ↓ to select another match or Escape to dismiss.

The release is not notarized. If macOS blocks the first launch, go to **System Settings → Privacy & Security**, click **Open Anyway** for blip, and confirm.

If Spotlight or another launcher owns ⌘Space, turn off its shortcut and restart blip. Spotlight's shortcut is under **System Settings → Keyboard → Keyboard Shortcuts → Spotlight**. blip tries ⌥Space if it can't register ⌘Space. Double-click the app again to open the search field without a shortcut. To quit, open the search field and press ⌘Q, or type `Quit blip` and press Return.

When opened from `/Applications` or `~/Applications`, blip registers as a login item. To turn this off, use **System Settings → General → Login Items & Extensions**. For a trial that won't register a login item, open the app from Downloads instead.

## Ranking

Exact names beat name prefixes, then word prefixes, substrings, and fuzzy matches. Within a match tier, blip favors apps you've opened with that same query. For equally strong matches, installed apps come before system apps, then nested apps, then Utilities. Shorter names win remaining ties, followed by alphabetical order.

blip stores the normalized query and app path for the last 256 successful launches locally in macOS preferences. Only the last eight choices for the current query affect ranking. To reset learning, quit blip and run `defaults delete app.blip.launcher recentLaunches`.

## Build and check

Run `./build.sh` to build a ZIP for this Mac's architecture. Run `./build.sh --verify` for the native UI smoke check, fuzzy-search timing, and screenshots in `dist/`. The app is ad hoc signed for local trials, not notarized.

blip scans `/Applications`, `~/Applications`, and `/System/Applications`, including `Utilities` and other subfolders. It also includes Finder and Safari, and shows one result per display name. Search uses names and icons cached in memory. blip watches writable app folders for changes and doesn't poll or make network requests.
