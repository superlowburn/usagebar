import Foundation

public struct RunwayAlert: Equatable, Sendable {
    public let provider: ProviderKind
    public let windowKey: String
    public let deadline: Date
    public let reset: Date
    public let title: String
    public let body: String

    public var identifier: String {
        let bucket = Int((reset.timeIntervalSince1970 / 300).rounded())
        return "runway.\(provider.rawValue).\(windowKey).\(bucket)"
    }
}

public struct RunwayAlertTracker: Codable, Equatable, Sendable {
    public static let minimumTimeToReset: TimeInterval = 15 * 60
    public static let minimumRunway: TimeInterval = 60
    public static let minimumEarlyMargin: TimeInterval = 60
    static let resetTolerance: TimeInterval = 5 * 60

    private var notified: [String: Date]

    public init(notified: [String: Date] = [:]) {
        self.notified = notified
    }

    var trackedCount: Int { notified.count }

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
            out.append(Self.makeAlert(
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

    private mutating func prune(now: Date) {
        notified = notified.filter { $0.value.addingTimeInterval(Self.resetTolerance) > now }
    }

    private static func makeAlert(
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
            provider: row.id,
            windowKey: windowKey,
            deadline: deadline,
            reset: reset,
            title: title,
            body: body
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
