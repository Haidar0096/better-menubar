import Foundation

/// One line per thing the bar did, appended to ~/Library/Logs/BetterMenubar/events.log,
/// so a test by hand can be read back afterwards. Cheap: one small write per event.
nonisolated enum EventLog {
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Logs/BetterMenubar/events.log")
    private static let queue = DispatchQueue(label: "com.perfektion.BetterMenubar.eventlog", qos: .utility)
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func note(_ text: String) {
        let line = "\(formatter.string(from: .now)) \(text)\n"
        queue.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: url) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
                try? handle.close()
            } else {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }
}
