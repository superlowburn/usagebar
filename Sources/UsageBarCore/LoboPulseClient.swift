import Foundation

public struct ModelPulseReading: Sendable, Equatable {
    public enum Status: String, Sendable, Equatable {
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

    public init(
        provider: ProviderKind,
        status: Status,
        verdict: String,
        summary: String,
        crowdVotes1h: Int = 0,
        baselineRatio: Double? = nil
    ) {
        self.provider = provider
        self.status = status
        self.verdict = verdict
        self.summary = summary
        self.crowdVotes1h = crowdVotes1h
        self.baselineRatio = baselineRatio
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
                baselineRatio: item.baselineRatio
            )
        }
        return out
    }

    public static func fetch(url: URL = endpoint, timeout: TimeInterval = 5) async -> [ProviderKind: ModelPulseReading] {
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
