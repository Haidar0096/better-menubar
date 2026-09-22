import Cocoa

/// Writes what BetterMenubar sees to ~/Library/Logs/BetterMenubar, because
/// Accessibility cannot be tested from a terminal.
///
/// The run puts every page up in turn and reports what macOS drew for it, gives the bar
/// back and waits for it to look as it did, then puts one page up and leaves it alone to
/// prove the bar goes back by itself. Nothing here fakes a click or moves the pointer.
@MainActor
enum Diagnostics {
    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Logs/BetterMenubar", directoryHint: .isDirectory)
    }

    static func run() async -> URL {
        var lines: [String] = []
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        lines.append("BetterMenubar \(version) self-check \(Date())")
        lines.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("accessibility=\(AXIsProcessTrusted()) visibilityRestriction=\(VisibilityRestriction.isAvailable)")
        for screen in NSScreen.screens {
            let area = screen.auxiliaryTopRightArea
            let areaText = area.map { String(format: "x=%.0f width=%.0f", $0.minX, $0.width) } ?? "none (no notch)"
            lines.append("screen \(screen.localizedName) frame=\(screen.frame) visible=\(screen.visibleFrame) rightOfNotch=\(areaText)")
        }

        let manager = MenuBarManager()
        manager.startPeriodicRefresh()

        // Timed once the bar has settled, so the quick scan is asking the registry of
        // apps that own items rather than the empty one it starts with.
        let settled = await manager.waitForNormalBar(timeout: 40)
        let full = await manager.scanNow(full: true)
        lines.append(String(format: "one full scan: %.2f s, %d apps asked, %d items",
                            full.seconds, full.apps, full.snapshot.items.count))
        let quick = await manager.scanNow(full: false)
        lines.append(String(format: "one quick scan: %.2f s, %d apps asked, %d items",
                            quick.seconds, quick.apps, quick.snapshot.items.count))

        lines.append("")
        lines.append("== the normal bar (settled=\(settled))")
        if !settled {
            lines.append("   why not: \(manager.settleReport)")
        }
        lines += normalBarLines(manager).map { "   \($0)" }

        lines.append("")
        lines.append("== the room")
        if let room = manager.roomNow() {
            lines.append(String(format: "   area=%.0f stay=%.0f room=%.0f", room.area, room.stay, room.room))
        } else {
            lines.append("   no trusted reading of the normal bar yet")
        }

        lines.append("")
        lines += await pagesRun(manager)

        lines.append("")
        lines.append("== the bar going back by itself")
        lines += (await revertRun(manager)).map { "   \($0)" }

        lines.append("")
        lines.append("== interruptions macOS posted during this run")
        lines += manager.interruptions.isEmpty ? ["   none"] : manager.interruptions.map { "   \($0)" }

        lines.append("")
        lines.append(String(format: "CPU time this process used across the whole self-check: %.2f s", processCPUSeconds()))

        let url = directory.appending(path: "diagnostics.txt")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? lines.joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: - Private

    /// Every page in turn, with what macOS drew for it, then the bar given back.
    private static func pagesRun(_ manager: MenuBarManager) async -> [String] {
        var lines = ["== the pages"]
        lines.append("   page order: \(MenuBarManager.pageOrderRule)")
        let before = Set(manager.hiddenBundles())
        lines.append("   hidden before: \(list(before))")

        // The pages are held up while they are reported on. The run after this one is the
        // one left alone, and that is what proves the bar goes back on its own.
        manager.revertsWhenLeftAlone = false
        defer { manager.revertsWhenLeftAlone = true }

        let first = await manager.click()
        guard first == .shown else {
            return lines + ["   FAIL: the first click answered \(first)"]
        }
        let planned = manager.pages
        for (index, page) in planned.enumerated() {
            lines.append("   page \(index + 1): \(describe(page))")
        }
        lines.append("   left out, too wide for the room: \(list(Set(manager.leftOut)))")

        var walked = 0
        while walked < 20 {
            await manager.pageSettled()
            let judgements = manager.pageJudgements
            if judgements.isEmpty {
                lines.append("   FAIL: page \(walked + 1) reported nothing; the bar was given back because \(manager.lastReturnReason ?? "-")")
            } else {
                lines.append("")
                lines.append("   page \(walked + 1) re-cut \(judgements.count - 1) times")
            }
            for (attempt, report) in judgements.enumerated() {
                lines.append("")
                let tried = judgements.count > 1 ? ", try \(attempt + 1) of \(judgements.count)" : ""
                lines.append("   -- page \(report.index + 1)\(tried)")
                let kept = report.appleItems.isEmpty ? "none" : report.appleItems.map(String.init).joined(separator: " ")
                lines.append(String(format: "      held: %@ — total %.0f, Apple's items kept: %@",
                                    report.names.joined(separator: ", "), report.width, kept))
                lines.append(String(format: "      applied in %.3f s, held still after %.2f s (settled=%@)",
                                    report.applySeconds, report.settleSeconds, report.settled ? "true" : "false"))
                let drawnWhole = report.drawnWholeSeconds.map { String(format: "%.2f s", $0) } ?? "never"
                lines.append("      every item of the page seen on screen: \(drawnWhole) after apply")
                lines.append("      drawn: \(list(Set(report.drawn)))")
                lines.append("      not drawn: \(list(Set(report.notDrawn)))")
                lines.append("      not answering: \(list(Set(report.notAnswering)))")
                lines.append("      apps of this page that answered: \(report.answeredApps) of \(report.pageApps)")
                let confirm = report.confirmSeconds.map { String(format: "%.3f s", $0) } ?? "-"
                lines.append("      MenuBarAgent took the page: \(report.assertionConfirmed), after \(confirm)")
                if let error = report.assertionError {
                    lines.append("      MenuBarAgent said: \(error)")
                }
                lines.append("      macOS overflow button present: \(report.hasOverflowButton)")
                lines.append("      Apple's numbered items all on screen: \(report.appleItemsOnScreen)")
                if !report.agentAnswered {
                    lines.append("      MenuBarAgent not answering")
                }
                if !report.appleItemsGone.isEmpty {
                    lines.append("      of Apple's, gone: \(report.appleItemsGone.joined(separator: ", "))")
                }
                let silent = report.silentApps > 0 ? " (with \(report.silentApps) apps not answering)" : ""
                lines.append("      \(report.passed ? "PASS" : "FAIL")\(silent)")
                lines.append("      the bar as this judgement read it, overflow button \(report.overflowButton):")
                lines += report.frames.map { "         \($0)" }
            }
            walked += 1
            guard manager.hasMorePages else { break }
            let next = await manager.click()
            guard next == .shown else {
                lines.append("   FAIL: the click for page \(walked + 1) answered \(next)")
                break
            }
        }
        if manager.pages.count != planned.count {
            lines.append("")
            lines.append("   the pages were re-cut while they were up, from \(planned.count) to \(manager.pages.count):")
            for (index, page) in manager.pages.enumerated() {
                lines.append("   page \(index + 1): \(describe(page))")
            }
            lines.append("   left out, too wide for the room: \(list(Set(manager.leftOut)))")
        }

        lines.append("")
        lines.append("   -- the bar going back")
        manager.goBack()
        let released = Date.now
        let backToNormal = await manager.waitForNormalBar(timeout: 40)
        lines.append(String(format: "      the normal bar was back after %.1f s (settled=%@)",
                            Date.now.timeIntervalSince(released), backToNormal ? "true" : "false"))
        if !backToNormal {
            lines.append("      why not: \(manager.settleReport)")
        }
        let after = Set(manager.hiddenBundles())
        lines.append("      hidden after: \(list(after))")
        lines.append("      hidden set is the same as before: \(after == before)")
        if let bar = manager.normalBar {
            lines.append("      the trusted reading taken after the return, overflow button \(MenuBarManager.describe(bar.overflowButtonFrame)):")
            lines += MenuBarManager.frameLines(of: bar).map { "         \($0)" }
        }
        if after != before {
            lines.append("      gone from the set: \(list(before.subtracting(after)))")
            lines.append("      new in the set: \(list(after.subtracting(before)))")
        }
        return lines
    }

    /// One page left alone, to see the bar go back once the pointer has been away from it.
    private static func revertRun(_ manager: MenuBarManager) async -> [String] {
        guard await manager.waitForNormalBar(timeout: 40) else {
            return ["FAIL: the normal bar never settled"]
        }
        let result = await manager.click()
        guard result == .shown else {
            return ["FAIL: the click answered \(result)"]
        }
        let started = Date.now
        while manager.isShowing, Date.now.timeIntervalSince(started) < 30 {
            try? await Task.sleep(for: .milliseconds(250))
        }
        let seconds = String(format: "%.1f", Date.now.timeIntervalSince(started))
        guard !manager.isShowing else {
            manager.goBack()
            return ["FAIL: a page was still up after \(seconds) s (pointer in the menu bar, or a window hanging from it?)"]
        }
        let reason = manager.lastReturnReason ?? "-"
        let backToNormal = await manager.waitForNormalBar(timeout: 40)
        return [
            "\(backToNormal ? "PASS" : "FAIL")",
            "the bar went back by itself after \(seconds) s, because \(reason)",
            "the normal bar settled again: \(backToNormal)",
        ]
    }

    /// The CPU time this process has used since it started, user and system together.
    private static func processCPUSeconds() -> Double {
        var time = timespec()
        guard clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &time) == 0 else { return 0 }
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000
    }

    /// The normal bar as the app reads it: every item, its width, and whether macOS draws it.
    private static func normalBarLines(_ manager: MenuBarManager) -> [String] {
        guard let bar = manager.normalBar else { return ["no trusted reading of the normal bar yet"] }
        let button = bar.overflowButtonFrame.map { String(describing: $0) } ?? "none"
        return ["macOS overflow button: \(button)"] + bar.items.map { item in
            let width = item.frame.map { String(format: "%.0f", $0.width) } ?? "-"
            let state = item.isOwn ? "ours" : (bar.isOnScreen(item) ? "onScreen" : "hidden")
            return "\(item.id) owner=\(item.ownerName) width=\(width) \(state)"
        }
    }

    private static func describe(_ page: MenuBarManager.Page) -> String {
        let groups = page.groups.map { String(format: "%@ %.0f", $0.name, $0.width) }.joined(separator: ", ")
        let apple = page.appleItems.isEmpty ? "none" : page.appleItems.map(String.init).joined(separator: " ")
        return String(format: "%@ — total %.0f, Apple's items kept: %@", groups, page.width, apple)
    }

    private static func list(_ values: Set<String>) -> String {
        values.isEmpty ? "none" : values.sorted().joined(separator: ", ")
    }
}
