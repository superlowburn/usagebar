import Foundation

public struct ModelPulseReading: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable, Equatable {
        case green
        case yellow
        case red
    }

    public let provider: ProviderKind
    public let status: Status
    public let verdict: String
    public let summary: String
    public let crowdVotes1h: Int
    public let baselineRatio: Double?
    public let stale: Bool?

    private var missing: Bool { verdict.isEmpty || verdict.lowercased() == "no signal" }

    public var signalStatus: Status? { stale == true || missing ? nil : status }

    public var displayVerdict: String {
        if missing { return "No signal" }
        return stale == true ? verdict + " · stale" : verdict
    }

    public init(
        provider: ProviderKind,
        status: Status,
        verdict: String,
        summary: String,
        crowdVotes1h: Int = 0,
        baselineRatio: Double? = nil,
        stale: Bool = false
    ) {
        self.provider = provider
        self.status = status
        self.verdict = verdict
        self.summary = summary
        self.crowdVotes1h = crowdVotes1h
        self.baselineRatio = baselineRatio
        self.stale = stale
    }

    public var tooltip: String {
        var parts = ["IsItLobotomized: \(verdict)"]
        if let ratio = baselineRatio, ratio >= 1.5 {
            parts.append(String(format: "%.1f× normal complaints", ratio))
        }
        if crowdVotes1h > 0 {
            parts.append("\(crowdVotes1h) felt this (1h)")
        }
        if !summary.isEmpty {
            parts.append(summary)
        }
        parts.append("Click to open isitlobotomized.automadic.ai")
        return parts.joined(separator: " · ")
    }
}

public enum LoboPulseClient {
    public static let endpoint = URL(string: "https://isitlobotomized.automadic.ai/api/pulse")!
    public static let siteURL = URL(string: "https://isitlobotomized.automadic.ai")!

    private struct ResponsePayload: Decodable {
        let models: [ModelItem]
    }

    private struct ModelItem: Decodable {
        let id: String
        let status: String
        let verdict: String
        let summary: String
        let crowdVotes1h: Int?
        let baselineRatio: Double?
        let stale: Bool?
    }

    public static func mapProvider(_ modelId: String) -> ProviderKind? {
        switch modelId.lowercased() {
        case "claude": return .claude
        case "chatgpt": return .codex
        case "gemini": return .gemini
        case "deepseek": return .deepseek
        default: return nil
        }
    }

    public static func decode(_ data: Data) throws -> [ProviderKind: ModelPulseReading] {
        let payload = try JSONDecoder().decode(ResponsePayload.self, from: data)
        var out: [ProviderKind: ModelPulseReading] = [:]
        for item in payload.models {
            guard let kind = mapProvider(item.id),
                  let status = ModelPulseReading.Status(rawValue: item.status.lowercased()) else {
                continue
            }
            out[kind] = ModelPulseReading(
                provider: kind,
                status: status,
                verdict: item.verdict,
                summary: item.summary,
                crowdVotes1h: item.crowdVotes1h ?? 0,
                baselineRatio: item.baselineRatio,
                stale: item.stale ?? false
            )
        }
        return out
    }

    public static func fetch(url: URL = endpoint, timeout: TimeInterval = 65) async -> [ProviderKind: ModelPulseReading] {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("UsageBar/1.0 (+https://isitlobotomized.automadic.ai)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return [:]
            }
            return (try? decode(data)) ?? [:]
        } catch {
            return [:]
        }
    }
}

/// Last known pulse readings, persisted so badges appear immediately on launch
/// and survive the ~19s cold-cache latency of the live endpoint.
public enum LoboPulseCache {
    private static let key = "loboPulseCache.v1"

    public static func load() -> [ProviderKind: ModelPulseReading] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let readings = try? JSONDecoder().decode([ProviderKind: ModelPulseReading].self, from: data) else {
            return [:]
        }
        return readings
    }

    public static func save(_ readings: [ProviderKind: ModelPulseReading]) {
        guard let data = try? JSONEncoder().encode(readings) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
