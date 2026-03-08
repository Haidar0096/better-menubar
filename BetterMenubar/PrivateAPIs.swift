import CoreGraphics

// MARK: - Types

typealias CGSConnectionID = Int32
typealias CGSSpaceID = size_t

struct CGSSpaceMask: OptionSet {
    let rawValue: UInt32
    static let includesCurrent = CGSSpaceMask(rawValue: 1 << 0)
    static let includesOthers = CGSSpaceMask(rawValue: 1 << 1)
    static let includesUser = CGSSpaceMask(rawValue: 1 << 2)
    static let allSpaces: CGSSpaceMask = [.includesUser, .includesOthers, .includesCurrent]
}

// MARK: - Private API Declarations

@_silgen_name("CGSMainConnectionID")
func CGSMainConnectionID() -> CGSConnectionID

@_silgen_name("CGSGetScreenRectForWindow")
func CGSGetScreenRectForWindow(
    _ cid: CGSConnectionID,
    _ wid: CGWindowID,
    _ outRect: inout CGRect
) -> CGError

@_silgen_name("CGSGetWindowCount")
func CGSGetWindowCount(
    _ cid: CGSConnectionID,
    _ targetCID: CGSConnectionID,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetOnScreenWindowCount")
func CGSGetOnScreenWindowCount(
    _ cid: CGSConnectionID,
    _ targetCID: CGSConnectionID,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetWindowList")
func CGSGetWindowList(
    _ cid: CGSConnectionID,
    _ targetCID: CGSConnectionID,
    _ count: Int32,
    _ list: UnsafeMutablePointer<CGWindowID>,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetOnScreenWindowList")
func CGSGetOnScreenWindowList(
    _ cid: CGSConnectionID,
    _ targetCID: CGSConnectionID,
    _ count: Int32,
    _ list: UnsafeMutablePointer<CGWindowID>,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetProcessMenuBarWindowList")
func CGSGetProcessMenuBarWindowList(
    _ cid: CGSConnectionID,
    _ targetCID: CGSConnectionID,
    _ count: Int32,
    _ list: UnsafeMutablePointer<CGWindowID>,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetActiveSpace")
func CGSGetActiveSpace(_ cid: CGSConnectionID) -> CGSSpaceID

@_silgen_name("CGSCopySpacesForWindows")
func CGSCopySpacesForWindows(
    _ cid: CGSConnectionID,
    _ mask: CGSSpaceMask,
    _ windowIDs: CFArray
) -> Unmanaged<CFArray>?

// MARK: - Bridging

enum Bridging {
    static func getWindowFrame(for windowID: CGWindowID) -> CGRect? {
        var rect = CGRect.zero
        let result = CGSGetScreenRectForWindow(CGSMainConnectionID(), windowID, &rect)
        guard result == .success else { return nil }
        return rect
    }

    struct WindowListOption: OptionSet, Sendable {
        let rawValue: Int
        static let onScreen = WindowListOption(rawValue: 1 << 0)
        static let menuBarItems = WindowListOption(rawValue: 1 << 1)
        static let activeSpace = WindowListOption(rawValue: 1 << 2)
    }

    static func getWindowList(option: WindowListOption = []) -> [CGWindowID] {
        let list = if option.contains(.menuBarItems) {
            if option.contains(.onScreen) {
                getOnScreenMenuBarWindowList()
            } else {
                getMenuBarWindowList()
            }
        } else if option.contains(.onScreen) {
            getOnScreenWindowList()
        } else {
            getWindowList()
        }
        return if option.contains(.activeSpace) {
            list.filter { isWindowOnActiveSpace($0) }
        } else {
            list
        }
    }

    static func isWindowOnActiveSpace(_ windowID: CGWindowID) -> Bool {
        getSpaceList(for: windowID).contains(activeSpaceID)
    }
}

// MARK: - Private Helpers

private extension Bridging {
    static var activeSpaceID: CGSSpaceID {
        CGSGetActiveSpace(CGSMainConnectionID())
    }

    static func getWindowCount() -> Int {
        var count: Int32 = 0
        _ = CGSGetWindowCount(CGSMainConnectionID(), 0, &count)
        return Int(count)
    }

    static func getOnScreenWindowCount() -> Int {
        var count: Int32 = 0
        _ = CGSGetOnScreenWindowCount(CGSMainConnectionID(), 0, &count)
        return Int(count)
    }

    static func getWindowList() -> [CGWindowID] {
        let windowCount = getWindowCount()
        var list = [CGWindowID](repeating: 0, count: windowCount)
        var realCount: Int32 = 0
        let result = CGSGetWindowList(CGSMainConnectionID(), 0, Int32(windowCount), &list, &realCount)
        guard result == .success else { return [] }
        return [CGWindowID](list[..<Int(realCount)])
    }

    static func getOnScreenWindowList() -> [CGWindowID] {
        let windowCount = getOnScreenWindowCount()
        var list = [CGWindowID](repeating: 0, count: windowCount)
        var realCount: Int32 = 0
        let result = CGSGetOnScreenWindowList(CGSMainConnectionID(), 0, Int32(windowCount), &list, &realCount)
        guard result == .success else { return [] }
        return [CGWindowID](list[..<Int(realCount)])
    }

    static func getMenuBarWindowList() -> [CGWindowID] {
        let windowCount = getWindowCount()
        var list = [CGWindowID](repeating: 0, count: windowCount)
        var realCount: Int32 = 0
        let result = CGSGetProcessMenuBarWindowList(CGSMainConnectionID(), 0, Int32(windowCount), &list, &realCount)
        guard result == .success else { return [] }
        return [CGWindowID](list[..<Int(realCount)])
    }

    static func getOnScreenMenuBarWindowList() -> [CGWindowID] {
        let onScreenList = Set(getOnScreenWindowList())
        return getMenuBarWindowList().filter(onScreenList.contains)
    }

    static func getSpaceList(for windowID: CGWindowID) -> [CGSSpaceID] {
        guard let spaces = CGSCopySpacesForWindows(CGSMainConnectionID(), .allSpaces, [windowID] as CFArray) else {
            return []
        }
        guard let spaceIDs = spaces.takeRetainedValue() as? [CGSSpaceID] else {
            return []
        }
        return spaceIDs
    }
}
