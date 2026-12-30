import Foundation
import UserNotifications
import Combine

@MainActor
final class MaintenanceNotificationService: ObservableObject {
    private static let enabledKey = "com.himadash.maint.notificationsEnabled"
    private static let requestPrefix = "himadash.maint."
    private static let notifiedPrefix = "himadash.maint.notified."

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
        }
    }
    @Published var authorizationStatus: UNAuthorizationStatus = .notDetermined

    private let center = UNUserNotificationCenter.current()

    init() {
        self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        Task {
            await refreshAuthorizationStatus()
        }
    }

    func refreshAuthorizationStatus() async {
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    func setEnabled(_ enabled: Bool, items: [MaintenanceItem], currentOdometerKm: Double) async -> Bool {
        if !enabled {
            isEnabled = false
            await removeScheduledDateNotifications()
            return false
        }
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorizationStatus()
            isEnabled = granted
            if granted {
                syncNotifications(items: items, currentOdometerKm: currentOdometerKm)
            }
            return granted
        } catch {
            isEnabled = false
            return false
        }
    }

    func syncNotifications(items: [MaintenanceItem], currentOdometerKm: Double) {
        guard isEnabled else { return }
        Task {
            await refreshAuthorizationStatus()
            guard authorizationStatus == .authorized || authorizationStatus == .provisional else { return }
            await removeScheduledDateNotifications()

            let calendar = Calendar.current
            let now = Date()

            for item in items {
                // Date-based reminders (lead days + due date at 09:00 local)
                if let dueDate = item.dueDate {
                    let leadDays = max(1, item.reminderLeadDays)
                    if let leadDate = calendar.date(byAdding: .day, value: -leadDays, to: dueDate),
                       let scheduledLead = nineAM(on: leadDate, calendar: calendar),
                       scheduledLead > now {
                        scheduleCalendarNotification(
                            id: "\(Self.requestPrefix)date.\(item.id.uuidString).lead",
                            title: "Próximo vencimiento: \(item.title)",
                            body: "Vence en \(leadDays) días. Revisá tu Himalayan 450.",
                            fireDate: scheduledLead
                        )
                    }
                    if let scheduledDue = nineAM(on: dueDate, calendar: calendar), scheduledDue > now {
                        scheduleCalendarNotification(
                            id: "\(Self.requestPrefix)date.\(item.id.uuidString).due",
                            title: "Vence hoy: \(item.title)",
                            body: "Recordatorio programado en Mi Hima.",
                            fireDate: scheduledDue
                        )
                    }
                }

                // Odometer-based reminders (once per stage per lastDoneKm)
                if item.intervalKm > 0 {
                    let stage: String?
                    let body: String
                    if item.isOverdue(currentOdo: currentOdometerKm, now: now) {
                        stage = "overdue"
                        let pastKm = Int(abs(item.remainingKm(currentOdo: currentOdometerKm)).rounded())
                        body = "Vencido hace \(pastKm) km (cada \(Int(item.intervalKm.rounded())) km)."
                    } else if item.isDueSoon(currentOdo: currentOdometerKm, now: now) {
                        stage = "soon"
                        let remKm = Int(max(0, item.remainingKm(currentOdo: currentOdometerKm)).rounded())
                        body = "Faltan \(remKm) km para realizarlo."
                    } else {
                        stage = nil
                        body = ""
                    }

                    if let stage {
                        let dedupKey = "\(Self.notifiedPrefix)\(item.id.uuidString).\(Int(item.lastDoneKm.rounded())).\(stage)"
                        if !UserDefaults.standard.bool(forKey: dedupKey) {
                            UserDefaults.standard.set(true, forKey: dedupKey)
                            let content = UNMutableNotificationContent()
                            content.title = "Mantenimiento: \(item.title)"
                            content.body = body
                            content.sound = .default
                            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
                            let req = UNNotificationRequest(
                                identifier: "\(Self.requestPrefix)km.\(item.id.uuidString).\(stage)",
                                content: content,
                                trigger: trigger
                            )
                            try? await center.add(req)
                        }
                    }
                }
            }
        }
    }

    private func removeScheduledDateNotifications() async {
        let pending = await center.pendingNotificationRequests()
        let ids = pending
            .map(\.identifier)
            .filter { $0.hasPrefix("\(Self.requestPrefix)date.") }
        if !ids.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }

    private func nineAM(on date: Date, calendar: Calendar) -> Date? {
        var comps = calendar.dateComponents([.year, .month, .day], from: date)
        comps.hour = 9
        comps.minute = 0
        comps.second = 0
        return calendar.date(from: comps)
    }

    private func scheduleCalendarNotification(id: String, title: String, body: String, fireDate: Date) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        center.add(request)
    }
}
