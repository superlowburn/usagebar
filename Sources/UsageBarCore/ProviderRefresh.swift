import Foundation

public struct ProviderRefresh {
    private var deadlines: [ProviderKind: Date] = [:]
    private var attempts: [ProviderKind: Int] = [:]
    private var limited: Set<ProviderKind> = []

    public init() {}

    public var next: Date? { deadlines.values.min() }

    @MainActor
    public func schedule(_ action: @escaping @MainActor @Sendable () -> Void) -> Timer? {
        guard let next else { return nil }
        let timer = Timer(fire: next, interval: 0, repeats: false) { _ in
            Task { @MainActor in action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    public func due(at now: Date) -> Set<ProviderKind> {
        Set(deadlines.compactMap { $0.value <= now ? $0.key : nil })
    }

    public func rateLimited(_ kind: ProviderKind, at now: Date) -> Bool {
        limited.contains(kind) && (deadlines[kind] ?? .distantPast) > now
    }

    public func retryDate(_ kind: ProviderKind) -> Date? {
        attempts[kind] != nil || limited.contains(kind) ? deadlines[kind] : nil
    }

    public mutating func record(_ kind: ProviderKind, error: String?, reset: Date? = nil, now: Date, maintainSession: Bool = false) {
        let renewGemini = kind == .gemini && maintainSession
        deadlines[kind] = nil
        limited.remove(kind)
        let prior = attempts.removeValue(forKey: kind) ?? 0
        if let error, error != "token refreshed" {
            if error.contains("HTTP 429") {
                limited.insert(kind)
                deadlines[kind] = now.addingTimeInterval(900)
                return
            }
            let transient = ["HTTP 0", "HTTP 408", "HTTP 5", "Network unavailable", "Could not reach", "Could not read Gemini usage", "refresh request failed"]
            guard transient.contains(where: error.contains) || (renewGemini && error == GeminiWebClient.expiredSession) else { return }
        } else if renewGemini {
            let renewal = now.addingTimeInterval(GeminiWebClient.proactiveRotateInterval)
            let nextReset = reset?.addingTimeInterval(5) ?? .distantFuture
            deadlines[kind] = nextReset > now ? min(renewal, nextReset) : renewal
            return
        } else if let reset {
            let deadline = reset.addingTimeInterval(5)
            if deadline > now {
                deadlines[kind] = deadline
                return
            }
        } else {
            return
        }
        let delays: [TimeInterval] = [30, 120]
        guard prior < delays.count else { return }
        attempts[kind] = prior + 1
        deadlines[kind] = now.addingTimeInterval(delays[prior])
    }
}
