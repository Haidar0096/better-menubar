import Cocoa
import Combine

/// Shows hidden menu bar items by swapping the bar itself: while a page is up, macOS
/// draws that page's items in the real menu bar, so they are real icons, live, and
/// clickable exactly as they would be if they had never been hidden.
///
/// Apple's own numbered items stay through every page, without exception. An item of
/// Apple's that is not kept pops out at once and comes back only three or four seconds
/// after the bar is given back, which is the one thing the bar must never be seen doing;
/// an item that is kept never moves and never flickers. An app whose items are wider
/// than the room beside Apple's items is left out of the pages and named under the icon
/// instead. Proved on macOS 27.0.
@MainActor
final class MenuBarManager: ObservableObject {

    // MARK: - What a click did

    enum ClickResult {
        /// A page of hidden items is up.
        case shown
        /// The last page was up, so the bar went back to normal.
        case wentBack
        case nothingHidden
        /// Every hidden app is too wide to fit beside Apple's items, so no page went up
        /// and the bar stays as it is; `leftOut` names them.
        case tooWide
        case unavailable
        /// Nothing has ever been read and nothing was kept from a past launch, so there
        /// is nothing to show from.
        case notReady
    }

    // MARK: - Pages

    /// Every status item one app owns.
    ///
    /// The restriction allows a whole app at a time, so macOS draws all of an app's
    /// items together and they always share a page.
    struct ItemGroup: Codable, Sendable {
        let bundleIdentifier: String
        let name: String
        let itemIds: [String]
        /// The room all of the app's items take together.
        let width: CGFloat
    }

    /// One click's worth of hidden items. Every one of Apple's numbered items stays in the
    /// bar while a page is up; none of them ever steps aside.
    struct Page: Sendable {
        var groups: [ItemGroup]
        /// The numbers MenuBarAgent knows Apple's own items by: always every one of them,
        /// `VisibilityRestriction.appleItems`, given where the page is made.
        let appleItems: [Int]

        var bundles: Set<String> { Set(groups.map(\.bundleIdentifier)) }
        var itemIds: Set<String> { Set(groups.flatMap(\.itemIds)) }
        var width: CGFloat { groups.reduce(0) { $0 + $1.width } }
    }

    /// The room a page's items have, measured in the normal bar.
    struct Room: Codable, Sendable {
        /// What macOS lays status items out in, less the space before the first item and
        /// the space after the last.
        var area: CGFloat
        /// What the items that stay take: Apple's numbered ones, and our own icon.
        var stay: CGFloat
        /// What is left for a page.
        var room: CGFloat
    }

    /// What one page did, for the self-check.
    struct PageReport: Sendable {
        var index: Int
        /// What the page held when it was judged, and how wide that was.
        var names: [String]
        var width: CGFloat
        /// The numbers of Apple's own items this try kept.
        var appleItems: [Int]
        var applySeconds: TimeInterval
        /// From the moment the page was asked for to the first read that saw every one
        /// of its items on screen; nil when no read did.
        var drawnWholeSeconds: TimeInterval?
        var settleSeconds: TimeInterval
        var settled: Bool
        var drawn: [String]
        var notDrawn: [String]
        /// Items whose app never answered a scan while the page was up, and how many
        /// apps that was. These say nothing, so they are not a failure.
        var notAnswering: [String]
        var silentApps: Int
        /// How many of the page's apps answered at all, out of how many it holds. Without
        /// this the report cannot tell an app that said nothing from one that was asked
        /// nothing.
        var answeredApps: Int
        var pageApps: Int
        /// Every item of the bar as the judgement read it, and the overflow button it
        /// used. For the self-check only.
        var frames: [String]
        var overflowButton: String
        var hasOverflowButton: Bool
        /// Whether MenuBarAgent activated the assertion for this page, and how long it took.
        var assertionConfirmed: Bool
        var confirmSeconds: TimeInterval?
        var assertionError: String?
        var appleItemsOnScreen: Bool
        /// The numbered items of Apple's own that left the bar, when any did, and whether
        /// MenuBarAgent answered at all while the page was up.
        var appleItemsGone: [String]
        var agentAnswered: Bool
        var passed: Bool
    }

    // MARK: - State

    /// What the bar is doing.
    enum BarState {
        case normal
        case showing(pages: [Page], index: Int)
        /// The bar is on its way back: the assertion is gone and macOS is laying the bar
        /// out again.
        case returning(since: Date)
    }

    private(set) var state: BarState = .normal

    /// The hidden items of the last trusted reading of the normal bar.
    @Published private(set) var hiddenItems: [MenuBarItem] = []

    /// Called when what the icon should say changes on its own: a page went up, the bar
    /// went back, or the pages were re-cut.
    var onChange: (() -> Void)?
    /// Called with the names of the apps that were left out of the pages because their
    /// items are wider than the room beside Apple's items: on the first click, and again
    /// for a page of one app that macOS turned out not to draw. The status item shows
    /// them under the icon.
    var onLeftOut: (([String]) -> Void)?
    /// The apps left out of the pages since the first click, by name, for the self-check.
    private(set) var leftOut: [String] = []

    /// Why the bar was last given back, for the self-check.
    private(set) var lastReturnReason: String?
    /// Every notification that would take the bar back, whether a page was up or not,
    /// with when it arrived and what was in front. For the self-check.
    private(set) var interruptions: [String] = []
    private let startedAt = Date.now

    /// The self-check holds a page up while it reports on it. The run that proves the bar
    /// goes back on its own leaves this alone.
    var revertsWhenLeftAlone = true

    // MARK: - Timings, all measured on macOS 27.0

