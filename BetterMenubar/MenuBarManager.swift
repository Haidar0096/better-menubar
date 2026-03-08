import Cocoa
import Combine

@MainActor
final class MenuBarManager: ObservableObject {
    @Published private(set) var hiddenItems: [MenuBarItem] = []
    @Published private(set) var itemImages: [CGWindowID: CGImage] = [:]

    private var imageRefreshTimer: Timer?
    private weak var statusItemController: StatusItemController?

    enum MoveDestination {
        case leftOfItem(MenuBarItem)
        case rightOfItem(MenuBarItem)
    }

    init() {}

    func setController(_ controller: StatusItemController) {
        self.statusItemController = controller
    }

    // MARK: - Item Discovery

    func refreshItems() {
        let allItems = MenuBarItem.getMenuBarItems(activeSpaceOnly: true)
        let ourWindowID = statusItemController?.windowID
        hiddenItems = allItems.filter {
            !$0.isOnScreen
            && $0.windowID != ourWindowID
        }
    }

    // MARK: - Image Cache

    func refreshImageCache() async {
        let items = hiddenItems
        guard !items.isEmpty else {
            itemImages = [:]
            return
        }
        guard let screen = NSScreen.main else { return }

        let backingScaleFactor = screen.backingScaleFactor
        let option: CGWindowImageOption = [.boundsIgnoreFraming, .bestResolution]
        let defaultItemThickness = NSStatusBar.system.thickness * backingScaleFactor

        var itemFrames = [CGWindowID: CGRect]()
        var windowIDs = [CGWindowID]()
        var unionFrame = CGRect.null

        for item in items {
            guard let itemFrame = Bridging.getWindowFrame(for: item.windowID) else { continue }
            itemFrames[item.windowID] = itemFrame
            windowIDs.append(item.windowID)
            unionFrame = unionFrame.union(itemFrame)
        }

        guard !windowIDs.isEmpty else { return }

        var images = [CGWindowID: CGImage]()

        if let compositeImage = ScreenCapture.captureWindows(windowIDs, option: option),
           CGFloat(compositeImage.width) == unionFrame.width * backingScaleFactor {
            for windowID in windowIDs {
                guard let itemFrame = itemFrames[windowID] else { continue }
                let cropRect = CGRect(
                    x: (itemFrame.origin.x - unionFrame.origin.x) * backingScaleFactor,
                    y: (itemFrame.origin.y - unionFrame.origin.y) * backingScaleFactor,
                    width: itemFrame.width * backingScaleFactor,
                    height: itemFrame.height * backingScaleFactor
                )
                guard let itemImage = compositeImage.cropping(to: cropRect) else { continue }
                images[windowID] = itemImage
            }
        } else {
            for windowID in windowIDs {
                guard let itemFrame = itemFrames[windowID] else { continue }
                let cropRect = CGRect(
                    x: 0,
                    y: ((itemFrame.height * backingScaleFactor) / 2) - (defaultItemThickness / 2),
                    width: itemFrame.width * backingScaleFactor,
                    height: defaultItemThickness
                )
                guard
                    let itemImage = ScreenCapture.captureWindow(windowID, option: option),
                    let croppedImage = itemImage.cropping(to: cropRect)
                else { continue }
                images[windowID] = croppedImage
            }
        }

        itemImages = images
    }

    // MARK: - Periodic Refresh

