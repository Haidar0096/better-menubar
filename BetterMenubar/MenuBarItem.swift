import Cocoa
import ApplicationServices

// MARK: - AXElement

/// An `AXUIElement` that can cross threads.
///
/// Accessibility references are immutable and the AX API is safe to call from any
/// thread, so passing one to a background scan or press is sound.
nonisolated struct AXElement: @unchecked Sendable {
    let raw: AXUIElement
}

// MARK: - MenuBarItem

/// A status item read from some app's `AXExtrasMenuBar`.
///
/// macOS 27 draws the whole menu bar into one window, so status items no longer
/// have windows of their own and there is no `CGWindowID` to key them by.
/// Accessibility is the only list of them, and `id` replaces the window ID.
struct MenuBarItem: Identifiable, Sendable {
    nonisolated static let menuBarAgent = "com.apple.MenuBarAgent"

    /// Stable across scans: the owner plus the item's `AXIdentifier`, or its index in the owner.
    let id: String
    let element: AXElement
    let ownerPID: pid_t
    let bundleIdentifier: String?
    let ownerName: String
    /// The item's title or description, if it has one. Changes with state, so never part of `id`.
    let title: String?
    /// `AXIdentifier`, e.g. `com.apple.menuextra.clock` for Apple's items.
    let identifier: String?
    /// Frame in global screen coordinates with a top-left origin, as AX reports it.
    ///
    /// Items macOS is not drawing keep reporting the stale frame they last had.
    let frame: CGRect?
    let isPressable: Bool
    let isOwn: Bool

    nonisolated var owningApplication: NSRunningApplication? {
        NSRunningApplication(processIdentifier: ownerPID)
    }

    var displayName: String {
        guard let title, !title.isEmpty, title != ownerName else { return ownerName }
        // Apple's extras run in helper processes with names like "WeatherMenu"; their label reads better.
        if bundleIdentifier?.hasPrefix("com.apple.") == true { return title }
        return ownerName
    }

    /// Items the popup lists and opens: every pressable item that is not ours.
    var isManageable: Bool {
        isPressable && !isOwn
    }
}

// MARK: - OverflowButton

/// macOS 27's own "Show Hidden Menu Bar Items" button, present while items overflow.
///
/// Expanding it is the only way to make macOS draw the items it hides, which is the
/// only way to picture them live.
struct OverflowButton: Sendable {
    let element: AXElement
    let frame: CGRect?
    let role: String?
    let identifier: String?
    let actions: [String]

    /// Whether macOS exposes a press on it. Checked every time: nothing here is documented.
    var isPressable: Bool {
        actions.contains(kAXPressAction as String)
    }
}

// MARK: - MenuBarSnapshot

/// One pass over the menu bar.
struct MenuBarSnapshot: Sendable {
    var items: [MenuBarItem] = []
    var overflowButton: OverflowButton?
    /// The apps that answered this scan at all, by bundle identifier, or by pid where an
    /// app has none. An app that never answers has not said its items left the bar; it
    /// has said nothing.
    var answered: Set<String> = []
    var takenAt = Date()

    var overflowButtonFrame: CGRect? { overflowButton?.frame }

    func item(id: String) -> MenuBarItem? {
        items.first { $0.id == id }
    }

    /// Whether the item is really drawn where AX says it is.
    func isOnScreen(_ item: MenuBarItem) -> Bool {
        occlusion(of: item) == nil
    }

    /// Why macOS is not drawing the item, or nil when it is.
    ///
    /// Items macOS hides (overflowed, or off the end of the bar next to the notch)
    /// keep the stale frame they last had, which piles up on the overflow button or
    /// on the items drawn now, so overlaps give them away.
    ///
    /// Apple's own items, the ones MenuBarAgent draws, are never called hidden while they
    /// have a frame. macOS lays them out first and always finds room for them, and every
    /// stale frame belongs to where some other app's item was last drawn, so where one of
    /// those overlaps one of Apple's it is the other app's frame that is out of date.
    ///
    /// The space between two of Apple's items is not free room either. Accessibility
    /// reports their frames as the glyph without its padding, and macOS keeps them 16
    /// points apart, so an item parked in that space is one macOS is not drawing. Their
    /// frames are widened by 8 points on each side before that test. Proved on macOS 27.0
    /// from an item of 24 points reported at x=1016 while displays ended at 1017 and
    /// AirDrop began at 1034, with no such icon on the screen.
    func occlusion(of item: MenuBarItem) -> String? {
        guard let rawFrame = item.frame, rawFrame.width > 0, rawFrame.height > 0 else { return "no frame" }
        if item.bundleIdentifier == MenuBarItem.menuBarAgent { return nil }
        // Neighbouring items legitimately overlap by a couple of points.
        let frame = rawFrame.insetBy(dx: Self.slack(for: rawFrame), dy: 1)
        if let overflowButtonFrame {
            if frame.intersects(overflowButtonFrame) { return "behind the overflow button" }
            // macOS draws the items that fit to the right of its overflow button, so a
            // frame to the left of it is a stale one, even where it overlaps nothing.
            if rawFrame.minX < overflowButtonFrame.minX, abs(rawFrame.midY - overflowButtonFrame.midY) < overflowButtonFrame.height {
                return "left of the overflow button"
            }
        }
        // Apple's items hold their ground on either side, their padding included.
        let inApplePadding = items.first { other in
            guard other.id != item.id, other.bundleIdentifier == MenuBarItem.menuBarAgent,
                  let otherFrame = other.frame, otherFrame.width > 0 else { return false }
            return frame.intersects(otherFrame.insetBy(dx: -Self.appleItemPadding, dy: 0))
        }
        if let inApplePadding { return "in the padding of \(inApplePadding.id)" }
        // Items macOS is not drawing pile up to the left of the ones it draws, so of two
        // overlapping items the left one is the one with the stale frame.
        let overlapped = items.first { other in
            guard other.id != item.id, other.isPressable, let otherFrame = other.frame, otherFrame.width > 0,
                  otherFrame.minX > rawFrame.minX else { return false }
            return frame.intersects(otherFrame.insetBy(dx: Self.slack(for: otherFrame), dy: 1))
        }
        return overlapped.map { "under \($0.id)" }
    }

    var hiddenItems: [MenuBarItem] {
        items.filter { $0.isManageable && !isOnScreen($0) }
    }

    var visibleItems: [MenuBarItem] {
        items.filter { $0.isManageable && isOnScreen($0) }
    }

    private static func slack(for frame: CGRect) -> CGFloat {
        min(5, frame.width / 4)
    }

    /// Half the space macOS keeps between two of Apple's items, measured on macOS 27.0.
    /// Their reported frames stop at the glyph, so this is the padding either side of it.
    private static let appleItemPadding: CGFloat = 8

    /// The same frame in AppKit coordinates, for diagnostics: AX frames are global with
    /// a top-left origin, screen frames are bottom-left.
    static func flipped(_ frame: CGRect) -> CGRect {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return frame }
        return CGRect(x: frame.origin.x, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }
}
