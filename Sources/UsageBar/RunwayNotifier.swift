import Foundation
import UserNotifications
import UsageBarCore

@MainActor
final class RunwayNotifier: NSObject, UNUserNotificationCenterDelegate {
    private static let defaultsKey = "runwayAlerts.notified"
    private let onOpenProvider: @MainActor (ProviderKind) -> Void
    private var tracker: RunwayAlertTracker
    private let isBundledApp: Bool

    init(onOpenProvider: @escaping @MainActor (ProviderKind) -> Void) {
        self.onOpenProvider = onOpenProvider
        self.isBundledApp = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(RunwayAlertTracker.self, from: data) {
            self.tracker = saved
        } else {
            self.tracker = RunwayAlertTracker()
        }
        super.init()
        if isBundledApp {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    func requestAuthorizationIfNeeded(completion: (@MainActor (Bool) -> Void)? = nil) {
        guard isBundledApp else {
            completion?(false)
            return
        }
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            switch settings.authorizationStatus {
            case .notDetermined:
                do {
                    let granted = try await center.requestAuthorization(options: [.alert, .sound])
                    completion?(!granted)
                } catch {
                    UsageStore.appendDiagnostic("notifications auth error=\(error.localizedDescription)")
                    completion?(false)
                }
            case .denied:
                completion?(true)
            default:
                completion?(false)
            }
        }
    }

    func refreshAuthorizationStatus(completion: @escaping @MainActor (Bool) -> Void) {
        guard isBundledApp else {
            completion(false)
            return
        }
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            completion(settings.authorizationStatus == .denied)
        }
    }

    func evaluate(
        rows: [Glance],
        pulses: [ProviderKind: ModelPulseReading],
        active: Set<ProviderKind>,
        advisor: Advisor,
        checkRunway: Bool,
        checkDegraded: Bool,
        now: Date = Date()
    ) {
        guard isBundledApp else { return }
        let before = tracker
        var alerts: [RunwayAlert] = []
        if checkRunway {
            alerts.append(contentsOf: tracker.alerts(for: rows, advisor: advisor, now: now))
        }
        if checkDegraded {
            alerts.append(contentsOf: tracker.degradedAlerts(
                for: rows,
                pulses: pulses,
                active: active,
                advisor: advisor,
                now: now
            ))
        }
        if tracker != before {
            saveTracker()
        }
        for alert in alerts {
            post(alert)
        }
    }

    func post(_ alert: RunwayAlert) {
        guard isBundledApp else { return }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        content.userInfo = ["provider": alert.provider.rawValue]
        let request = UNNotificationRequest(identifier: alert.identifier, content: content, trigger: nil)
        Task {
            do {
                try await UNUserNotificationCenter.current().add(request)
                UsageStore.appendDiagnostic("notifications posted id=\(alert.identifier)")
            } catch {
                UsageStore.appendDiagnostic("notifications post error=\(error.localizedDescription)")
            }
        }
    }

    private func saveTracker() {
        if let data = try? JSONEncoder().encode(tracker) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let raw = response.notification.request.content.userInfo["provider"] as? String,
              let provider = ProviderKind(rawValue: raw) else {
            return
        }
        await MainActor.run {
            self.onOpenProvider(provider)
        }
    }
}
