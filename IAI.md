# BetterMenubar

A lightweight macOS menu bar manager. Shows a "..." icon in the menu bar; clicking it opens a popup displaying all hidden menu bar icons in a wrapping grid. Click any icon to activate it (left or right click forwarded). Cmd+Click to move items in/out of the hidden zone.

Think Windows system tray overflow — but for macOS.

## Tech Stack

- **Platform:** macOS only (native Swift/SwiftUI + AppKit)
- **Target:** macOS 26.2+ (Tahoe)
- **Architecture:** Menu-bar-only app (LSUIElement, no dock icon)

## Key Technical Details

- Uses private CGS APIs (`@_silgen_name`) for menu bar item discovery — no public API exists
- Menu bar items identified by `kCGStatusWindowLevel` window layer
- Image capture via deprecated `CGWindowListCreateImageFromArray` (only option for offscreen items)
- Click forwarding via synthetic `CGEvent` posted to session event tap
- Item movement via synthetic Cmd+drag events
- NSPanel popup (non-activating, floating, borderless)

## Permissions Required

- **Accessibility** (mandatory): Item detection and synthetic event posting
- **Screen Recording** (mandatory): Capturing menu bar item images

## Reference

- Ice (https://github.com/jordanbaird/Ice) — studied for techniques, not code (GPL-3.0)
- Research outputs in `iai_scratchpad/tmp/bettermenubar-build/research/`
