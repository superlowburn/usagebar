import Foundation

public enum GeminiCompanion {
    public static let origin = "chrome-extension://jpglpccainidmolbjejpiofpojdgmeei/"
    public static let notification = Notification.Name("dev.usagebar.gemini.updated")
    public static let folder = Paths.supportDirectory.appendingPathComponent("Gemini Companion")
    private static let reading = Paths.supportDirectory.appendingPathComponent("gemini-quota.json")

    private struct Message: Decodable {
        struct Window: Decodable {
            let hours: Int
            let remaining: Double
            let reset: Double?
        }

        let windows: [Window]
    }

    static func decode(_ data: Data, now: Date) -> PlanQuota? {
        guard data.count <= 1024, let message = try? JSONDecoder().decode(Message.self, from: data),
              (1...2).contains(message.windows.count) else { return nil }
        var windows: [QuotaWindow] = []
        for item in message.windows.sorted(by: { $0.hours < $1.hours }) {
            guard [5, 168].contains(item.hours), (0...1).contains(item.remaining) else { return nil }
            let seconds = item.hours * 3600
            guard !windows.contains(where: { $0.windowSeconds == seconds }) else { return nil }
            let reset = item.reset.map(Date.init(timeIntervalSince1970:))
            if let reset, !(0...8 * 86400).contains(reset.timeIntervalSince(now)) { return nil }
            let weekly = item.hours == 168
            windows.append(QuotaWindow(id: weekly ? "gemini-weekly" : "gemini-5h",
                                       label: weekly ? "Weekly" : "5-hour",
                                       usedPercent: (1 - item.remaining) * 100,
                                       windowSeconds: seconds, resetsAt: reset))
        }
        return PlanQuota(provider: .gemini, planName: nil, windows: windows, fetchedAt: now, source: .live)
    }

    public static func load() -> PlanQuota? {
        guard let data = try? Data(contentsOf: reading),
              let quota = try? JSONDecoder().decode(PlanQuota.self, from: data),
              quota.provider == .gemini, quota.hasWindows else { return nil }
        return quota
    }

    public static func install() throws {
        guard let executable = Bundle.main.executableURL,
              let resources = Bundle.main.resourceURL?.appendingPathComponent("GeminiCompanion") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in ["manifest.json", "quota.js", "relay.js", "worker.js"] {
            let content = try Data(contentsOf: resources.appendingPathComponent(file))
            try content.write(to: folder.appendingPathComponent(file), options: .atomic)
        }
        let hosts = Paths.supportDirectory.deletingLastPathComponent()
            .appendingPathComponent("Google/Chrome/NativeMessagingHosts")
        try manager.createDirectory(at: hosts, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "name": "dev.usagebar.gemini", "description": "UsageBar Gemini quota",
            "path": executable.path, "type": "stdio", "allowed_origins": [origin]
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: .sortedKeys)
        try data.write(to: hosts.appendingPathComponent("dev.usagebar.gemini.json"), options: .atomic)
    }

    static func readMessage(input: FileHandle, now: Date) throws -> PlanQuota {
        let header = input.readData(ofLength: 4)
        guard header.count == 4 else { throw CocoaError(.fileReadCorruptFile) }
        let count = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
        guard (1...1024).contains(count) else { throw CocoaError(.fileReadCorruptFile) }
        let data = input.readData(ofLength: count)
        guard data.count == count, let quota = decode(data, now: now) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return quota
    }

    public static func receive(input: FileHandle, output: FileHandle) throws {
        let quota = try readMessage(input: input, now: Date())
        try SecureFile.writeAtomic0600(JSONEncoder().encode(quota), to: reading)
        DistributedNotificationCenter.default().postNotificationName(notification, object: nil, userInfo: nil, deliverImmediately: true)
        let reply = Data(#"{"ok":true}"#.utf8)
        try output.write(contentsOf: withUnsafeBytes(of: UInt32(reply.count).littleEndian) { Data($0) } + reply)
    }
}
