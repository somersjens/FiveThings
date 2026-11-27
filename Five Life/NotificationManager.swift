//NEW DOC  NotificationManager.swift
import Combine
import Foundation
import UserNotifications

enum NotificationIDs {
    static let daily = "daily_positive_things"
    static let nextDay = "next_day_if_needed"
}

private enum NotificationVariant: String {
    case daily
    case nextDay
}

@MainActor
protocol ReminderNotificationClient {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    func clear(identifier: String)
    func add(_ request: UNNotificationRequest) async throws
}

@MainActor
private struct SystemReminderNotifications: ReminderNotificationClient {
    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
    func requestAuthorization() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }
    func clear(identifier: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }
    func add(_ request: UNNotificationRequest) async throws {
        try await UNUserNotificationCenter.current().add(request)
    }
}

@MainActor
final class NotificationManager: ObservableObject {
    static let shared = NotificationManager()

    @Published var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private let notificationSound = UNNotificationSound(named: UNNotificationSoundName("Pling.wav"))
    private let notificationVariantCount = 10

    private let client: any ReminderNotificationClient
    private var authorizationTask: Task<Bool, Never>?
    init(client: (any ReminderNotificationClient)? = nil) { self.client = client ?? SystemReminderNotifications() }

    func refreshAuthorizationStatus() async {
        authorizationStatus = await client.authorizationStatus()
    }

    func requestAuthorizationIfNeeded() async -> Bool {
        await refreshAuthorizationStatus()
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            if let authorizationTask { return await authorizationTask.value }
            let task = Task { @MainActor in
                do {
                    let allowed = try await client.requestAuthorization()
                    await refreshAuthorizationStatus()
                    return allowed
                } catch {
                    await refreshAuthorizationStatus()
                    return false
                }
            }
            authorizationTask = task
            let allowed = await task.value
            authorizationTask = nil
            return allowed
        @unknown default:
            return false
        }
    }

    private var scheduleTasks: [String: Task<Void, Never>] = [:]
    private var revisions: [String: UUID] = [:]

    func scheduleDailyReminder(time: ReminderTime?, reminderDate: Date?,
                               language: AppLanguage, dailyCount: Int) async {
        await schedule(id: NotificationIDs.daily, variant: .daily, time: time,
                       date: reminderDate, language: language, dailyCount: dailyCount)
    }

    func scheduleNextDayIfNeeded(time: ReminderTime?, reminderDate: Date?,
                                 language: AppLanguage, dailyCount: Int) async {
        await schedule(id: NotificationIDs.nextDay, variant: .nextDay, time: time,
                       date: reminderDate, language: language, dailyCount: dailyCount)
    }

    private func schedule(id: String, variant: NotificationVariant, time: ReminderTime?,
                          date: Date?, language: AppLanguage, dailyCount: Int) async {
        let revision = UUID()
        revisions[id] = revision
        let previous = scheduleTasks[id]
        // Serialize remove/add as one operation. A suspended older authorization or
        // add request must never recreate a reminder after the person turns it off.
        let task = Task { @MainActor in
            await previous?.value
            guard revisions[id] == revision else { return }
            client.clear(identifier: id)
            guard let time, time.isValid, let date, date > Date() else { return }
            await refreshAuthorizationStatus()
            guard revisions[id] == revision,
                  [.authorized, .provisional, .ephemeral].contains(authorizationStatus) else { return }
            let index = nextVariantIndex(for: variant, language: language)
            let content = UNMutableNotificationContent()
            let prefix = variant == .daily ? "notifications.daily" : "notifications.next"
            content.title = L10n.string("\(prefix).\(index).title", language: language)
            content.body = L10n.string("\(prefix).\(index).body", language: language,
                                       reminderTimeString(for: time), max(1, min(10, dailyCount)))
            content.sound = notificationSound
            var components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            components.calendar = .current
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            do { try await client.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger)) }
            catch { AppIssueCenter.shared.report("error.notifications") }
        }
        scheduleTasks[id] = task
        await task.value
        if revisions[id] == revision { scheduleTasks[id] = nil }
    }

    private func reminderTimeString(for time: ReminderTime) -> String {
        var comps = DateComponents()
        comps.hour = time.hour
        comps.minute = time.minute
        let calendar = Calendar.current
        let date = calendar.date(from: comps) ?? Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "H:mm"
        return formatter.string(from: date)
    }

    private func nextVariantIndex(for variant: NotificationVariant, language: AppLanguage) -> Int {
        let defaults = UserDefaults.standard
        let key = "notificationVariants.\(variant.rawValue).\(language.rawValue)"
        var remaining = (defaults.array(forKey: key) as? [Int] ?? []).filter { (1...notificationVariantCount).contains($0) }
        if remaining.isEmpty {
            remaining = Array(1...notificationVariantCount).shuffled()
        }
        let next = remaining.removeFirst()
        defaults.set(remaining, forKey: key)
        return next
    }
}
