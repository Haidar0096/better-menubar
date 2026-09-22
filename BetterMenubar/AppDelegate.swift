import Cocoa

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItemController: StatusItemController!
    private var permissionChecker: PermissionChecker!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Accessibility cannot be tested from a terminal, so --diagnose writes what the
        // app itself sees to ~/Library/Logs/BetterMenubar/diagnostics.txt and quits.
        if CommandLine.arguments.contains("--diagnose") {
            Task {
                let url = await Diagnostics.run()
                print(url.path)
                NSApp.terminate(nil)
            }
            return
        }
        // Experiment: press macOS's own overflow chevron through Accessibility, and log
        // what happens to the bar over the next seconds.
        if CommandLine.arguments.contains("--press-chevron") {
            Task {
                await ChevronExperiment.run()
                NSApp.terminate(nil)
            }
            return
        }
        if CommandLine.arguments.contains("--swap-staggered") {
            Task {
                await ChevronExperiment.swapStaggered()
                NSApp.terminate(nil)
            }
            return
        }
        if CommandLine.arguments.contains("--swap-quiet") {
            Task {
                await ChevronExperiment.swapWithoutScanning()
                NSApp.terminate(nil)
            }
            return
        }

        // Pictures of items are gone: the bar itself is swapped now, so the caches from
        // the versions that took screenshots are dropped once.
        Self.removePictureCaches()

        permissionChecker = PermissionChecker()
        statusItemController = StatusItemController()

        if !permissionChecker.hasAccessibility {
            permissionChecker.requestAccessibility()
            permissionChecker.showPermissionAlert()
        }
        // Experiment: the real app, clicked by code three times four seconds apart.
        if CommandLine.arguments.contains("--auto-click") {
            Task { [statusItemController] in
                for wait in [4, 4, 4, 8, 4, 4] {
                    try? await Task.sleep(for: .seconds(wait))
                    statusItemController?.clickForExperiment()
                }
                try? await Task.sleep(for: .seconds(5))
                NSApp.terminate(nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusItemController?.teardown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        false
    }

    private static func removePictureCaches() {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let bundle = Bundle.main.bundleIdentifier else { return }
        try? FileManager.default.removeItem(at: caches.appending(path: bundle, directoryHint: .isDirectory))
    }
}
