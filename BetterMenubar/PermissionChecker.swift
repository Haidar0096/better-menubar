import Cocoa
import Combine

@MainActor
final class PermissionChecker: ObservableObject {
    @Published private(set) var hasAccessibility = false

    private var timer: Timer?

    init() {
        hasAccessibility = AXIsProcessTrusted()
        startChecking()
    }

    private func startChecking() {
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.hasAccessibility = AXIsProcessTrusted()
                if self.hasAccessibility {
                    self.stopChecking()
                }
            }
        }
    }

    private func stopChecking() {
        timer?.invalidate()
        timer = nil
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    func showPermissionAlert() {
        guard !hasAccessibility else { return }

        let alert = NSAlert()
        alert.messageText = "Permission Required"
        alert.informativeText = "BetterMenubar needs Accessibility permission to read your menu bar items. Please grant access in System Settings."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")

        if alert.runModal() == .alertFirstButtonReturn {
            requestAccessibility()
        }
    }
}
