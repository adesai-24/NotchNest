import AppKit

/// Reads account limits over the local Codex app-server's stdio protocol.
@Observable @MainActor
final class CodexUsage {
    static let shared = CodexUsage()
    enum Row: Sendable {
        case window(title: String, used: Double, resets: Date?)
        case detail(String)
    }

    private(set) var rows: [Row] = []
    private(set) var message = "Reading Codex usage…"
    private(set) var updatedAt: Date?
    private(set) var loading = false
    private var nextRead = Date.distantPast

    func refresh(force: Bool = false) {
        guard !loading, force || Date() >= nextRead else { return }
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
        let paths: [String?] = [app?.appendingPathComponent("Contents/Resources/codex").path,
                     "/Applications/Codex.app/Contents/Resources/codex",
                     "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        guard let path = paths.compactMap({ $0 }).first(where: FileManager.default.isExecutableFile(atPath:)) else {
            message = "Install the Codex Mac app or CLI to see usage here."
            return
        }
        loading = true
        Task {
            defer { loading = false }
            do {
                rows = try await Task.detached { try Self.read(path: path) }.value
                updatedAt = .now
                message = rows.isEmpty ? "Codex reported no usage limits." : ""
                nextRead = Date().addingTimeInterval(60)
            } catch {
                rows = []
                updatedAt = nil
                message = "Usage unavailable. Check that Codex is signed in, or open the usage dashboard."
                nextRead = Date().addingTimeInterval(10)
            }
        }
    }

    private nonisolated static func read(path: String) throws -> [Row] {
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["app-server"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: stop)
        defer {
            stop.cancel()
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        func send(_ line: String) throws { try writer.write(contentsOf: Data((line + "\n").utf8)) }
        try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"notchnest","title":"NotchNest","version":"1"}}}"#)
        var buffer = Data()
        while buffer.count < 2_000_000 {
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty else { break }
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<end])
                buffer.removeSubrange(...end)
                guard let response = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let id = response["id"] as? Int else { continue }
                guard response["error"] == nil else { throw CocoaError(.fileReadUnknown) }
                if id == 1 {
                    try send(#"{"method":"initialized"}"#)
                    try send(#"{"id":2,"method":"account/rateLimits/read","params":{}}"#)
                } else if id == 2, let result = response["result"] as? [String: Any] {
                    return parseRows(result)
                }
            }
        }
        throw CocoaError(.fileReadUnknown)
    }

    private nonisolated static func parseRows(_ result: [String: Any]) -> [Row] {
        var buckets = result["rateLimitsByLimitId"] as? [String: [String: Any]] ?? [:]
        if let base = result["rateLimits"] as? [String: Any] {
            let id = base["limitId"] as? String ?? "codex"
            if buckets[id] == nil { buckets[id] = base }
        }
        var rows: [Row] = []
        for id in buckets.keys.sorted() {
            guard let bucket = buckets[id] else { continue }
            let name = bucket["limitName"] as? String ?? id
            for key in ["primary", "secondary"] {
                guard let window = bucket[key] as? [String: Any], let used = window["usedPercent"] as? Double, used.isFinite else { continue }
                let minutes = window["windowDurationMins"] as? Int ?? 0
                let label: String
                switch minutes {
                case 10080: label = "This week"
                case 300: label = "Current session"
                case 0: label = key.capitalized
                case let m where m % 60 == 0: label = "\(m / 60)-hour"
                default: label = "\(minutes)-minute"
                }
                let resets = (window["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
                let title = id == "codex" ? label : "\(name) · \(label)"
                rows.append(.window(title: title, used: min(max(used, 0), 100), resets: resets))
            }
            if let credits = bucket["credits"] as? [String: Any] {
                if credits["unlimited"] as? Bool == true { rows.append(.detail("Unlimited credits")) }
                else if let balance = credits["balance"] as? String { rows.append(.detail("Credit balance: " + balance)) }
            }
            if let spend = bucket["individualLimit"] as? [String: Any], let used = spend["used"] as? String,
               let limit = spend["limit"] as? String {
                rows.append(.detail("\(name): \(used) of \(limit) \(spend["unit"] as? String ?? "credits") used"))
            }
        }
        return rows
    }
}
