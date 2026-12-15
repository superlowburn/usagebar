import Foundation

public struct RunwayAlert: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case runway
        case degraded
    }

    public let kind: Kind
    public let provider: ProviderKind
    public let windowKey: String?
    public let deadline: Date?
    public let reset: Date?
    public let title: String
    public let body: String
    public let identifier: String

    public init(
        kind: Kind = .runway,
        provider: ProviderKind,
        windowKey: String? = nil,
        deadline: Date? = nil,
        reset: Date? = nil,
        title: String,
        body: String,
        identifier: String? = nil
    ) {
        self.kind = kind
        self.provider = provider
        self.windowKey = windowKey
        self.deadline = deadline
        self.reset = reset
        self.title = title
        self.body = body
        if let identifier {
            self.identifier = identifier
        } else if let reset, let windowKey {
            let bucket = Int((reset.timeIntervalSince1970 / 300).rounded())
            self.identifier = "runway.\(provider.rawValue).\(windowKey).\(bucket)"
        } else {
            self.identifier = "\(kind.rawValue).\(provider.rawValue)"
        }
    }
}

public struct RunwayAlertTracker: Codable, Equatable, Sendable {
    /// Don't warn when reset is less than 15 minutes away.
    public static let minimumTimeToReset: TimeInterval = 15 * 60
    /// Only interrupt when running out is close (between 1 min and 30 min left).
    public static let minimumRunway: TimeInterval = 60
    public static let maximumRunway: TimeInterval = 30 * 60
    /// Only warn if you'll run out at least 5 minutes before the reset.
    public static let minimumEarlyMargin: TimeInterval = 5 * 60
    /// Tolerance when matching a window's reset timestamp across refreshes.
    static let resetTolerance: TimeInterval = 5 * 60
    /// Cooldown before notifying again if a provider flickers in and out of Red.
    public static let degradedCooldown: TimeInterval = 4 * 3600

    private var notified: [String: Date]
    private var degradedNotified: [ProviderKind: Date]
    private var currentlyDegraded: Set<ProviderKind>

    public init(
        notified: [String: Date] = [:],
        degradedNotified: [ProviderKind: Date] = [:],
        currentlyDegraded: Set<ProviderKind> = []
    ) {
        self.notified = notified
        self.degradedNotified = degradedNotified
        self.currentlyDegraded = currentlyDegraded
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.notified = try container.decodeIfPresent([String: Date].self, forKey: .notified) ?? [:]
        self.degradedNotified = try container.decodeIfPresent([ProviderKind: Date].self, forKey: .degradedNotified) ?? [:]
        self.currentlyDegraded = try container.decodeIfPresent(Set<ProviderKind>.self, forKey: .currentlyDegraded) ?? []
    }

    var trackedCount: Int { notified.count }
    var degradedTrackedCount: Int { degradedNotified.count }

