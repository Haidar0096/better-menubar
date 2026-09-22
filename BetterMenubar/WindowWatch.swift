import Cocoa

/// Reads the on-screen window list to tell when a menu or popover opened from the menu
/// bar is still up, so the bar is never taken back from under the user.
///
/// Adapted from baaar (Apache-2.0).
enum WindowWatch {
    static func ids() -> Set<CGWindowID> {
        Set(windows().compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    }

    /// Windows that were not there at `baseline` and hang from the top of a screen.
    ///
    /// The owner is not checked: an item's menu often belongs to a helper process.
    static func newPopups(since baseline: Set<CGWindowID>) -> [CGWindowID] {
        let cursorLevel = Int(CGWindowLevelForKey(.cursorWindow))
        let reach = menuBarHeight + 120
        return windows().compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID, !baseline.contains(id),
                  let layer = info[kCGWindowLayer as String] as? Int, layer > 0, layer < cursorLevel,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ProcessInfo.processInfo.processIdentifier,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo),
                  bounds.height > 20, bounds.minY <= reach
            else { return nil }
            return id
        }
    }

    static var menuBarHeight: CGFloat {
        guard let screen = NSScreen.main else { return 38 }
        return max(screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
    }

    private static func windows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }
}
