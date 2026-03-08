import Cocoa

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItemController: StatusItemController!
    private var permissionChecker: PermissionChecker!

    func applicationDidFinishLaunching(_ notification: Notification) {
        permissionChecker = PermissionChecker()
        statusItemController = StatusItemController(permissionChecker: permissionChecker)

        if !permissionChecker.hasAccessibility {
            permissionChecker.requestAccessibility()
        }
        if !permissionChecker.hasScreenRecording {
            permissionChecker.requestScreenRecording()
        }

        if !permissionChecker.hasAccessibility || !permissionChecker.hasScreenRecording {
            permissionChecker.showPermissionAlert()
        }

        // Move our icon to the rightmost position once accessibility is available
        Task {
            await statusItemController.moveToRightmostPosition()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusItemController?.teardown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        false
    }
}
