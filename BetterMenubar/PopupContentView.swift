import SwiftUI

struct PopupContentView: View {
    @ObservedObject var manager: MenuBarManager

    var body: some View {
        VStack(spacing: 0) {
            if manager.hiddenItems.isEmpty {
                Text("No hidden items")
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(manager.hiddenItems) { item in
                            ItemView(item: item, manager: manager)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                }
                .frame(maxWidth: 600)
            }
        }
        .fixedSize()
    }
}

// MARK: - ItemView

private struct ItemView: View {
    let item: MenuBarItem
    let manager: MenuBarManager

    var body: some View {
        if let cgImage = manager.itemImages[item.windowID],
           let screen = NSScreen.main {
            let size = CGSize(
                width: CGFloat(cgImage.width) / screen.backingScaleFactor,
                height: CGFloat(cgImage.height) / screen.backingScaleFactor
            )
            let nsImage: NSImage = {
                let img = NSImage(cgImage: cgImage, size: size)
                if cgImage.isEffectivelyMonochrome { img.isTemplate = true }
                return img
            }()
            Image(nsImage: nsImage)
                .contentShape(Rectangle())
                .overlay {
                    ItemClickView(item: item, manager: manager)
                }
                .help(item.displayName)
        } else {
            Image(systemName: "questionmark.square")
                .frame(width: 30, height: 22)
                .help(item.displayName)
        }
    }
}

// MARK: - ItemClickView

private struct ItemClickView: NSViewRepresentable {
    let item: MenuBarItem
    let manager: MenuBarManager

    func makeNSView(context: Context) -> ClickHandlerView {
        ClickHandlerView(item: item, manager: manager)
    }

    func updateNSView(_ nsView: ClickHandlerView, context: Context) {}
}

final class ClickHandlerView: NSView {
    private let item: MenuBarItem
    private let manager: MenuBarManager
    private var mouseDownDate: Date?
    private var mouseDownLocation: CGPoint?

    init(item: MenuBarItem, manager: MenuBarManager) {
        self.item = item
        self.manager = manager
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        mouseDownDate = .now
        mouseDownLocation = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
        guard let downDate = mouseDownDate, let downLocation = mouseDownLocation else { return }
        let elapsed = Date.now.timeIntervalSince(downDate)
        let upLocation = event.locationInWindow
        let distance = hypot(upLocation.x - downLocation.x, upLocation.y - downLocation.y)

        guard elapsed < 0.5, distance < 5 else { return }

        closePanel()

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(25))
            await manager.tempShowAndClick(item, button: .left)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let capturedItem = item
        let capturedManager = manager

        closePanel()

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(25))
            await capturedManager.tempShowAndClick(capturedItem, button: .left)
        }
    }

    private func closePanel() {
        var responder: NSResponder? = self
        while let current = responder {
            if let panel = current as? PopupPanel {
                panel.close()
                return
            }
            responder = current.nextResponder
        }
    }
}
