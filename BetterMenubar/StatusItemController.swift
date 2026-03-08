import Cocoa
import ServiceManagement

@MainActor
final class StatusItemController {
    private let statusItem: NSStatusItem
    private let popupPanel: PopupPanel
    private let menuBarManager: MenuBarManager
    private let permissionChecker: PermissionChecker
    private var isExpanded = false

    var windowID: CGWindowID? {
        guard let window = statusItem.button?.window else { return nil }
        let ourX = window.frame.origin.x
        let ourWidth = window.frame.width
        let items = MenuBarItem.getMenuBarItems(activeSpaceOnly: true)
        return items.first(where: {
            abs($0.frame.origin.x - ourX) < 2 && abs($0.frame.width - ourWidth) < 2
        })?.windowID
    }

    init(permissionChecker: PermissionChecker) {
        self.permissionChecker = permissionChecker
        popupPanel = PopupPanel()
        menuBarManager = MenuBarManager()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "BetterMenubarControl"
        if let button = statusItem.button {
            if let image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "BetterMenubar") {
                button.image = image
            } else {
                button.title = "•••"
            }
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseDown, .rightMouseUp])
        }

        popupPanel.onClose = { [weak self] in
            self?.collapseDivider()
        }

        menuBarManager.setController(self)
        menuBarManager.startPeriodicRefresh()
    }

    // MARK: - Divider Management (using "..." item itself)

    private func expandDivider() {
        statusItem.length = 10_000
        isExpanded = true
    }

    private func collapseDivider() {
        statusItem.length = NSStatusItem.variableLength
        isExpanded = false
    }

    func temporarilyCollapseDivider() {
        statusItem.length = NSStatusItem.variableLength
    }

    func restoreDivider() {
        if isExpanded {
            statusItem.length = 10_000
        }
    }

    // MARK: - Actions

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else { return }
        switch event.type {
        case .leftMouseDown:
            togglePopup()
        case .rightMouseUp:
            showContextMenu()
        default:
            break
        }
    }

    private func togglePopup() {
        if popupPanel.isVisible {
            hidePopup()
        } else if isExpanded {
            showPopup()
        } else {
            // Capture button position BEFORE expanding (expansion makes the window 10,000px wide)
            let originalFrame = statusItem.button?.window?.frame
            expandDivider()
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                self.showPopup(originalButtonFrame: originalFrame)
            }
        }
    }

    private func showPopup(originalButtonFrame: CGRect? = nil) {
        menuBarManager.refreshItems()

        guard let screen = statusItem.button?.window?.screen ?? NSScreen.main else { return }
        let menuBarBottom = screen.frame.maxY - (screen.frame.height - screen.visibleFrame.height - screen.visibleFrame.origin.y)

        var anchorX: CGFloat = screen.frame.midX
        if let frame = originalButtonFrame {
            anchorX = frame.midX
        } else if let wid = windowID, let itemFrame = Bridging.getWindowFrame(for: wid) {
            anchorX = itemFrame.midX
        }

        Task {
            await menuBarManager.refreshImageCache()
            popupPanel.show(with: menuBarManager, on: screen, anchorX: anchorX, menuBarBottom: menuBarBottom)
        }
    }

    private func hidePopup() {
        popupPanel.close()
    }

    private func showContextMenu() {
        let menu = NSMenu()

        let launchAtLogin = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLogin.target = self
        launchAtLogin.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(launchAtLogin)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit BetterMenubar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Launch at Login"
            alert.informativeText = "Failed to update login item: \(error.localizedDescription)"
            alert.runModal()
        }
    }

    // MARK: - Lifecycle

    func teardown() {
        menuBarManager.stopPeriodicRefresh()
    }

    // MARK: - Auto-position

    func moveToRightmostPosition() async {
        var ourItem: MenuBarItem?
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(200))
            guard let wid = windowID else { continue }
            ourItem = MenuBarItem(windowID: wid)
            if ourItem != nil { break }
        }

        guard let ourItem else { return }

        let allItems = MenuBarItem.getMenuBarItems(activeSpaceOnly: true)
        let rightmostItem = allItems
            .filter { $0.windowID != ourItem.windowID }
            .max(by: { $0.frame.maxX < $1.frame.maxX })

        guard let rightmostItem else { return }

        if ourItem.frame.midX >= rightmostItem.frame.midX { return }

        await menuBarManager.moveItem(ourItem, to: .rightOfItem(rightmostItem))

        try? await Task.sleep(for: .milliseconds(200))
        menuBarManager.refreshItems()
    }
}