    /// How long the pointer may stay away from the menu bar before the bar goes back.
    private let awayBeforeRevert: TimeInterval = 3.0
    /// How long a page is ever held, whatever else happens.
    private let maxShowing: TimeInterval = 120.0
    /// How long a page is given to hold still before it is judged.
    private let pageSettleTimeout: TimeInterval = 3.0
    /// How long after a page is asked for the first read of it is taken. macOS takes
    /// 0.3–0.7 s to draw a page, so a read before that only costs CPU.
    private let settlingDelay: TimeInterval = 0.5
    /// How often the bar is read while something is moving, and while nothing has been
    /// read yet.
    private let settlingInterval: TimeInterval = 0.5
    /// How often the bar is read while nothing is going on.
    private let idleInterval: TimeInterval = 3.0
    /// How often every running app is asked again, as a safety net under the notifications.
    private let registryInterval: TimeInterval = 60.0
    /// How many readings in a row must agree before a layout is believed, and how long
    /// the first of them must be before the last.
    ///
    /// A quick scan takes a hundredth of a second, so three of them in a row can happen
    /// inside one of macOS's own animations and agree about a bar that is still moving.
    /// Time has to pass as well. Measured on macOS 27.0: an item fades out in about a
    /// quarter of a second and slides in within seven tenths.
    private let settledScans = 3
    private let settledSpan: TimeInterval = 1.0
    /// The moment MenuBarAgent needs between letting one assertion go and taking the next.
    private let restoreDelay: TimeInterval = 2.5
    /// The longest macOS has been seen to take to lay the bar out again, under load.
    private let restoreGrace: TimeInterval = 25
    /// How long a click waits for a first reading of the bar when there is none.
    private let firstReadingWait: TimeInterval = 3.0
    /// An item that has never reported a frame still takes room; this is a plain guess.
    private static let unknownItemWidth: CGFloat = 24

    // MARK: - Reading the bar

    private let restriction = VisibilityRestriction()
    /// The last scan, whatever the bar was doing when it was taken.
    private var snapshot = MenuBarSnapshot()
    /// The last trusted reading of the normal bar: what is hidden, and every width.
    private(set) var normalBar: MenuBarSnapshot?
    /// The room measured from that reading, kept beside it so a click measures nothing
    /// itself: on a screen without a notch the measure reads the front app's menus
    /// through Accessibility, and a click must not do that on the main thread.
    private var normalRoom: Room?
    /// What the last reading made of the bar: every item and whether macOS was drawing it.
    ///
    /// Frames are not compared: an item such as Stats changes width every second, so a
    /// bar with one in it would never hold perfectly still. What has to hold still is
    /// the answer we act on.
    private var previousReading: Set<String> = []
    private var settledStreak = 0
    /// When the first scan of the streak that is running was taken, and the last.
    private var streakStartedAt: Date?
    private var lastScanAt: Date?
    /// Apple's own items as last seen in a normal bar, numbered or not. Every one of
    /// them is waited for when the bar comes back.
    ///
    /// AirDrop and the audio pill have no number and come back three or four seconds
    /// after the rest. A reading taken before they are back sees macOS drawing a
    /// normally hidden item in the room they will take, and calls that item visible. No
    /// click is slowed by the wait: a click during the return waits only until the moment
    /// MenuBarAgent needs after a release, and cuts its pages from the last trusted
    /// reading. Proved on macOS 27.0.
    private var knownAgentItems: Set<String> = []
    /// Every item as last seen, with whether it was hidden then. Heavy apps (Electron,
    /// the JVM) miss a scan now and then, and an app that misses one has not left the bar.
    private var lastSeen: [String: (item: MenuBarItem, isHidden: Bool, at: Date, epoch: Int)] = [:]
    private let sightingMemory: TimeInterval = 20
    /// Bumped whenever the bar changes hands. Sightings from an earlier epoch say nothing
    /// about the bar now, so they are never mixed in.
    private var epoch = 0
    /// Every item seen on screen since the bar last changed hands. A heavy app misses a
    /// scan now and then, and one missed scan must never make a page look too big.
    private var drawnEver: Set<String> = []
    /// macOS's own overflow button as last seen since the bar last changed hands.
    ///
    /// One scan in a while comes back without it. The button is what says a stale frame
    /// to its left belongs to an item macOS is not drawing, so a scan that misses it
    /// makes a hidden item whose stale frame happens to overlap nothing look visible.
    /// The bar does not gain or lose the button without changing hands, so the last one
    /// seen in this epoch stands in for a missing one.
    private var rememberedOverflowButton: OverflowButton?
    /// Every app that has answered a scan at all since the bar last changed hands.
    ///
    /// An app that has never answered has told us nothing: its items are not drawn as far
    /// as we can see, but they are not known to be missing either, so nothing is repaired
    /// on its account. A heavy app (Electron, the JVM) under load does this for seconds.
    private var answeredEver: Set<String> = []
    /// The apps known to own a status item, so a quick scan asks only them.
    private var registryBundles: Set<String> = []
    private var registryPIDs: Set<pid_t> = []
    /// Whether a full scan has filled the registry yet. Until one has, a quick scan
    /// would ask almost no one and its empty answer would read like a bar with nothing
    /// in it, so every scan is a full one until the first has landed.
    private var isRegistryFilled = false
    private var isScanning = false
    private var lastIdleScan: Date?

    // MARK: - What is hidden, remembered

    /// What the last trusted reading found hidden, kept for a day across launches.
    ///
    /// Replaced whole at every trusted reading, so it is always that one reading and
    /// never a pile of old ones. Its only use is a click before any reading exists, which
    /// is what a launch in a full-screen space gives: there the menu bar is hidden and
    /// cannot be read at all.
    private var rememberedHidden: [String: Date] = [:] {
        didSet {
            guard rememberedHidden.keys.sorted() != oldValue.keys.sorted() else { return }
            UserDefaults.standard.set(rememberedHidden.mapValues(\.timeIntervalSince1970), forKey: Self.hiddenBundlesKey)
        }
    }
    private let hiddenMemory: TimeInterval = 24 * 60 * 60
    private static let hiddenBundlesKey = "KnownHiddenBundles"

    /// The pages' ingredients as of the last trusted reading, kept across launches.
    ///
    /// In a full-screen space the menu bar is hidden and cannot be read at all, so a
    /// click there has nothing fresh to go on; this is what it falls back to.
    private struct SavedPlan: Codable, Sendable {
        var groups: [ItemGroup]
        var room: Room
        var savedAt: Date
    }
    private var savedPlan: SavedPlan?
    private var savedPlanData: Data?
    private static let savedPlanKey = "LastHiddenPlan"

    // MARK: - Room

    /// Lowered, never raised, when a page turns out too big for the room as measured.
    /// Never kept across launches: the room it corrects is measured afresh each time.
    private var roomCap: CGFloat?
    /// The room worked out for the page that is up, for the self-check.
    private(set) var lastRoom: Room?

    // MARK: - Tasks and timers

