import Cocoa
import Combine
import ScreenCaptureKit

@MainActor
final class PermissionChecker: ObservableObject {
    @Published private(set) var hasAccessibility = false
    @Published private(set) var hasScreenRecording = false

    private var timer: Timer?

    init() {
        hasAccessibility = AXIsProcessTrusted()
        hasScreenRecording = ScreenCapture.checkPermissions()
        startChecking()
    }

    private func startChecking() {
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.hasAccessibility = AXIsProcessTrusted()
                self.hasScreenRecording = ScreenCapture.checkPermissions()
                if self.hasAccessibility && self.hasScreenRecording {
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

    func requestScreenRecording() {
        ScreenCapture.requestPermissions()
    }

    func showPermissionAlert() {
        var missing: [String] = []
        if !hasAccessibility { missing.append("Accessibility") }
        if !hasScreenRecording { missing.append("Screen Recording") }
        guard !missing.isEmpty else { return }

        let alert = NSAlert()
        alert.messageText = "Permissions Required"
        alert.informativeText = "BetterMenubar needs \(missing.joined(separator: " and ")) permission\(missing.count > 1 ? "s" : "") to manage your menu bar items. Please grant access in System Settings."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")

        if alert.runModal() == .alertFirstButtonReturn {
            if !hasAccessibility {
                requestAccessibility()
            }
            if !hasScreenRecording {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}