    func startPeriodicRefresh() {
        imageRefreshTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshItems()
                await self.refreshImageCache()
            }
        }
        refreshItems()
        Task { await refreshImageCache() }
    }

    func stopPeriodicRefresh() {
        imageRefreshTimer?.invalidate()
        imageRefreshTimer = nil
    }

    // MARK: - Click Forwarding

    func clickItem(_ item: MenuBarItem, button: CGMouseButton) async {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        let cursorLocation = CGEvent(source: nil)?.location ?? .zero
        guard let currentFrame = Bridging.getWindowFrame(for: item.windowID) else { return }

        let clickPoint = CGPoint(x: currentFrame.midX, y: currentFrame.midY)
        let mouseDown: CGEventType = button == .left ? .leftMouseDown : .rightMouseDown
        let mouseUp: CGEventType = button == .left ? .leftMouseUp : .rightMouseUp

        guard
            let downEvent = makeMenuBarItemEvent(type: mouseDown, location: clickPoint, item: item, button: button, source: source),
            let upEvent = makeMenuBarItemEvent(type: mouseUp, location: clickPoint, item: item, button: button, source: source)
        else { return }

        downEvent.setIntegerValueField(.mouseEventClickState, value: 1)
        upEvent.setIntegerValueField(.mouseEventClickState, value: 1)

        configureEventSuppression(source)
        CGDisplayHideCursor(CGMainDisplayID())
        defer {
            CGDisplayMoveCursorToPoint(CGMainDisplayID(), cursorLocation)
            CGDisplayShowCursor(CGMainDisplayID())
        }
        downEvent.post(tap: .cgSessionEventTap)
        upEvent.post(tap: .cgSessionEventTap)
    }

    // MARK: - Move Item

    func moveItem(_ item: MenuBarItem, to destination: MoveDestination) async {
        guard !item.isImmovable else { return }
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        guard let itemFrame = Bridging.getWindowFrame(for: item.windowID) else { return }

        let startPoint = CGPoint(x: itemFrame.midX, y: itemFrame.midY)
        let endPoint: CGPoint

        switch destination {
        case .leftOfItem(let target):
            let targetFrame = Bridging.getWindowFrame(for: target.windowID) ?? target.frame
            endPoint = CGPoint(x: targetFrame.minX, y: targetFrame.midY)
        case .rightOfItem(let target):
            let targetFrame = Bridging.getWindowFrame(for: target.windowID) ?? target.frame
            endPoint = CGPoint(x: targetFrame.maxX, y: targetFrame.midY)
        }

        configureEventSuppression(source)

        let cursorLocation = CGEvent(source: nil)?.location ?? .zero
        let initialFrame = Bridging.getWindowFrame(for: item.windowID)

        CGDisplayHideCursor(CGMainDisplayID())
        defer {
            CGDisplayMoveCursorToPoint(CGMainDisplayID(), cursorLocation)
            CGDisplayShowCursor(CGMainDisplayID())
        }

        CGDisplayMoveCursorToPoint(CGMainDisplayID(), startPoint)
        try? await Task.sleep(for: .milliseconds(50))

        guard let downEvent = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: startPoint, mouseButton: .left) else { return }
        downEvent.flags = .maskCommand
        downEvent.post(tap: .cgSessionEventTap)
        try? await Task.sleep(for: .milliseconds(300))

        let steps = 10
        for i in 1...steps {
            let progress = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(
                x: startPoint.x + (endPoint.x - startPoint.x) * progress,
                y: startPoint.y + (endPoint.y - startPoint.y) * progress
            )
            if let dragEvent = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left) {
                dragEvent.flags = .maskCommand
                dragEvent.post(tap: .cgSessionEventTap)
            }
            CGDisplayMoveCursorToPoint(CGMainDisplayID(), p)
            try? await Task.sleep(for: .milliseconds(40))
        }

        try? await Task.sleep(for: .milliseconds(100))

        guard let upEvent = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: endPoint, mouseButton: .left) else { return }
        upEvent.post(tap: .cgSessionEventTap)

        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(50))
            let newFrame = Bridging.getWindowFrame(for: item.windowID)
            if newFrame != initialFrame { break }
        }
    }

    // MARK: - Temp Show and Click

    func tempShowAndClick(_ item: MenuBarItem, button: CGMouseButton) async {
        guard let controller = statusItemController else { return }

        controller.temporarilyCollapseDivider()
        try? await Task.sleep(for: .milliseconds(300))

        guard let latest = MenuBarItem(windowID: item.windowID) else {
            controller.restoreDivider()
            return
        }

        await clickItem(latest, button: button)

        try? await Task.sleep(for: .milliseconds(500))
        controller.restoreDivider()
    }

    // MARK: - Private

    private func makeMenuBarItemEvent(
        type: CGEventType,
        location: CGPoint,
        item: MenuBarItem,
        button: CGMouseButton,
        source: CGEventSource,
        flags: CGEventFlags = []
    ) -> CGEvent? {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: button) else {
            return nil
        }
        event.flags = flags
        let windowID = Int64(item.windowID)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(item.ownerPID))
        event.setIntegerValueField(.eventSourceUserData, value: Int64(ProcessInfo.processInfo.processIdentifier))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: windowID)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: windowID)
        event.setIntegerValueField(.windowID, value: windowID)
        return event
    }

    private func configureEventSuppression(_ source: CGEventSource) {
        source.setLocalEventsFilterDuringSuppressionState(.permitAllEvents, state: .eventSuppressionStateRemoteMouseDrag)
        source.setLocalEventsFilterDuringSuppressionState(.permitAllEvents, state: .eventSuppressionStateSuppressionInterval)
        source.localEventsSuppressionInterval = 0
    }
}

// MARK: - Extensions

private extension CGEventField {
    static let windowID = CGEventField(rawValue: 0x33)! // swiftlint:disable:this force_unwrapping
}

private extension CGEventFilterMask {
    static let permitAllEvents: CGEventFilterMask = [
        .permitLocalMouseEvents,
        .permitLocalKeyboardEvents,
        .permitSystemDefinedEvents,
    ]
}