    private var idleTimer: Timer?
    private var registryTimer: Timer?
    private var revertMonitor: Timer?
    private var settleTask: Task<Void, Never>?
    private var settleGeneration = 0
    private var returnTask: Task<Void, Never>?
    /// When the assertion was let go of. Nil while a page is up.
    private var releasedAt: Date?
    private var observers: [NSObjectProtocol] = []
    private var showingSince: Date?
    private var awaySince: Date?
    private var windowBaseline: Set<CGWindowID> = []
    private var applySeconds: TimeInterval = 0
    /// When the page that is up was asked for, so the self-check can say how long macOS
    /// took to draw it.
    private var appliedAt = Date.now
    /// What the page that is up did, for the self-check.
    private(set) var lastPageReport: PageReport?
    /// Every judgement made since the last click, so a page that was re-cut shows each try.
    private(set) var pageJudgements: [PageReport] = []

    // MARK: - What the outside asks

    var isShowing: Bool {
        if case .showing = state { return true }
        return false
    }

    var pages: [Page] {
        if case .showing(let pages, _) = state { return pages }
        return []
    }

    var pageIndex: Int {
        if case .showing(_, let index) = state { return index }
        return 0
    }

    var hasMorePages: Bool { pageIndex + 1 < pages.count }
    var isRestrictionAvailable: Bool { VisibilityRestriction.isAvailable }
    /// What MenuBarAgent said about the last page, for the self-check.
    var restrictionError: String? { restriction.lastError }
    var isAssertionConfirmed: Bool { restriction.isConfirmed }
    var confirmLatency: TimeInterval? { restriction.confirmLatency }
    var hasOverflowButton: Bool { snapshot.overflowButtonFrame != nil }
    var overflowButtonFrame: CGRect? { snapshot.overflowButtonFrame }
    var isScanSettled: Bool {
        guard settledStreak >= settledScans, let streakStartedAt, let lastScanAt else { return false }
        return lastScanAt.timeIntervalSince(streakStartedAt) >= settledSpan
    }
    /// How the pages are cut, for the self-check to print.
    nonisolated static let pageOrderRule =
        "by the app's name, A to Z; an app too wide for the room is left out of the pages"

    init() {
        let stored = UserDefaults.standard.dictionary(forKey: Self.hiddenBundlesKey) as? [String: Double] ?? [:]
        rememberedHidden = stored.mapValues(Date.init(timeIntervalSince1970:))
        if let data = UserDefaults.standard.data(forKey: Self.savedPlanKey) {
            savedPlan = try? JSONDecoder().decode(SavedPlan.self, from: data)
            savedPlanData = data
        }
        watchForInterruptions()
    }

    // MARK: - Scanning

