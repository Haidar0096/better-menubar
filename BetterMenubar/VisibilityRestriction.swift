import Cocoa

/// Swaps the menu bar through MenuBarAgent's own visibility restriction.
///
/// macOS 27 draws the whole menu bar in one window, so items can no longer be moved or
/// pushed aside. MenuBarAgent instead offers an allow-list assertion, the one assessment
/// mode uses, in the private MenuBarClientCore framework: while it is active only the
/// listed bundles and the listed items of Apple's own are laid out and the rest are left
/// out of the bar, which frees their space. The assertion dies with our connection, so
/// quitting or crashing brings the whole bar back.
///
/// Apple's own items are named by number, not by bundle. Proved on macOS 27.0 with a
/// terminal test, one number at a time: 0 battery, 1 Bluetooth, 2 clock, 3 displays,
/// 4 keyboard brightness, 5 volume, 6 Wi-Fi, 8 Control Center; 7, 9 and 10 kept nothing
/// that was in the bar. The Screen Mirroring module and the recording indicator have no
/// number and leave whatever is asked.
///
/// Adapted from baaar (Apache-2.0): the class and selector names, the availability check,
/// and swapping a new assertion in only once it is active.
@MainActor
final class VisibilityRestriction {
    /// Whether this macOS has the restriction with the selectors we call.
    static let isAvailable: Bool = {
        guard dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_NOW) != nil,
              let assertionClass = NSClassFromString("MBAssessmentModeAssertion"),
              let configurationClass = NSClassFromString("MBAssessmentModeConfiguration") else { return false }
        return assertionClass.instancesRespond(to: NSSelectorFromString("activateWithConfiguration:completionHandler:"))
            && assertionClass.instancesRespond(to: NSSelectorFromString("invalidate"))
            && configurationClass.instancesRespond(to: NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:"))
    }()

    private var assertion: NSObject?
    private var pending: NSObject?

    /// What went wrong the last time an assertion was asked to activate, for diagnostics.
    private(set) var lastError: String?
    /// Whether the last assertion asked for is actually active.
    private(set) var isConfirmed = false
    /// How long MenuBarAgent took to confirm the last assertion, for diagnostics.
    private(set) var confirmLatency: TimeInterval?
    private var issuedAt: Date?

    /// Every number MenuBarAgent knows one of Apple's own items by. Asking for all of
    /// them keeps every one of Apple's items that has a number in the bar.
    static let appleItems: [Int] = Array(0...10)

    /// The bundles the bar is showing right now, empty while the bar is normal.
    private(set) var allowedBundles: Set<String> = []

    var isActive: Bool {
        assertion != nil || pending != nil
    }

    /// Leaves only these bundles and our own in the menu bar, together with the items of
    /// Apple's own that the given numbers name. An empty list of numbers keeps none of them.
    func apply(bundles: Set<String>, appleItems: [Int]) {
        let allowed = bundles.union([Bundle.main.bundleIdentifier].compactMap { $0 })
        // An empty set is a real page: our own icon and the numbered items of Apple's.
        guard Self.isAvailable else {
            release()
            return
        }
        guard
            let configuration = Self.makeConfiguration(bundles: Array(allowed), appleItems: appleItems),
            let assertionClass = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type
        else { return }

        allowedBundles = allowed
        let next = assertionClass.init()
        invalidate(&pending)
        pending = next
        let token = ObjectIdentifier(next)
        lastError = nil
        isConfirmed = false
        confirmLatency = nil
        issuedAt = .now
        unsafeBitCast(next, to: RestrictionAssertion.self).activateWithConfiguration(configuration) { @Sendable [weak self] error in
            let message = error.map { "\($0)" }
            Task { @MainActor [weak self] in self?.activated(token, error: message) }
        }
    }

    /// Gives the bar back to macOS.
    func release() {
        invalidate(&pending)
        invalidate(&assertion)
        allowedBundles = []
        isConfirmed = false
    }

    // MARK: - Private

    /// Swaps a new assertion in only once it is active, so the bar never flashes between two.
    private func activated(_ token: ObjectIdentifier, error: String?) {
        guard let next = pending, ObjectIdentifier(next) == token else { return }
        pending = nil
        if let error {
            lastError = error
            unsafeBitCast(next, to: RestrictionAssertion.self).invalidate()
            return
        }
        invalidate(&assertion)
        assertion = next
        isConfirmed = true
        confirmLatency = issuedAt.map { Date.now.timeIntervalSince($0) }
    }

    private func invalidate(_ slot: inout NSObject?) {
        if let object = slot {
            unsafeBitCast(object, to: RestrictionAssertion.self).invalidate()
        }
        slot = nil
    }

    private static func makeConfiguration(bundles: [String], appleItems: [Int]) -> AnyObject? {
        guard
            let configurationClass = NSClassFromString("MBAssessmentModeConfiguration") as? NSObject.Type,
            let allocated = configurationClass.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
        else { return nil }
        // `init…` consumes the allocation and returns a +1 object.
        return allocated.perform(
            NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:"),
            with: appleItems.map { NSNumber(value: $0) },
            with: bundles
        )?.takeRetainedValue()
    }
}

@objc private protocol RestrictionAssertion {
    func activateWithConfiguration(_ configuration: AnyObject, completionHandler: @escaping @Sendable (NSError?) -> Void)
    func invalidate()
}
