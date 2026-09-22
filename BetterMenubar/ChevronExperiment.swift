import Cocoa

/// Experiments run from the command line, each filmed from outside.
@MainActor
enum ChevronExperiment {
    /// Presses macOS's own overflow button and logs the bar for a few seconds after.
    static func run() async {
        var lines: [String] = ["chevron experiment \(Date())"]
        let scan = await ItemScanner.scan(ItemScanner.allApps(), speed: .settling)
        guard let button = scan.overflowButton else {
            lines.append("no overflow button in the bar")
            write(lines, to: "chevron.txt")
            return
        }
        lines.append("button frame=\(MenuBarManager.describe(button.frame)) id=\(button.identifier ?? "-") actions=\(button.actions)")
        // The button has no Accessibility action, so a click is delivered to the menu
        // bar service alone: the pointer on screen does not move.
        guard let frame = button.frame,
              let agent = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == MenuBarItem.menuBarAgent }) else {
            lines.append("no frame or no agent")
            write(lines, to: "chevron.txt")
            return
        }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        let t0 = Date.now
        let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)
        let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
        down?.postToPid(agent.processIdentifier)
        try? await Task.sleep(for: .milliseconds(60))
        up?.postToPid(agent.processIdentifier)
        lines.append(String(format: "click sent to pid %d at %@ in %.3f s", agent.processIdentifier, "\(point)", Date.now.timeIntervalSince(t0)))
        try? await Task.sleep(for: .seconds(8))
        write(lines, to: "chevron.txt")
    }

    /// Puts one page up with the restriction and reads nothing while it is up, so the
    /// film shows what macOS does on its own; then gives the bar back.
    static func swapWithoutScanning() async {
        var lines: [String] = ["swap experiment \(Date())"]
        let scan = await ItemScanner.scan(ItemScanner.allApps(), speed: .settling)
        var width: CGFloat = 0
        var bundles: Set<String> = []
        for item in scan.hiddenItems.sorted(by: { $0.ownerName < $1.ownerName }) {
            guard let bundle = item.bundleIdentifier, let w = item.frame?.width, w < 60 else { continue }
            guard width + w < 150 else { break }
            width += w
            bundles.insert(bundle)
        }
        lines.append("page: \(bundles.sorted()) width=\(width)")
        let restriction = VisibilityRestriction()
        let t0 = Date.now
        restriction.apply(bundles: bundles, appleItems: VisibilityRestriction.appleItems)
        lines.append(String(format: "applied in %.3f s", Date.now.timeIntervalSince(t0)))
        try? await Task.sleep(for: .seconds(6))
        lines.append("confirmed=\(restriction.isConfirmed) latency=\(restriction.confirmLatency ?? -1) error=\(restriction.lastError ?? "-")")
        restriction.release()
        lines.append(String(format: "released at +%.2f s", Date.now.timeIntervalSince(t0)))
        try? await Task.sleep(for: .seconds(6))
        write(lines, to: "swap.txt")
    }

    /// Puts a page up one app at a time, a moment apart, to see whether macOS animates
    /// each step; then gives the bar back.
    static func swapStaggered() async {
        var lines: [String] = ["staggered experiment \(Date())"]
        let scan = await ItemScanner.scan(ItemScanner.allApps(), speed: .settling)
        var width: CGFloat = 0
        var bundles: [String] = []
        for item in scan.hiddenItems.sorted(by: { $0.ownerName < $1.ownerName }) {
            guard let bundle = item.bundleIdentifier, let w = item.frame?.width, w < 60, !bundles.contains(bundle) else { continue }
            guard width + w < 150 else { break }
            width += w
            bundles.append(bundle)
        }
        lines.append("page: \(bundles) width=\(width)")
        let restriction = VisibilityRestriction()
        let t0 = Date.now
        for count in 1...bundles.count {
            restriction.apply(bundles: Set(bundles.prefix(count)), appleItems: VisibilityRestriction.appleItems)
            lines.append(String(format: "+%.3f s applied %d apps", Date.now.timeIntervalSince(t0), count))
            try? await Task.sleep(for: .milliseconds(150))
        }
        try? await Task.sleep(for: .seconds(5))
        lines.append("confirmed=\(restriction.isConfirmed) error=\(restriction.lastError ?? "-")")
        restriction.release()
        lines.append(String(format: "released at +%.2f s", Date.now.timeIntervalSince(t0)))
        try? await Task.sleep(for: .seconds(5))
        write(lines, to: "staggered.txt")
    }

    private static func write(_ lines: [String], to name: String) {
        let url = Diagnostics.directory.appending(path: name)
        try? FileManager.default.createDirectory(at: Diagnostics.directory, withIntermediateDirectories: true)
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