    func startPeriodicRefresh() {
        // The timer runs at the settling pace and holds itself back to the idle pace once
        // a reading exists: until one does, a click has nothing to go on, so the bar is
        // worth reading often.
        idleTimer = Timer.scheduledTimer(withTimeInterval: settlingInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, case .normal = self.state, !self.isScanning else { return }
                if self.normalBar == nil {
                    Task { [weak self] in await self?.refresh(full: false, speed: .settling) }
                    return
                }
                if let last = self.lastIdleScan, Date.now.timeIntervalSince(last) < self.idleInterval { return }
                self.lastIdleScan = .now
                Task { [weak self] in await self?.refresh(full: false, speed: .background) }
            }
        }
        // An app that has just started owning an item is only found by asking every app,
        // so the registry is filled again when apps come and go, and once a minute in case
        // an item appeared long after its app did.
        registryTimer = Timer.scheduledTimer(withTimeInterval: registryInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isScanning else { return }
                Task { [weak self] in await self?.refresh(full: true, speed: .background) }
            }
        }
        watchForApps()
        Task { [weak self] in await self?.refresh(full: true, speed: .background) }
    }

    func stopPeriodicRefresh() {
        idleTimer?.invalidate()
        idleTimer = nil
        registryTimer?.invalidate()
        registryTimer = nil
        settleTask?.cancel()
        settleTask = nil
        returnTask?.cancel()
        returnTask = nil
    }

    /// One scan and everything read from it. Only one runs at a time: a second one would
    /// only ask the same apps the same question and slow the first one down.
    @discardableResult
    private func refresh(full: Bool, speed: ItemScanner.Speed) async -> Bool {
        guard !isScanning else { return false }
        isScanning = true
        let whole = full || !isRegistryFilled
        let apps = whole ? ItemScanner.allApps() : ItemScanner.apps(bundles: registryBundles, pids: registryPIDs)
        let fresh = await ItemScanner.scan(apps, speed: speed)
        isScanning = false
        take(fresh, full: whole)
        return true
    }

    /// Files one scan: the registry, the sightings, whether the bar is holding still, and
    /// — when the bar is normal and holding still — what is hidden.
    private func take(_ scanned: MenuBarSnapshot, full: Bool) {
        var fresh = scanned
        if let button = fresh.overflowButton {
            rememberedOverflowButton = button
        } else {
            fresh.overflowButton = rememberedOverflowButton
        }
        snapshot = fresh
        // Only a normal bar says which apps own items. While a page is up the bar holds
        // the page's apps and no others, and a registry built from that would be blind to
        // every app the page left out.
        if full, case .normal = state {
            registryBundles = Set(fresh.items.compactMap(\.bundleIdentifier))
            registryPIDs = Set(fresh.items.map(\.ownerPID))
            isRegistryFilled = true
        }
        remember(fresh)

        // The reading is taken from everything seen since the bar last changed hands, so
        // one scan that a slow app misses does not look like the bar changing.
        let now = Date.now
        let reading = Set(currentSightings().map { "\($0.item.id)#\($0.isHidden)" })
        if !reading.isEmpty, reading == previousReading {
            settledStreak += 1
        } else {
            settledStreak = 1
            streakStartedAt = now
        }
        previousReading = reading
        lastScanAt = now

        guard case .normal = state, isScanSettled, isBarRestored else { return }
        let whole = merged(fresh)
        // macOS never hides one of its own numbered items: they are laid out first and
        // there is always room for them, and the overflow button appears for the items
        // it does hide. A reading that says one of them is hidden was taken while the bar
        // was still moving, and the room is measured from the same reading, so the whole
        // reading is dropped rather than half believed.
        let appleItemHidden = whole.items.contains { item in
            item.bundleIdentifier == MenuBarItem.menuBarAgent
                && Self.appleItemNumbers[item.identifier ?? ""] != nil
                && !whole.isOnScreen(item)
        }
        guard !appleItemHidden else { return }

        if normalBar == nil { EventLog.note("first trusted reading of the bar") }
        knownAgentItems = Self.agentItems(of: whole)
        normalBar = whole
        let room = measureRoom(in: whole)
        normalRoom = room
        let hidden = currentSightings()
            .filter(\.isHidden)
            .map(\.item)
            .sorted { ($0.frame?.minX ?? 0) < ($1.frame?.minX ?? 0) }
        hiddenItems = hidden

        // The memory is replaced whole, never added to: it is this reading and nothing
        // else, so a bundle that is no longer hidden leaves it at once.
        let bundles = Self.bundles(of: hidden)
        rememberedHidden = Dictionary(uniqueKeysWithValues: bundles.map { ($0, now) })
        save(groups: groups(for: Set(bundles), in: whole), room: room)
    }

    /// The normal bar as everything seen since the bar last changed hands makes it: the
    /// last scan, with the items a slow app left out of it put back.
    ///
    /// An app that misses one scan has not left the bar, and an item missing from the
    /// reading the room is measured from would make the room look bigger than it is.
    private func merged(_ fresh: MenuBarSnapshot) -> MenuBarSnapshot {
        let present = Set(fresh.items.map(\.id))
        var whole = fresh
        for seen in currentSightings() where !present.contains(seen.item.id) {
            whole.items.append(seen.item)
        }
        guard whole.items.count != fresh.items.count else { return fresh }
        whole.items.sort { ($0.frame?.minX ?? .infinity) < ($1.frame?.minX ?? .infinity) }
        return whole
    }

    /// Keeps the pages' ingredients for a launch that cannot read the bar. Written only
    /// when they change, so an idle bar costs no writing at all.
    private func save(groups: [ItemGroup], room: Room) {
        let plan = SavedPlan(groups: groups, room: room, savedAt: .now)
        guard let data = try? JSONEncoder().encode(plan) else { return }
        savedPlan = plan
        guard data != savedPlanData else { return }
        savedPlanData = data
        UserDefaults.standard.set(data, forKey: Self.savedPlanKey)
    }

    /// One scan on its own, for the self-check's timings.
    func scanNow(full: Bool) async -> (snapshot: MenuBarSnapshot, apps: Int, seconds: TimeInterval) {
        let apps = full || !isRegistryFilled
            ? ItemScanner.allApps()
            : ItemScanner.apps(bundles: registryBundles, pids: registryPIDs)
        let started = Date.now
        let scanned = await ItemScanner.scan(apps, speed: .settling)
        return (scanned, apps.count, Date.now.timeIntervalSince(started))
    }

    /// Reads the bar until it is normal again and a reading of it can be trusted.
    @discardableResult
    func waitForNormalBar(timeout: TimeInterval = 40) async -> Bool {
        let deadline = Date.now + timeout
        while Date.now < deadline {
            if case .normal = state, isScanSettled, isBarRestored, normalBar != nil { return true }
            await refresh(full: false, speed: .settling)
            if case .normal = state, isScanSettled, isBarRestored, normalBar != nil { return true }
            try? await Task.sleep(for: .seconds(settlingInterval))
        }
        return false
    }

    /// Why the bar is not being called settled, for the self-check.
    var settleReport: String {
        let agent = Self.agentItems(of: snapshot)
        let missingAgent = knownAgentItems.subtracting(agent)
        let flipping = previousReading.symmetricDifference(Set(currentSightings().map { "\($0.item.id)#\($0.isHidden)" }))
        return "streak=\(settledStreak) state=\(Self.name(of: state)) missingAppleItems=\(missingAgent.sorted().joined(separator: ", ")) changedSinceLastScan=\(flipping.sorted().joined(separator: ", "))"
    }

    // MARK: - Clicks

    /// Answers one click on the icon. The status item queues clicks, so this is never
    /// called twice at once, and a click is never dropped.
    func click() async -> ClickResult {
        EventLog.note("click, bar \(Self.name(of: state)), reading \(normalBar == nil ? "none" : "ready")")
        guard VisibilityRestriction.isAvailable else { return .unavailable }
        // A click during the return waits only for the moment MenuBarAgent needs between
        // letting one assertion go and taking the next, never for the bar to be called
        // normal again.
        if case .returning = state, let releasedAt {
            let remaining = restoreDelay - Date.now.timeIntervalSince(releasedAt)
            if remaining > 0 {
                EventLog.note(String(format: "click waits %.2f s for the return", remaining))
                try? await Task.sleep(for: .seconds(remaining))
            }
        }
        if case .showing(let pages, let index) = state {
            guard index + 1 < pages.count else {
                goBack()
                return .wentBack
            }
            pageJudgements = []
            apply(page: index + 1)
            return .shown
        }
        return await showFirstPage()
    }

    /// Cuts the hidden items into pages and puts the first one up.
    ///
    /// The pages come from the last trusted reading of the normal bar, which the
    /// background scans keep ready, so a click normally waits for nothing and reads
    /// nothing. Where no reading exists the bar is read for a moment, and failing that
    /// the plan kept from the last launch is used.
    ///
    /// An app whose items are wider than the room is left out of the pages, and its name
    /// is given to `onLeftOut` at the same moment the first page goes up. When every
    /// hidden app is too wide, no page goes up at all: the bar stays as it is and only
    /// the names are given.
    private func showFirstPage() async -> ClickResult {
        if normalBar == nil {
            let deadline = Date.now + firstReadingWait
            while normalBar == nil, Date.now < deadline {
                await refresh(full: false, speed: .settling)
                if normalBar != nil { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }

        let groups: [ItemGroup]
        let room: Room
        if let normal = normalBar, let measured = normalRoom {
            groups = hiddenGroups(in: normal)
            room = capped(measured)
        } else if let saved = savedPlan, !saved.groups.isEmpty {
            let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            let remembered = rememberedHidden.filter { Date.now.timeIntervalSince($0.value) < hiddenMemory }
            groups = saved.groups.filter {
                running.contains($0.bundleIdentifier) && remembered[$0.bundleIdentifier] != nil
            }
            room = capped(saved.room)
        } else {
            return .notReady
        }
        guard !groups.isEmpty else { return .nothingHidden }

        lastRoom = room
        let cut = Self.cutPages(groups, room: room)
        leftOut = cut.leftOut
        guard !cut.pages.isEmpty else {
            guard !leftOut.isEmpty else { return .nothingHidden }
            onLeftOut?(leftOut)
            return .tooWide
        }

        state = .showing(pages: cut.pages, index: 0)
        pageJudgements = []
        showingSince = .now
        windowBaseline = WindowWatch.ids()
        startRevertMonitor()
        apply(page: 0)
        if !leftOut.isEmpty {
            onLeftOut?(leftOut)
        }
        return .shown
    }

    /// Gives the bar back to macOS.
    func goBack() {
        goBack(reason: "asked to")
    }

    /// Gives the bar back at once. Every page keeps every numbered item of Apple's, so
    /// nothing has to come back before the assertion can be let go of.
    private func goBack(reason: String) {
        guard case .showing = state else { return }
        EventLog.note("bar goes back: \(reason)")
        lastReturnReason = reason
        settleTask?.cancel()
        settleTask = nil
        stopRevertMonitor()
        showingSince = nil
        release()
        onChange?()
    }

    /// Lets the assertion go and watches the bar lay itself out again.
    private func release() {
        restriction.release()
        releasedAt = .now
        state = .returning(since: .now)
        changedHands()
        watchReturn()
    }

    /// Nothing seen before the bar changed hands says anything about it afterwards.
    private func changedHands() {
        epoch += 1
        settledStreak = 0
        streakStartedAt = nil
        previousReading = []
        drawnEver = []
        answeredEver = []
        rememberedOverflowButton = nil
    }

    // MARK: - Putting a page up

    /// Asks MenuBarAgent for this page and answers at once; the page settles on its own.
    private func apply(page index: Int) {
        guard case .showing(let pages, _) = state, pages.indices.contains(index) else { return }
        let page = pages[index]
        state = .showing(pages: pages, index: index)
        releasedAt = nil
        changedHands()
        lastPageReport = nil
        let started = Date.now
        appliedAt = started
        restriction.apply(bundles: page.bundles, appleItems: page.appleItems)
        applySeconds = Date.now.timeIntervalSince(started)
        EventLog.note(String(format: "page %d of %d up: %@ (%.0f wide)", index + 1, pages.count,
                             page.groups.map(\.name).joined(separator: ", "), page.width))
        settleGeneration += 1
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            await self?.settle(page: index)
        }
        onChange?()
    }

    /// Reads the bar until the page holds still, then judges whether it was too big.
    ///
    /// The first read waits for macOS to have drawn the page; reads before that would
    /// only see the bar moving and cost CPU while the Mac is busy drawing it.
    private func settle(page index: Int) async {
        let started = Date.now
        var settled = false
        var drawnWholeSeconds: TimeInterval?
        try? await Task.sleep(for: .seconds(settlingDelay))
        if Task.isCancelled { return }
        while Date.now.timeIntervalSince(started) < pageSettleTimeout {
            await refresh(full: false, speed: .settling)
            if Task.isCancelled { return }
            guard case .showing(let pages, let current) = state, current == index,
                  pages.indices.contains(index) else { return }
            noteDrawn(pages[index])
            if drawnWholeSeconds == nil, pages[index].itemIds.isSubset(of: drawnEver) {
                drawnWholeSeconds = Date.now.timeIntervalSince(appliedAt)
            }
            if isScanSettled, restriction.isConfirmed, isDrawnWhole(pages[index]) {
                settled = true
                break
            }
            try? await Task.sleep(for: .seconds(settlingInterval))
        }
        if Task.isCancelled { return }
        guard case .showing(let pages, let current) = state, current == index,
              pages.indices.contains(index) else { return }
        let page = pages[index]
        // The very snapshot the judgement is made from, kept for the self-check.
        let laidOut = allowedOnly(page, in: snapshot)
        let drawn = page.itemIds.intersection(drawnEver)
        let (notDrawn, notAnswering, silentApps) = missing(from: page)
        let appleGone = appleItemsGone(from: page)
        let report = PageReport(
            index: index,
            names: page.groups.map(\.name),
            width: page.width,
            appleItems: page.appleItems,
            applySeconds: applySeconds,
            drawnWholeSeconds: drawnWholeSeconds,
            settleSeconds: Date.now.timeIntervalSince(started),
            settled: settled,
            drawn: drawn.sorted(),
            notDrawn: notDrawn.sorted(),
            notAnswering: notAnswering.sorted(),
            silentApps: silentApps,
            answeredApps: page.groups.count { answeredEver.contains($0.bundleIdentifier) },
            pageApps: page.groups.count,
            frames: Self.frameLines(of: laidOut),
            overflowButton: Self.describe(laidOut.overflowButtonFrame),
            hasOverflowButton: hasOverflowButton,
            assertionConfirmed: restriction.isConfirmed,
            confirmSeconds: restriction.confirmLatency,
            assertionError: restriction.lastError,
            appleItemsOnScreen: appleGone.isEmpty,
            appleItemsGone: appleGone,
            agentAnswered: answeredEver.contains(MenuBarItem.menuBarAgent),
            passed: notDrawn.isEmpty && !hasOverflowButton && appleGone.isEmpty
        )
        lastPageReport = report
        pageJudgements.append(report)
        EventLog.note(String(format: "page %d judged after %.2f s: settled=%d confirmed=%d drawn=%d/%d notDrawn=%@ overflowButton=%d appleGone=%@ drawnWhole=%@",
                             index + 1, report.settleSeconds, settled ? 1 : 0, restriction.isConfirmed ? 1 : 0,
                             drawn.count, page.itemIds.count, notDrawn.sorted().joined(separator: ","),
                             hasOverflowButton ? 1 : 0, appleGone.joined(separator: ","),
                             drawnWholeSeconds.map { String(format: "%.2f s", $0) } ?? "never"))
        // A page is only judged once the bar has stopped moving and MenuBarAgent has
        // confirmed the page; before that, what is drawn says nothing.
        guard isScanSettled, restriction.isConfirmed else { return }
        guard hasOverflowButton || !notDrawn.isEmpty else { return }
        if page.groups.count > 1 {
            split(pageAt: index)
        } else {
            leaveOut(pageAt: index)
        }
    }

    /// A page of one app that macOS still will not draw: there is nothing left to move
    /// off it and none of Apple's items may step aside for it, so the app is left out.
    ///
    /// The page is removed, the room is lowered for the rest of the session to just
    /// under the app's width, and the next page goes up at once, or the bar goes back if
    /// this was the last. The app's name is given to `onLeftOut`, as it would have been
    /// had the room been known before the first click.
    private func leaveOut(pageAt index: Int) {
        guard case .showing(var pages, _) = state, pages.indices.contains(index) else { return }
        let page = pages[index]
        guard page.groups.count == 1 else { return }
        roomCap = min(roomCap ?? .greatestFiniteMagnitude, page.width - 1)
        let names = page.groups.map(\.name)
        EventLog.note("page \(index + 1) left out: \(names.joined(separator: ", "))")
        leftOut += names
        pages.remove(at: index)
        // This runs inside the settling of the page being left out, so the task is let go
        // of before the next page starts a settling of its own.
        settleTask = nil
        if pages.indices.contains(index) {
            state = .showing(pages: pages, index: index)
            apply(page: index)
        } else {
            goBack(reason: "the last page was too wide for macOS to draw")
        }
        onLeftOut?(names)
    }

    /// A page macOS would not draw whole: its last app moves to a page of its own right
    /// after it, the shorter page goes up, and the room is lowered for the rest of the
    /// session so the pages still to come are not too big in the same way.
    ///
    /// A page of one app is never split. The shorter page is judged again after it goes
    /// up, and once it holds one app it is left as it is, so this cannot go round for ever.
    private func split(pageAt index: Int) {
        guard case .showing(var pages, let current) = state, pages.indices.contains(index) else { return }
        var page = pages[index]
        guard page.groups.count > 1 else { return }
        let tooBig = page.width
        let last = page.groups.removeLast()
        EventLog.note(String(format: "page %d split: %@ moves to its own page (%.0f was too wide)", index + 1, last.name, tooBig))
        pages[index] = page
        pages.insert(Page(groups: [last], appleItems: VisibilityRestriction.appleItems), at: index + 1)
        state = .showing(pages: pages, index: current)
        roomCap = min(roomCap ?? .greatestFiniteMagnitude, tooBig - 1)
        // This runs inside the settling of the page being split, so the task is let go of
        // before the shorter page starts a settling of its own.
        settleTask = nil
        apply(page: index)
    }

    /// Waits until the page that is up has settled and any repair of it is done.
    func pageSettled() async {
        var seen = -1
        while settleGeneration != seen {
            seen = settleGeneration
            await settleTask?.value
        }
    }

    /// Notes every item macOS is drawing under this page, and every app that answered.
    private func noteDrawn(_ page: Page) {
        answeredEver.formUnion(snapshot.answered)
        let laidOut = allowedOnly(page, in: snapshot)
        for item in laidOut.items where laidOut.isOnScreen(item) {
            drawnEver.insert(item.id)
        }
    }

    /// Whether the page is as drawn as it is going to get: every item is on screen, or
    /// its app has not answered a single scan since the page went up and so has said
    /// nothing about where its items are.
    private func isDrawnWhole(_ page: Page) -> Bool {
        page.groups.allSatisfy { group in
            !answeredEver.contains(group.bundleIdentifier)
                || Set(group.itemIds).isSubset(of: drawnEver)
        }
    }

    /// The page's items macOS is not drawing, split by whether their app has answered.
    ///
    /// Only an item whose app answered and was never seen on screen is really not drawn.
    /// An item whose app never answered is unknown, and nothing is repaired for it.
    private func missing(from page: Page) -> (notDrawn: Set<String>, notAnswering: Set<String>, silentApps: Int) {
        var notDrawn: Set<String> = []
        var notAnswering: Set<String> = []
        var silentApps = 0
        for group in page.groups {
            let unseen = Set(group.itemIds).subtracting(drawnEver)
            guard !unseen.isEmpty else { continue }
            if answeredEver.contains(group.bundleIdentifier) {
                notDrawn.formUnion(unseen)
            } else {
                notAnswering.formUnion(unseen)
                silentApps += 1
            }
        }
        return (notDrawn, notAnswering, silentApps)
    }

    /// The bar as this page leaves it, with the items the page does not allow left out.
    ///
    /// While the assertion holds, macOS lays out only the allowed apps' items and the
    /// numbered items of Apple's own that were asked for; everything else keeps the stale
    /// frame it last had, and those stale frames sit in the middle of the new layout
    /// rather than piled up to the left of it. They are left out here so that the proved
    /// test for a stale frame has only items macOS could be drawing to work with.
    /// Proved on macOS 27.0.
    private func allowedOnly(_ page: Page, in snapshot: MenuBarSnapshot) -> MenuBarSnapshot {
        let bundles = page.bundles
        var laidOut = snapshot
        laidOut.items = snapshot.items.filter { item in
            if item.isOwn { return true }
            guard let bundle = item.bundleIdentifier else { return false }
            guard bundle != MenuBarItem.menuBarAgent else {
                guard let identifier = item.identifier,
                      let number = Self.appleItemNumbers[identifier] else { return false }
                return page.appleItems.contains(number)
            }
            return bundles.contains(bundle)
        }
        return laidOut
    }

    /// The numbered items of Apple's own that this page keeps, that were drawn in the
    /// normal bar, and that have not been drawn once since the page went up.
    ///
    /// Nothing is gone while MenuBarAgent has not answered a single read: one run called
    /// every numbered item gone on a page where photographs showed all of them in place,
    /// and the agent had said nothing at all about its items the whole time that page was
    /// up. Silence is not absence.
    private func appleItemsGone(from page: Page) -> [String] {
        guard let normal = normalBar, answeredEver.contains(MenuBarItem.menuBarAgent) else { return [] }
        var gone: [String] = []
        for item in normal.items where item.bundleIdentifier == MenuBarItem.menuBarAgent {
            guard let identifier = item.identifier, let number = Self.appleItemNumbers[identifier],
                  page.appleItems.contains(number), normal.isOnScreen(item) else { continue }
            if !drawnEver.contains(item.id) {
                gone.append(identifier)
            }
        }
        return gone.sorted()
    }

    // MARK: - Cutting the pages

    /// The bundles the last trusted reading found hidden.
    func hiddenBundles() -> [String] {
        Self.bundles(of: hiddenItems).sorted()
    }

    private func hiddenGroups(in normal: MenuBarSnapshot) -> [ItemGroup] {
        groups(for: Set(hiddenBundles()), in: normal)
    }

    /// These bundles' items, grouped by app, in page order.
    ///
    /// Pages follow the apps' names, not the bar. A hidden item's frame is the one it had
    /// where it was last drawn, often on a page from an earlier click, so ordering by
    /// frame would shuffle the pages between one click and the next. All of an app's items
    /// are counted, hidden or not: the restriction allows whole apps, so macOS draws them
    /// all together and they all take room on the page. A remembered bundle with no items
    /// in the reading is left out.
    private func groups(for bundles: Set<String>, in normal: MenuBarSnapshot) -> [ItemGroup] {
        var byBundle: [String: [MenuBarItem]] = [:]
        for item in normal.items where item.isManageable {
            guard let bundle = item.bundleIdentifier, bundles.contains(bundle) else { continue }
            byBundle[bundle, default: []].append(item)
        }
        return byBundle
            .map { bundle, items in Self.group(bundle, items) }
            .sorted { first, second in
                let order = first.name.localizedCaseInsensitiveCompare(second.name)
                if order != .orderedSame { return order == .orderedAscending }
                return first.bundleIdentifier < second.bundleIdentifier
            }
    }

    private static func group(_ bundle: String, _ items: [MenuBarItem]) -> ItemGroup {
        ItemGroup(
            bundleIdentifier: bundle,
            name: items.first?.displayName ?? bundle,
            itemIds: items.map(\.id),
            width: items.reduce(0) { $0 + ($1.frame?.width ?? unknownItemWidth) }
        )
    }

    /// Cuts the hidden apps into pages that each fit the room, and names the apps that
    /// fit no page.
    ///
    /// macOS draws none of a page's items when the whole page does not fit beside the
    /// items that stay, so a page that is too big shows nothing at all. Proved on
    /// macOS 27.0. An app whose items are wider than the room on their own would need
    /// one of Apple's items to step aside, and none of them ever does, so it is left out
    /// of the pages and named instead.
    private static func cutPages(_ groups: [ItemGroup], room: Room) -> (pages: [Page], leftOut: [String]) {
        var pages: [Page] = []
        var current: [ItemGroup] = []
        var currentWidth: CGFloat = 0
        var leftOut: [String] = []

        for group in groups {
            if group.width > room.room {
                leftOut.append(group.name)
                continue
            }
            if !current.isEmpty, currentWidth + group.width > room.room {
                pages.append(Page(groups: current, appleItems: VisibilityRestriction.appleItems))
                current = []
                currentWidth = 0
            }
            current.append(group)
            currentWidth += group.width
        }
        if !current.isEmpty {
            pages.append(Page(groups: current, appleItems: VisibilityRestriction.appleItems))
        }
        return (pages, leftOut)
    }

    // MARK: - Room

    /// The room a page may take, from the last trusted reading of the normal bar.
    func roomNow() -> Room? {
        normalRoom.map(capped)
    }

    /// The room as measured, lowered by anything this session has learned about it.
    private func capped(_ room: Room) -> Room {
        var result = room
        if let roomCap, roomCap < result.room {
            result.room = roomCap
        }
        return result
    }

    /// Measures the room, all of it from the normal bar.
    ///
    /// The area is what macOS lays status items out in: right of the notch, or right of
    /// the front app's menus where there is no notch. Measured on macOS 27.0: the first
    /// item starts 12 points after the area begins and the last ends 23 points before the
    /// screen's right edge, and macOS keeps two of Apple's items 16 points apart.
    private func measureRoom(in normal: MenuBarSnapshot) -> Room {
        let screen = NSScreen.screens.first
        let areaWidth: CGFloat
        if let notchArea = screen?.auxiliaryTopRightArea?.width {
            areaWidth = notchArea
        } else if let screen, let menus = Self.menusRightEdge() {
            areaWidth = screen.frame.maxX - menus
        } else {
            areaWidth = screen?.frame.width ?? 0
        }
        let area = max(0, areaWidth - Self.leadingInset - Self.trailingInset)

        var stay: CGFloat = 0
        for item in normal.items where item.bundleIdentifier == MenuBarItem.menuBarAgent {
            guard let identifier = item.identifier, Self.appleItemNumbers[identifier] != nil,
                  normal.isOnScreen(item), let width = item.frame?.width else { continue }
            stay += width + Self.appleItemGap
        }
        // Our own icon stays through every page. It is read from the bar, not from the
        // status item, so the self-check works out the same numbers the app does.
        stay += normal.items.first(where: \.isOwn)?.frame?.width ?? 0

        let room = max(0, area - stay - Self.spacingSlack)
        return Room(area: area, stay: stay, room: room)
    }

    /// Where the front app's menus end, from Accessibility, for a screen without a notch.
    private static func menusRightEdge() -> CGFloat? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let menuBar: AXUIElement = AX.value(app, kAXMenuBarAttribute),
              let items: [AXUIElement] = AX.value(menuBar, kAXChildrenAttribute) else { return nil }
        return items.compactMap { AX.frame($0)?.maxX }.max()
    }

    /// The number MenuBarAgent knows each of Apple's own items by, proved on macOS 27.0
    /// one number at a time. 4 is keyboard brightness, which has no item in this bar.
    private static let appleItemNumbers: [String: Int] = [
        "com.apple.menuextra.battery": 0,
        "com.apple.menuextra.bluetooth": 1,
        "com.apple.menuextra.clock": 2,
        "com.apple.menuextra.display": 3,
        "com.apple.menuextra.sound": 5,
        "com.apple.menuextra.wifi": 6,
        "com.apple.menuextra.controlcenter": 8,
    ]
    /// The space macOS leaves between two of Apple's items, measured on macOS 27.0.
    private static let appleItemGap: CGFloat = 16
    /// The space before the first item and after the last, measured on macOS 27.0.
    private static let leadingInset: CGFloat = 12
    private static let trailingInset: CGFloat = 23
    /// Room left over for the spacing macOS puts between items of its own accord.
    private static let spacingSlack: CGFloat = 30

    // MARK: - Giving the bar back

    /// Gives the bar back once the user is done with it: the pointer has been away from
    /// the menu bar for a moment and nothing a page's item opened is still up.
    private func startRevertMonitor() {
        stopRevertMonitor()
        awaySince = nil
        revertMonitor = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isShowing else { return }
                if let showingSince = self.showingSince, Date.now.timeIntervalSince(showingSince) > self.maxShowing {
                    self.goBack(reason: "a page had been up for two minutes")
                    return
                }
                guard self.revertsWhenLeftAlone else { return }
                // A menu or popover hanging from the bar means the user is still in it.
                let isBusy = Self.isPointerInMenuBar()
                    || !WindowWatch.newPopups(since: self.windowBaseline).isEmpty
                if isBusy {
                    self.awaySince = nil
                } else if let awaySince = self.awaySince {
                    if Date.now.timeIntervalSince(awaySince) >= self.awayBeforeRevert {
                        self.goBack(reason: "the pointer had been away from the menu bar")
                    }
                } else {
                    self.awaySince = .now
                }
            }
        }
    }

    private func stopRevertMonitor() {
        revertMonitor?.invalidate()
        revertMonitor = nil
    }

    /// Reads the bar while it lays itself out again, and calls the return over once it has.
    private func watchReturn() {
        returnTask?.cancel()
        returnTask = Task { [weak self] in
            while true {
                guard let self else { return }
                guard case .returning = self.state, let releasedAt = self.releasedAt else { return }
                await self.refresh(full: false, speed: .settling)
                guard case .returning = self.state else { return }
                let waited = Date.now.timeIntervalSince(releasedAt)
                let done = (self.isScanSettled && self.isBarRestored && waited >= self.restoreDelay)
                    || waited > self.restoreGrace
                if done {
                    EventLog.note(String(format: "bar back to normal after %.2f s", waited))
                    self.state = .normal
                    // The reading that ended the return was taken while the state still
                    // said returning, so one more files what is hidden now.
                    await self.refresh(full: false, speed: .settling)
                    self.onChange?()
                    return
                }
                try? await Task.sleep(for: .seconds(self.settlingInterval))
            }
        }
    }

    /// Whether the bar is back to normal after a page: every one of Apple's own items is
    /// there again, AirDrop and the audio pill included, and the moment MenuBarAgent
    /// needs after a release has passed.
    private var isBarRestored: Bool {
        let agent = Self.agentItems(of: snapshot)
        guard !agent.isEmpty else { return false }
        if let releasedAt, Date.now.timeIntervalSince(releasedAt) < restoreDelay { return false }
        if knownAgentItems.isEmpty || knownAgentItems.isSubset(of: agent) { return true }
        // One of Apple's items that comes and goes must not hold this up for ever: past
        // the time a restore takes, the bar is as it is.
        let sinceRelease = releasedAt.map { Date.now.timeIntervalSince($0) } ?? .infinity
        return sinceRelease > restoreGrace
    }

    /// The bar also goes back when the user leaves this space, the screens change, or the
    /// Mac sleeps.
    private func watchForInterruptions() {
        let workspace = NSWorkspace.shared.notificationCenter
        let screenFrames = { NSScreen.screens.map(\.frame) }
        var knownScreens = screenFrames()
        observers += [
            workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.note("the space changed")
                    self?.goBack(reason: "the space changed")
                }
            },
            workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.note("the Mac is going to sleep")
                    self?.goBack(reason: "the Mac is going to sleep")
                }
            },
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // The bar reflowing posts this too, so only a real change counts.
                    let screens = screenFrames()
                    self?.note("the screen parameters were posted, changed=\(screens != knownScreens)")
                    guard screens != knownScreens else { return }
                    knownScreens = screens
                    self?.goBack(reason: "the screens changed to \(screens)")
                }
            },
        ]
    }

    /// Keeps a note of an interruption, for the self-check to print.
    private func note(_ what: String) {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-"
        interruptions.append(String(format: "+%.1f s %@, in front: %@, bar was %@",
                                    Date.now.timeIntervalSince(startedAt), what, front, Self.name(of: state)))
    }

    /// An app coming or going can add or remove a status item, and only a full scan finds
    /// the app it belongs to.
    private func watchForApps() {
        let workspace = NSWorkspace.shared.notificationCenter
        let refreshRegistry: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isScanning else { return }
                Task { [weak self] in await self?.refresh(full: true, speed: .background) }
            }
        }
        observers += [
            workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main, using: refreshRegistry),
            workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main, using: refreshRegistry),
        ]
    }

    // MARK: - Sightings

    /// Keeps what each item was last seen doing, and forgets items whose app has quit or
    /// that have not been seen for a while.
    private func remember(_ snapshot: MenuBarSnapshot) {
        let now = Date.now
        for item in snapshot.items where item.isManageable {
            lastSeen[item.id] = (item, !snapshot.isOnScreen(item), now, epoch)
        }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        lastSeen = lastSeen.filter { _, seen in
            now.timeIntervalSince(seen.at) < sightingMemory
                && running.contains(seen.item.bundleIdentifier ?? "")
        }
    }

    /// What every item has been seen doing since the bar last changed hands.
    private func currentSightings() -> [(item: MenuBarItem, isHidden: Bool, at: Date, epoch: Int)] {
        lastSeen.values.filter { $0.epoch == epoch }
    }

    // MARK: - Small shared pieces

    private static func isPointerInMenuBar() -> Bool {
        let location = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }) else { return false }
        let barHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
        return location.y >= screen.frame.maxY - barHeight
    }

    private static func bundles(of items: [MenuBarItem]) -> [String] {
        var seen = Set<String>()
        return items.compactMap { item -> String? in
            guard let bundle = item.bundleIdentifier, bundle != MenuBarItem.menuBarAgent,
                  bundle != Bundle.main.bundleIdentifier, seen.insert(bundle).inserted else { return nil }
            return bundle
        }
    }

    /// Every item MenuBarAgent draws for Apple, numbered or not.
    private static func agentItems(of snapshot: MenuBarSnapshot) -> Set<String> {
        Set(snapshot.items.filter { $0.bundleIdentifier == MenuBarItem.menuBarAgent }.map(\.id))
    }

    /// One line per item: where the bar says it is, and why it is not being drawn.
    static func frameLines(of snapshot: MenuBarSnapshot) -> [String] {
        snapshot.items.map { item in
            let frame = item.frame.map { String(format: "x=%.0f w=%.0f", $0.minX, $0.width) } ?? "no frame"
            let state = snapshot.occlusion(of: item).map { "hidden, \($0)" } ?? "on screen"
            return "\(item.id) \(frame) \(state)"
        }
    }

    static func describe(_ frame: CGRect?) -> String {
        frame.map { String(format: "x=%.0f w=%.0f", $0.minX, $0.width) } ?? "none"
    }

    private static func name(of state: BarState) -> String {
        switch state {
        case .normal: "normal"
        case .showing(_, let index): "showing page \(index + 1)"
        case .returning: "returning"
        }
    }
}
