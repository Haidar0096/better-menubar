import Cocoa
import ApplicationServices

// MARK: - ItemScanner

/// Reads apps' status items through Accessibility.
///
/// On macOS 27 the menu bar is a single window, so per-item windows no longer
/// exist; each app's `AXExtrasMenuBar` is the only list of its items.
///
/// A full scan asks every running app. It is the only way to find an app that has just
/// put an item in the bar, and it costs a fraction of a second, so it runs at launch,
/// when an app comes or goes, and once a minute. A quick scan asks only the apps already
/// known to own an item; that is what the bar is watched with, second by second.
nonisolated enum ItemScanner {
    /// One app to ask, read from `NSWorkspace` before the scan starts so that the scan
    /// itself touches nothing living on the main thread.
    struct AppRef: Sendable {
        let pid: pid_t
        let bundleIdentifier: String?
        let name: String

        init(_ app: NSRunningApplication) {
            pid = app.processIdentifier
            bundleIdentifier = app.bundleIdentifier
            name = app.localizedName ?? app.bundleIdentifier ?? "App"
        }
    }

    /// How urgent a scan is. The scans that watch an idle bar must not push aside the
    /// work the user is waiting for; the scans that settle a page are that work.
    enum Speed: Sendable {
        case background
        case settling
    }

    /// How long one app is given to answer. Heavy apps (Electron, the JVM) miss a scan
    /// now and then; an app that misses one has not left the bar.
    private static let messagingTimeout: Float = 0.5
    /// How many apps are asked at the same time. Every read holds its thread until the
    /// app answers or the timeout runs out, so the number of them is kept small, and
    /// smaller still while a page is up or the bar is on its way back, when macOS is
    /// busy drawing the bar and the click must cost as little as it can.
    private static func maxReadsInFlight(for speed: Speed) -> Int {
        speed == .settling ? 4 : 8
    }

    private static let backgroundQueue = DispatchQueue(
        label: "com.perfektion.BetterMenubar.scanner.background",
        qos: .utility,
        attributes: .concurrent
    )
    private static let settlingQueue = DispatchQueue(
        label: "com.perfektion.BetterMenubar.scanner.settling",
        qos: .userInitiated,
        attributes: .concurrent
    )

    /// Every app running now, for a full scan.
    static func allApps() -> [AppRef] {
        NSWorkspace.shared.runningApplications.map(AppRef.init)
    }

    /// The apps already known to own a status item, plus the two that always do: the
    /// agent that draws Apple's own items, and ourselves.
    static func apps(bundles: Set<String>, pids: Set<pid_t>) -> [AppRef] {
        let ownBundle = Bundle.main.bundleIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app in
            let bundle = app.bundleIdentifier
            let wanted = bundle == MenuBarItem.menuBarAgent
                || (ownBundle != nil && bundle == ownBundle)
                || (bundle.map(bundles.contains) ?? false)
                || pids.contains(app.processIdentifier)
            return wanted ? AppRef(app) : nil
        }
    }

    /// Scans the given apps on a dedicated queue, so blocking AX calls never tie up
    /// Swift's shared thread pool and one slow app only costs its own timeout.
    ///
    /// Never call this from the main thread: AX requests to our own process are
    /// answered on the main thread, so it would wait on itself.
    static func scan(_ apps: [AppRef], speed: Speed) async -> MenuBarSnapshot {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        // By bundle, not pid: a second instance of BetterMenubar owns the same item.
        let ownBundle = Bundle.main.bundleIdentifier
        let queue = speed == .settling ? settlingQueue : backgroundQueue
        return await withCheckedContinuation { continuation in
            queue.async {
                let results = ResultBox(count: apps.count)
                let lanes = min(maxReadsInFlight(for: speed), apps.count)
                if lanes > 0 {
                    // One lane per read in flight; each lane works through its own share
                    // of the apps, so a scan never has more threads waiting than that.
                    DispatchQueue.concurrentPerform(iterations: lanes) { lane in
                        var index = lane
                        while index < apps.count {
                            results.set(index, scan(apps[index], ownPID: ownPID, ownBundle: ownBundle))
                            index += lanes
                        }
                    }
                }
                let scans = results.values
                var snapshot = MenuBarSnapshot(
                    items: scans.flatMap(\.items),
                    overflowButton: scans.compactMap(\.overflowButton).first,
                    answered: Set(scans.compactMap(\.answered))
                )
                snapshot.items.sort { ($0.frame?.minX ?? .infinity) < ($1.frame?.minX ?? .infinity) }
                continuation.resume(returning: snapshot)
            }
        }
    }

    // MARK: - Private

    private struct AppScan: Sendable {
        var items: [MenuBarItem] = []
        var overflowButton: OverflowButton?
        /// The app's key once it has answered, nil while it has not.
        ///
        /// A heavy app (Electron, the JVM) under load answers nothing within the timeout,
        /// and a scan it missed says nothing at all about its items.
        var answered: String?
    }

    /// Collects per-app results from `concurrentPerform`.
    private final class ResultBox: @unchecked Sendable {
        private var storage: [AppScan]
        private let lock = NSLock()

        init(count: Int) {
            storage = Array(repeating: AppScan(), count: count)
        }

        func set(_ index: Int, _ value: AppScan) {
            lock.lock()
            storage[index] = value
            lock.unlock()
        }

        var values: [AppScan] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    private static func scan(_ app: AppRef, ownPID: pid_t, ownBundle: String?) -> AppScan {
        var result = AppScan()
        let appElement = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
        let owner = app.bundleIdentifier ?? "pid\(app.pid)"
        guard let extras: AXUIElement = AX.value(appElement, "AXExtrasMenuBar") else { return result }
        // The app answered, whether or not it has anything in the bar.
        result.answered = owner
        AXUIElementSetMessagingTimeout(extras, messagingTimeout)
        let children: [AXUIElement] = AX.value(extras, kAXChildrenAttribute) ?? []

        for (index, child) in children.enumerated() {
            AXUIElementSetMessagingTimeout(child, messagingTimeout)
            var element = child
            var role: String? = AX.value(child, kAXRoleAttribute)
            if role == kAXButtonRole {
                // macOS 27's own overflow button, not an item.
                result.overflowButton = OverflowButton(
                    element: AXElement(raw: child),
                    frame: AX.frame(child),
                    role: role,
                    identifier: AX.value(child, kAXIdentifierAttribute),
                    actions: AX.actions(child)
                )
                continue
            }
            // MenuBarAgent wraps each of Apple's items in a hosting group; the pressable item is inside.
            if role == kAXGroupRole, let inner = (AX.value(child, kAXChildrenAttribute) as [AXUIElement]?)?.first {
                AXUIElementSetMessagingTimeout(inner, messagingTimeout)
                element = inner
                role = AX.value(inner, kAXRoleAttribute)
            }
            let identifier = (AX.value(element, kAXIdentifierAttribute) as String?).flatMap { $0.isEmpty ? nil : $0 }
            result.items.append(MenuBarItem(
                id: "\(owner)/\(identifier ?? "item\(index)")",
                element: AXElement(raw: element),
                ownerPID: app.pid,
                bundleIdentifier: app.bundleIdentifier,
                ownerName: app.name,
                title: firstString(of: element, [kAXTitleAttribute, kAXDescriptionAttribute]),
                identifier: identifier,
                frame: AX.frame(element),
                isPressable: role == "AXMenuBarItem",
                isOwn: app.pid == ownPID || (ownBundle != nil && app.bundleIdentifier == ownBundle)
            ))
        }
        return result
    }

    private static func firstString(of element: AXUIElement, _ attributes: [String]) -> String? {
        // A plain loop, not a lazy compactMap: that runs its closure twice per element, and
        // an app may answer the first time and not the second, which crashed the app.
        for attribute in attributes {
            if let string: String = AX.value(element, attribute), !string.isEmpty {
                return string.components(separatedBy: .newlines)[0]
            }
        }
        return nil
    }
}

