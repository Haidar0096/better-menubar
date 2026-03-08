import Cocoa
import ScreenCaptureKit

// MARK: - WindowInfo

struct WindowInfo: Sendable {
    let windowID: CGWindowID
    let frame: CGRect
    let title: String?
    let layer: Int
    let ownerPID: pid_t
    let ownerName: String?
    let isOnScreen: Bool

    var isMenuBarItem: Bool {
        layer == kCGStatusWindowLevel
    }

    private init?(dictionary: CFDictionary) {
        guard
            let info = dictionary as? [CFString: CFTypeRef],
            let windowID = info[kCGWindowNumber] as? CGWindowID,
            let boundsDict = info[kCGWindowBounds] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: boundsDict),
            let layer = info[kCGWindowLayer] as? Int,
            let ownerPID = info[kCGWindowOwnerPID] as? pid_t
        else {
            return nil
        }
        self.windowID = windowID
        self.frame = frame
        self.title = info[kCGWindowName] as? String
        self.layer = layer
        self.ownerPID = ownerPID
        self.ownerName = info[kCGWindowOwnerName] as? String
        self.isOnScreen = info[kCGWindowIsOnscreen] as? Bool ?? false
    }

    init?(windowID: CGWindowID) {
        let pointer = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: 1)
        pointer[0] = UnsafeRawPointer(bitPattern: UInt(windowID))
        guard let array = CFArrayCreate(kCFAllocatorDefault, pointer, 1, nil) else {
            pointer.deallocate()
            return nil
        }
        pointer.deallocate()
        guard
            let list = CGWindowListCreateDescriptionFromArray(array) as? [CFDictionary],
            let dictionary = list.first
        else {
            return nil
        }
        self.init(dictionary: dictionary)
    }
}

// MARK: - MenuBarItem

struct MenuBarItem: Identifiable, Sendable {
    let windowID: CGWindowID
    let frame: CGRect
    let title: String?
    let ownerPID: pid_t
    let ownerName: String?
    let isOnScreen: Bool
    let bundleIdentifier: String?

    var id: CGWindowID { windowID }

    nonisolated var owningApplication: NSRunningApplication? {
        NSRunningApplication(processIdentifier: ownerPID)
    }

    var displayName: String {
        if let title, !title.isEmpty,
           title.range(of: #"^item-?\d+$"#, options: [.regularExpression, .caseInsensitive]) == nil {
            return title
        }
        return "Menu Bar Item"
    }

    var isImmovable: Bool {
        if ownerName == "Window Server" { return true }
        guard let bid = bundleIdentifier else { return false }
        if bid == "com.apple.controlcenter" {
            return title == "BentoBox" || title == "Siri"
        }
        return false
    }

    init?(windowID: CGWindowID) {
        guard let window = WindowInfo(windowID: windowID), window.isMenuBarItem else {
            return nil
        }
        self.windowID = window.windowID
        self.frame = window.frame
        self.title = window.title
        self.ownerPID = window.ownerPID
        self.ownerName = window.ownerName
        self.isOnScreen = window.isOnScreen
        self.bundleIdentifier = NSRunningApplication(processIdentifier: window.ownerPID)?.bundleIdentifier
    }

    static func getMenuBarItems(activeSpaceOnly: Bool) -> [MenuBarItem] {
        var option: Bridging.WindowListOption = [.menuBarItems]
        if activeSpaceOnly {
            option.insert(.activeSpace)
        }
        return Bridging.getWindowList(option: option)
            .compactMap { MenuBarItem(windowID: $0) }
            .sorted { $0.frame.maxX < $1.frame.maxX }
    }
}

// MARK: - ScreenCapture

@_silgen_name("CGWindowListCreateImageFromArray")
private func CGWindowListCreateImageFromArray(
    _ screenBounds: CGRect,
    _ windowArray: CFArray,
    _ imageOption: CGWindowImageOption
) -> CGImage?

enum ScreenCapture {
    static func captureWindows(_ windowIDs: [CGWindowID], option: CGWindowImageOption = []) -> CGImage? {
        guard !windowIDs.isEmpty else { return nil }
        let pointer = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: windowIDs.count)
        for (index, windowID) in windowIDs.enumerated() {
            pointer[index] = UnsafeRawPointer(bitPattern: UInt(windowID))
        }
        guard let windowArray = CFArrayCreate(kCFAllocatorDefault, pointer, windowIDs.count, nil) else {
            pointer.deallocate()
            return nil
        }
        pointer.deallocate()
        return CGWindowListCreateImageFromArray(.null, windowArray, option)
    }

    static func captureWindow(_ windowID: CGWindowID, option: CGWindowImageOption = []) -> CGImage? {
        captureWindows([windowID], option: option)
    }

    static func checkPermissions() -> Bool {
        for item in MenuBarItem.getMenuBarItems(activeSpaceOnly: true) {
            if item.owningApplication == .current { continue }
            return item.title != nil
        }
        return CGPreflightScreenCaptureAccess()
    }

    static func requestPermissions() {
        if #available(macOS 15.0, *) {
            SCShareableContent.getWithCompletionHandler { _, _ in }
        } else {
            CGRequestScreenCaptureAccess()
        }
    }
}

// MARK: - CGImage Monochrome Detection

extension CGImage {
    /// Returns true if the image is effectively grayscale (no significant color).
    /// Used to decide between template rendering (monochrome icons like Wi-Fi)
    /// and original rendering (colored icons like Siri).
    var isEffectivelyMonochrome: Bool {
        let sampleSize = 16
        guard let context = CGContext(
            data: nil,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return true }

        context.draw(self, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        guard let data = context.data else { return true }
        let ptr = data.bindMemory(to: UInt8.self, capacity: sampleSize * sampleSize * 4)

        var coloredCount = 0
        let totalPixels = sampleSize * sampleSize

        for i in 0..<totalPixels {
            let offset = i * 4
            let r = Int(ptr[offset])
            let g = Int(ptr[offset + 1])
            let b = Int(ptr[offset + 2])
            let a = Int(ptr[offset + 3])

            guard a > 20 else { continue }

            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            if maxC - minC > 30 {
                coloredCount += 1
            }
        }

        return coloredCount < 5
    }
}
