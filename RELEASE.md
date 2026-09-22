# Release Process

## Prerequisites

- Xcode 26.3+ installed
- All code changes committed

## Pre-Release Checks

1. Build in Debug and verify zero warnings/errors:
   ```
   xcodebuild -scheme BetterMenubar -configuration Debug build 2>&1 | grep -E "error:|warning:" | grep -v "Metadata extraction skipped"
   ```
2. Build in Release and verify zero warnings/errors:
   ```
   xcodebuild -scheme BetterMenubar -configuration Release build 2>&1 | grep -E "error:|warning:" | grep -v "Metadata extraction skipped"
   ```
3. Run the app and smoke-test:
   - "..." icon appears in menu bar
   - Click "..." with items hidden by macOS: within about a second the first page of
     hidden items slides into the real menu bar as real, live, clickable icons;
     Apple's own battery, Bluetooth, clock, displays, volume, Wi-Fi and Control Center
     stay exactly where they are and never flicker; every other icon that was drawn —
     Apple's helpers such as the input menu and Siri, and the other apps' icons —
     steps aside. AirDrop and the audio pill leave whatever is asked, and come back a
     few seconds after the bar does; macOS gives no way to keep them
   - Click one of the icons that came in: its menu opens under it, as it would normally
   - The icon says what the next click does: "<<" while a further page is waiting,
     "X" when the next click gives the bar back
   - Click "<<": the next page comes in at once. Click "X": the bar goes back at once.
     Clicking faster than the bar answers never loses a click
   - Apple's own items never step aside, on any page. An app whose icons are too wide
     to fit beside them is left out of the pages, and the first click says so under
     "...": "Too wide to fit beside Apple's icons: " and the app's name. When every
     hidden app is too wide, that message is all the click shows and the bar stays as
     it is
   - Move the pointer away from the menu bar: after about 3 seconds the bar goes back
     to normal on its own (it never goes back while a menu or popover it opened is
     still open)
   - The bar also goes back on a space change, on sleep, on a screen change, two
     minutes after a page went up whatever happens, and on quit or crash
   - Click "..." with nothing hidden: it says "No hidden items"
   - Right-click "..." shows context menu with Launch at Login and Quit
   - Quit BetterMenubar while a page is up: the bar returns to normal
4. Check what the app sees:
   ```
   open -n /Applications/BetterMenubar.app --args --diagnose
   cat ~/Library/Logs/BetterMenubar/diagnostics.txt
   ```
   It lists the permission, whether the private visibility restriction is available,
   every Accessibility menu bar item with its frame and whether it is hidden, three
   swap runs with a PASS line each (what was hidden, what the swap drew, what a further
   page would show, and whether the bar came back to exactly what it was), and one run
   that checks the bar goes back by itself. It swaps the real menu bar for about two
   minutes, and the bar needs up to 20 seconds to look normal again after each swap.

## Build Release

```bash
cd /Users/haidarmehsen/dev/personal/projects/projects/better_menubar/BetterMenubar
xcodebuild -scheme BetterMenubar -configuration Release build
```

## Install

```bash
# Find the built .app
APP_PATH=$(xcodebuild -scheme BetterMenubar -configuration Release -showBuildSettings 2>/dev/null | grep " BUILT_PRODUCTS_DIR" | awk '{print $3}')/BetterMenubar.app

# Quit running instance if any
pkill -f BetterMenubar 2>/dev/null; sleep 1

# Remove old app first (cp -R doesn't reliably overwrite .app bundles)
rm -rf /Applications/BetterMenubar.app

# Copy to Applications
cp -R "$APP_PATH" /Applications/BetterMenubar.app
```

## Post-Install

- Launch from `/Applications/BetterMenubar.app`
- Grant Accessibility permission when prompted (required; nothing else is needed)
- "..." icon should appear in menu bar