// MARK: - AX

nonisolated enum AX {
    static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? T
    }

    /// AX frame in global coordinates, top-left origin.
    static func frame(_ element: AXUIElement) -> CGRect? {
        var position = CGPoint.zero
        var size = CGSize.zero
        guard
            let positionValue = axValue(element, kAXPositionAttribute),
            let sizeValue = axValue(element, kAXSizeAttribute),
            AXValueGetValue(positionValue, .cgPoint, &position),
            AXValueGetValue(sizeValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    static func attributeNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyAttributeNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }

    /// One line per attribute: its value, and whether it can be set.
    static func describe(_ element: AXUIElement) -> [String] {
        attributeNames(element).map { name in
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(element, name as CFString, &value)
            let text: String
            switch value {
            case let value as [AXUIElement]: text = "[\(value.count) elements]"
            case let value?: text = String(describing: value).prefix(120).description
            case nil: text = "nil"
            }
            return "\(name) = \(text)\(isSettable(element, name) ? " (settable)" : "")"
        }
    }

    /// Presses an item and returns once the owning app is done with it.
    ///
    /// For an item with a menu that is when the menu closes; for a popover or a window
    /// it returns right away. The press runs on its own thread, so an app that never
    /// answers only costs that thread.
    @discardableResult
    static func press(_ element: AXElement) async -> AXError {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                AXUIElementSetMessagingTimeout(element.raw, 120)
                let result = AXUIElementPerformAction(element.raw, kAXPressAction as CFString)
                continuation.resume(returning: result)
            }
        }
    }

    /// Presses without waiting: a control that stays up blocks the press until it is dismissed.
    static func pressWithoutWaiting(_ element: AXElement) {
        Task.detached {
            await press(element)
        }
    }

    /// Presses on the calling thread with a short timeout, for the last moments before quitting.
    static func pressBlocking(_ element: AXElement, timeout: Float = 1.0) {
        AXUIElementSetMessagingTimeout(element.raw, timeout)
        AXUIElementPerformAction(element.raw, kAXPressAction as CFString)
    }

    private static func axValue(_ element: AXUIElement, _ attribute: String) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue) // swiftlint:disable:this force_cast
    }
}
