import Cocoa
import ServiceManagement

@MainActor
final class StatusItemController {
    private let statusItem: NSStatusItem
    private let popupPanel: PopupPanel
    private let menuBarManager: MenuBarManager
    /// The clicks still to be answered, one after another. A click that arrives while the
    /// one before it is being answered waits its turn; none is ever dropped.
    private var clicks: Task<Void, Never>?

    init() {
        popupPanel = PopupPanel()
        menuBarManager = MenuBarManager()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "BetterMenubarControl"
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseDown, .rightMouseUp])
        }
        updateIcon()

        menuBarManager.onChange = { [weak self] in
            self?.updateIcon()
        }
        // An app whose icons are wider than the room beside Apple's items is left out of
        // the pages, since none of Apple's items ever steps aside; its name is shown instead.
        menuBarManager.onLeftOut = { [weak self] names in
            self?.showMessage("Too wide to fit beside Apple's icons: \(names.joined(separator: ", "))")
        }
        menuBarManager.startPeriodicRefresh()
    }

    // MARK: - Actions

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else { return }
        switch event.type {
        case .leftMouseDown:
            toggleBar()
        case .rightMouseUp:
            showContextMenu()
        default:
            break
        }
    }

    /// A click made by an experiment run from the command line, filmed from outside.
    func clickForExperiment() {
        menuBarManager.revertsWhenLeftAlone = false
        toggleBar()
    }

    /// Shows the hidden items, pages through the ones that did not fit, and gives the bar
    /// back after the last page.
    private func toggleBar() {
        popupPanel.close()
        let earlier = clicks
        clicks = Task { [weak self] in
            await earlier?.value
            guard let self else { return }
            switch await self.menuBarManager.click() {
            case .shown, .wentBack:
                self.updateIcon()
            case .tooWide:
                // No page went up; the names were shown through `onLeftOut`.
                break
            case .nothingHidden:
                self.showMessage("No hidden items")
            case .unavailable:
                self.showMessage("This macOS does not let BetterMenubar show hidden items")
            case .notReady:
                self.showMessage("The menu bar is still changing, try again")
            }
        }
    }

    /// The icon says what a click will do: show hidden items, show the next ones, or go back.
    private func updateIcon() {
        let symbol = menuBarManager.isShowing
            ? (menuBarManager.hasMorePages ? "chevron.left.2" : "xmark.circle.fill")
            : "ellipsis"
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "BetterMenubar") {
            statusItem.button?.image = image
        } else {
            statusItem.button?.title = "•••"
        }
    }

    private func showMessage(_ message: String) {
        guard let screen = statusItem.button?.window?.screen ?? NSScreen.main else { return }
        let menuBarBottom = screen.frame.maxY - (screen.frame.height - screen.visibleFrame.height - screen.visibleFrame.origin.y)
        let anchorX = statusItem.button?.window?.frame.midX ?? screen.frame.midX
        popupPanel.show(message: message, on: screen, anchorX: anchorX, menuBarBottom: menuBarBottom)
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
        clicks?.cancel()
        menuBarManager.goBack()
        menuBarManager.stopPeriodicRefresh()
    }
}
