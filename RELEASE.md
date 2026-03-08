# Release Process

## Prerequisites

- Xcode 26.3+ installed
- All code changes committed

## Pre-Release Checks

1. Build in Debug and verify zero warnings/errors:
   ```
   xcodebuild -scheme BetterMenubar -configuration Debug build 2>&1 | grep -E "error:|warning:" | grep -v "Metadata extraction skipped"
   ```
2. Run the app and smoke-test:
   - "..." icon appears in menu bar
   - Click "..." hides menu bar items and opens popup
   - Click outside popup dismisses it and items reappear
   - Click an item in popup activates it (left-click forwarding)
   - Right-click "..." shows context menu with Quit
   - Repeat cycle works (click "..." multiple times)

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
- Grant Accessibility permission when prompted (required)
- Grant Screen Recording permission when prompted (required)
- "..." icon should appear in menu bar
