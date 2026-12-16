import Foundation

extension PlanQuota {
    var reliable: Bool { isLive && (error == nil || error == "token refreshed") }

    public func isCurrent(now: Date, maxAge: TimeInterval) -> Bool {
        reliable && hasWindows && now.timeIntervalSince(fetchedAt) <= maxAge &&
            windows.allSatisfy { ($0.resetsAt ?? .distantFuture) > now }
    }

    func risk(since previous: PlanQuota?) -> (window: QuotaWindow, date: Date)? {
        guard reliable, let previous, previous.reliable, previous.provider == provider,
              previous.planName == planName else { return nil }
        let elapsed = fetchedAt.timeIntervalSince(previous.fetchedAt)
        guard (600...3600).contains(elapsed) else { return nil }
        return windows.compactMap { window -> (window: QuotaWindow, date: Date)? in
            guard let reset = window.resetsAt, window.leftPercent > 0, window.leftPercent <= 20,
                  let old = previous.windows.first(where: {
                      $0.id == window.id && $0.scope == window.scope && $0.resetsAt == reset
                  }), old.leftPercent > window.leftPercent else { return nil }
            let seconds = elapsed * window.leftPercent / (old.leftPercent - window.leftPercent)
            let date = fetchedAt.addingTimeInterval(seconds)
            guard date < reset, seconds <= 2 * elapsed else { return nil }
            return (window, date)
        }.min { $0.date < $1.date }
    }
}

public enum GeminiConnection {
    case connected, disconnected, expired, stale, unverified

    public init(quota: PlanQuota?, saved: Bool, now: Date, maxAge: TimeInterval) {
        if quota?.error?.localizedCaseInsensitiveContains("expired") == true {
            self = .expired
        } else if let quota, quota.hasWindows {
            self = quota.isCurrent(now: now, maxAge: maxAge) ? .connected : .stale
        } else {
            self = saved ? .unverified : .disconnected
        }
    }
}

public struct Glance: Identifiable {
    public let id: ProviderKind
    public var value = "—"
    public var subtitle = "Checking…"
    public var stale = false
    public var alert: String?
    public var canSuggest = false
    public var left: Double?
    public var lastKnownLeft: Double?
    public var deadline: Date?
    public var reset: Date?
    public var windowKey: String?
    public var retrying = false
    public var needsReconnect = false
    public var prepaidAvailable = false
    public var performance: String?
    public var degraded = false

    public init(kind: ProviderKind, quota: PlanQuota? = nil, previous: PlanQuota? = nil,
                balance: BalanceReading? = nil, burn: BurnEstimate? = nil,
                pulse: ModelPulseReading.Status? = nil, now: Date, maxAge: TimeInterval) {
        id = kind
        if pulse == .yellow { performance = "Mixed performance reports" }
        degraded = pulse == .red
        if degraded { performance = "Performance issues reported" }
        if kind == .deepseek {
            guard let balance else { return }
            guard balance.error == nil else {
                stale = true
                needsReconnect = Self.isAuthFailure(balance.error)
                subtitle = "Balance unavailable"
                if balance.isLastReading {
                    value = String(format: "%@%.2f", balance.symbol, balance.total)
                    subtitle = "Last known · " + Format.relative(balance.fetchedAt, now: now)
                }
                return
            }
            value = String(format: "%@%.2f", balance.symbol, balance.total)
            stale = now.timeIntervalSince(balance.fetchedAt) > maxAge
            prepaidAvailable = !stale && balance.isAvailable && balance.total > 0
            if stale {
                subtitle = "Last known · " + Format.relative(balance.fetchedAt, now: now)
            } else if !balance.isAvailable || balance.total <= 0 {
                alert = balance.total <= 0 ? "DeepSeek balance depleted" : "DeepSeek unavailable"
                subtitle = "Check prepaid account"
            } else if let days = burn?.daysLeft {
                subtitle = days < 1 ? "Less than a day left" : days < 1.5 ? "About a day left" : String(format: "About %.0f days left", days)
                if days < 1 { alert = "DeepSeek balance is low" }
            } else {
                subtitle = "Prepaid balance"
            }
            return
        }
        guard let quota else { return }
        guard let tightest = quota.tightest else {
            stale = true
            needsReconnect = Self.isAuthFailure(quota.error)
            subtitle = "Quota unavailable · see details"
            return
        }
        stale = !quota.isCurrent(now: now, maxAge: maxAge)
        if stale { needsReconnect = Self.isAuthFailure(quota.error) }
        var risk = stale || tightest.leftPercent == 0 ? nil : quota.risk(since: previous)
        if let date = risk?.date, date.timeIntervalSince(now) < 1 { risk = nil }
        let window = risk?.window ?? tightest
        let percent = window.leftPercent
        value = Self.percentText(percent) + " left"
        if stale {
            lastKnownLeft = percent
            subtitle = "Last known · " + Format.relative(quota.fetchedAt, now: now)
            return
        }
        left = percent
        reset = window.resetsAt
        windowKey = window.scope.map { "\(window.id).\($0)" } ?? window.id
        subtitle = window.displayLabel
        if let reset = window.resetsAt { subtitle += " · resets in " + Countdown.short(until: reset, now: now) }
        if percent == 0 {
            alert = "\(kind.displayName) limit reached"
            deadline = now
        } else if let risk {
            deadline = risk.date
            alert = "\(kind.displayName) may run out in " + Countdown.short(until: risk.date, now: now)
        } else if percent <= 20 {
            alert = "\(kind.displayName) has \(value)"
        }
        canSuggest = pulse == .green && alert == nil && risk == nil && tightest.leftPercent > 20
    }

    public static func percentText(_ left: Double) -> String {
        left > 0 && left < 1 ? "<1%" : String(format: "%.0f%%", left)
    }

    public static func isAuthFailure(_ error: String?) -> Bool {
        guard let error, !error.isEmpty else { return false }
        let markers = [
            "expired",
            "re-connect",
            "key rejected",
            "invalid api key",
            "not signed in",
            "no claude code credentials",
            "no ~/.codex/auth.json",
            "keychain"
        ]
        return markers.contains { error.localizedCaseInsensitiveContains($0) }
    }

    public static func displayError(_ error: String?) -> String? {
        guard var text = error?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        let suffix = " — showing last reading"
        while text.hasSuffix(suffix) {
            text.removeLast(suffix.count)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text == "— showing last reading" { return nil }
        return text.isEmpty ? nil : text
    }
}

public extension Array where Element == Glance {
    var priority: Glance? {
        let urgent = filter { $0.alert != nil }.min {
            ($0.deadline ?? .distantFuture, $0.left ?? 100) < ($1.deadline ?? .distantFuture, $1.left ?? 100)
        }
        return urgent ?? first(where: \.stale)
    }
}
