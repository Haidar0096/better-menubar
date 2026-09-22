import Cocoa
import SwiftUI

final class PopupPanel: NSPanel {
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var spaceObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var isClosing = false
    var onClose: (() -> Void)?

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        title = "BetterMenubar"
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        allowsToolTipsWhenApplicationIsInactive = true
        isFloatingPanel = true
        animationBehavior = .none
        backgroundColor = .clear
        hasShadow = true
        level = .init(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1)
        collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .moveToActiveSpace]
    }

    func show(message: String, on screen: NSScreen, anchorX: CGFloat, menuBarBottom: CGFloat) {
        isClosing = false
        removeMonitors()

        let hostingView = PopupHostingView(message: message)
        let fitting = hostingView.fittingSize

        let isDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)

        let visualEffect = NSVisualEffectView(frame: NSRect(origin: .zero, size: fitting))
        visualEffect.material = .menu
        visualEffect.state = .active
        visualEffect.isEmphasized = true
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 10
        visualEffect.layer?.masksToBounds = true

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        visualEffect.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: visualEffect.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor),
            hostingView.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
        ])

        contentView = visualEffect
        setContentSize(fitting)

        let panelWidth = frame.width
        let panelHeight = frame.height
        var originX = anchorX - panelWidth / 2
        originX = max(screen.frame.minX + 4, min(originX, screen.frame.maxX - panelWidth - 4))
        let originY = menuBarBottom - panelHeight - 4
        setFrameOrigin(CGPoint(x: originX, y: originY))
        alphaValue = 0
        orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            self.animator().alphaValue = 1
        }

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self else { return }
            let mouseLocation = NSEvent.mouseLocation
            if !self.frame.contains(mouseLocation) {
                self.close()
            }
        }

        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.close()
            }
        }

        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in self?.close() }

        // The menu bar reflowing (expanding, the recording indicator) posts this too, so
        // only a real change of the screens counts.
        let screenFrames = NSScreen.screens.map(\.frame)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            if NSScreen.screens.map(\.frame) != screenFrames {
                self?.close()
            }
        }
    }

    override func close() {
        guard !isClosing else { return }
        isClosing = true
        removeMonitors()
        onClose?()

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            self.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.finalizeClose()
        })
    }

    private func finalizeClose() {
        contentView = nil
        alphaValue = 1
        isClosing = false
        super.close()
    }

    private func removeMonitors() {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
        }
        clickMonitor = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
        }
        spaceObserver = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        screenObserver = nil
    }
}

// MARK: - PopupHostingView

private final class PopupHostingView: NSHostingView<PopupContentView> {
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }

    init(message: String) {
        super.init(rootView: PopupContentView(message: message))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @available(*, unavailable)
    required init(rootView: PopupContentView) { fatalError() }
}