    public mutating func alerts(
        for rows: [Glance],
        advisor: Advisor,
        now: Date,
        calendar: Calendar = .current,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> [RunwayAlert] {
        prune(now: now)
        let ranked = advisor.ranked(rows, now: now)
        var out: [RunwayAlert] = []
        for row in rows {
            guard row.id.isSubscription,
                  !row.stale,
                  let left = row.left, left > 0,
                  let deadline = row.deadline,
                  let reset = row.reset,
                  let windowKey = row.windowKey else {
                continue
            }
            let runway = deadline.timeIntervalSince(now)
            let timeToReset = reset.timeIntervalSince(now)
            let early = reset.timeIntervalSince(deadline)
            guard runway >= Self.minimumRunway,
                  runway <= Self.maximumRunway,
                  timeToReset >= Self.minimumTimeToReset,
                  early >= Self.minimumEarlyMargin else {
                continue
            }
            let key = "\(row.id.rawValue):\(windowKey)"
            if let recorded = notified[key], abs(reset.timeIntervalSince(recorded)) < Self.resetTolerance {
                continue
            }
            notified[key] = reset
            let alternative = ranked.first { $0.id != row.id && $0.alert == nil }
            out.append(Self.makeRunwayAlert(
                row: row,
                windowKey: windowKey,
                deadline: deadline,
                reset: reset,
                alternative: alternative,
                now: now,
                calendar: calendar,
                locale: locale,
                timeZone: timeZone
            ))
        }
        return out
    }

    public mutating func degradedAlerts(
        for rows: [Glance],
        pulses: [ProviderKind: ModelPulseReading],
        active: Set<ProviderKind>,
        advisor: Advisor,
        now: Date
    ) -> [RunwayAlert] {
        prune(now: now)
        let ranked = advisor.ranked(rows, now: now)
        var out: [RunwayAlert] = []
        for row in rows {
            guard let pulse = pulses[row.id], let status = pulse.signalStatus else {
                // Missing or stale pulse does not clear ongoing degradation or trigger a new alert.
                continue
            }
            if status != .red {
                currentlyDegraded.remove(row.id)
                continue
            }
            // Fresh or newly-active Red status: only notify if user is actively using this provider,
            // it isn't on break, wasn't already notified for this outage, and isn't inside cooldown.
            guard active.contains(row.id), !advisor.onBreak(row.id, now: now) else { continue }
            guard !currentlyDegraded.contains(row.id) else { continue }
            if let last = degradedNotified[row.id], now.timeIntervalSince(last) < Self.degradedCooldown {
                currentlyDegraded.insert(row.id)
                continue
            }
            currentlyDegraded.insert(row.id)
            degradedNotified[row.id] = now

            let alternative = ranked.first { $0.id != row.id && $0.alert == nil }
            out.append(Self.makeDegradedAlert(row: row, pulse: pulse, alternative: alternative, now: now))
        }
        return out
    }

    private mutating func prune(now: Date) {
        notified = notified.filter { $0.value.addingTimeInterval(Self.resetTolerance) > now }
        degradedNotified = degradedNotified.filter { now.timeIntervalSince($0.value) < Self.degradedCooldown }
    }

    private static func makeRunwayAlert(
        row: Glance,
        windowKey: String,
        deadline: Date,
        reset: Date,
        alternative: Glance?,
        now: Date,
        calendar: Calendar,
        locale: Locale,
        timeZone: TimeZone
    ) -> RunwayAlert {
        let early = durationText(reset.timeIntervalSince(deadline))
        let runway = durationText(deadline.timeIntervalSince(now))
        let resetText = resetPhrase(reset, now: now, calendar: calendar, locale: locale, timeZone: timeZone)
        let title = "\(row.id.displayName) will run out about \(early) before \(resetText)"
        var body = "At this pace you have ~\(runway) left."
        if let alternative {
            if alternative.prepaidAvailable {
                body += " \(alternative.id.displayName) has \(alternative.value) prepaid."
            } else {
                body += " \(alternative.id.displayName) has \(alternative.value)."
            }
        }
        return RunwayAlert(
            kind: .runway,
            provider: row.id,
            windowKey: windowKey,
            deadline: deadline,
            reset: reset,
            title: title,
            body: body
        )
    }

    private static func makeDegradedAlert(
        row: Glance,
        pulse: ModelPulseReading,
        alternative: Glance?,
        now: Date
    ) -> RunwayAlert {
        let name = row.id == .codex ? "Codex (ChatGPT)" : row.id.displayName
        let title = "\(name) is having a rough day"
        let body: String
        if let alternative {
            if alternative.prepaidAvailable {
                body = "\(alternative.id.displayName) is available (\(alternative.value) prepaid)."
            } else if alternative.performance == nil {
                body = "\(alternative.id.displayName) looks solid (\(alternative.value))."
            } else {
                body = "\(alternative.id.displayName) has \(alternative.value)."
            }
        } else {
            let summary = pulse.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            body = summary.isEmpty ? "Elevated performance issues on IsItLobotomized." : summary
        }
        let bucket = Int(now.timeIntervalSince1970 / 300)
        return RunwayAlert(
            kind: .degraded,
            provider: row.id,
            title: title,
            body: body,
            identifier: "degraded.\(row.id.rawValue).\(bucket)"
        )
    }

    static func durationText(_ seconds: TimeInterval) -> String {
        let clamped = max(60, seconds)
        if clamped < 3570 {
            let minutes = max(1, Int((clamped / 60).rounded()))
            return "\(minutes) min"
        }
        if clamped < 6 * 3600 {
            let totalMinutes = Int((clamped / 60).rounded())
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            return minutes == 0 ? "\(hours) h" : "\(hours) h \(minutes) min"
        }
        if clamped < 24 * 3600 {
            let hours = Int((clamped / 3600).rounded())
            return hours >= 24 ? "1 day" : "\(hours) h"
        }
        let days = max(1, Int((clamped / 86400).rounded()))
        return days == 1 ? "1 day" : "\(days) days"
    }

    static func resetPhrase(
        _ reset: Date,
        now: Date,
        calendar: Calendar,
        locale: Locale,
        timeZone: TimeZone
    ) -> String {
        var cal = calendar
        cal.timeZone = timeZone
        let timeFormatter = DateFormatter()
        timeFormatter.locale = locale
        timeFormatter.timeZone = timeZone
        timeFormatter.dateStyle = .none
        timeFormatter.timeStyle = .short
        let time = timeFormatter.string(from: reset)

        if cal.isDate(reset, inSameDayAs: now) {
            return "its \(time) reset"
        }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now),
           cal.isDate(reset, inSameDayAs: tomorrow) {
            return "tomorrow's \(time) reset"
        }
        let dayFormatter = DateFormatter()
        dayFormatter.locale = locale
        dayFormatter.timeZone = timeZone
        dayFormatter.setLocalizedDateFormatFromTemplate("E")
        let weekday = dayFormatter.string(from: reset)
        return "its \(weekday) \(time) reset"
    }
}
