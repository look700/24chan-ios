import SwiftUI
import BackgroundTasks
import UserNotifications
import UIKit

/// Локальные уведомления о новых ответах в тредах, открытых во вкладке «Треды».
///
/// Это best-effort механизм: iOS сама решает, когда запускать BGAppRefreshTask.
/// Без собственного APNs-сервера нельзя обещать мгновенную доставку.
enum ThreadNotificationService {
    static let taskIdentifier = "app.24chan.client.thread-refresh"
    private static let enabledKey = "threadNotificationsEnabled"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func register() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refreshTask)
        }
    }

    static func scheduleNext() {
        guard isEnabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
            return
        }

        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            AppLog.add("уведомления", "Не удалось запланировать фоновую проверку: \(error.localizedDescription)")
        }
    }

    private static func handle(_ task: BGAppRefreshTask) {
        scheduleNext()
        let operation = Task {
            await refreshTrackedThreads()
        }
        task.expirationHandler = {
            operation.cancel()
        }
        Task {
            await operation.value
            task.setTaskCompleted(success: !operation.isCancelled)
        }
    }

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    @discardableResult
    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted else { return false }
        UserDefaults.standard.set(true, forKey: enabledKey)
        scheduleNext()
        return true
    }

    static func disable() {
        UserDefaults.standard.set(false, forKey: enabledKey)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }

    private static func refreshTrackedThreads() async {
        guard isEnabled,
              !UserDefaults.standard.bool(forKey: "paranoia"),
              !UserDefaults.standard.bool(forKey: "disableHistory") else { return }

        let authorization = await authorizationStatus()
        guard authorization == .authorized || authorization == .provisional else { return }
        let entries = await MainActor.run { OpenThreadStore.shared.threads }
        let appIsActive = await MainActor.run { UIApplication.shared.applicationState == .active }

        for entry in entries {
            guard !Task.isCancelled else { return }
            // Без сохранённого номера последнего поста нельзя отличить новые ответы
            // от уже существовавших на момент первого открытия треда.
            guard let previousPost = entry.lastPostNum, previousPost > 0 else { continue }

            do {
                let posts = try await API.shared.thread(board: entry.board, num: entry.num)
                guard let latest = posts.last, latest.num > previousPost else { continue }

                let newCount = posts.reduce(into: 0) { count, post in
                    if post.num > previousPost { count += 1 }
                }

                if !appIsActive {
                    let content = UNMutableNotificationContent()
                    content.title = "Новые ответы в /\(entry.board)/"
                    content.body = newCount == 1
                        ? "Новый ответ в треде №\(entry.num)"
                        : "\(newCount) новых ответов в треде №\(entry.num)"
                    content.sound = .default
                    content.threadIdentifier = entry.id
                    content.userInfo = [
                        "board": entry.board,
                        "thread": entry.num
                    ]
                    let request = UNNotificationRequest(
                        identifier: "24chan-\(entry.board)-\(entry.num)-\(latest.num)",
                        content: content,
                        trigger: nil
                    )
                    try? await UNUserNotificationCenter.current().add(request)
                }

                await MainActor.run {
                    OpenThreadStore.shared.updateActivity(entry.ref, posts: posts)
                }
            } catch {
                // Ошибка отдельного треда не должна прерывать проверку остальных.
                continue
            }
        }
    }
}

/// Экран настройки разрешений и фоновых уведомлений.
struct ThreadNotificationsSettingsView: View {
    @AppStorage("threadNotificationsEnabled") private var enabled = false
    @State private var authorizationStatus: UNAuthorizationStatus = .notDetermined

    var body: some View {
        Form {
            Section {
                Toggle("Уведомлять о новых ответах", isOn: $enabled)
            } footer: {
                Text("Проверяются треды, добавленные во вкладку «Треды». Уведомления создаются на устройстве, когда фоновая проверка обнаруживает новые ответы.")
            }

            Section {
                Label("Работа в фоне не гарантируется", systemImage: "info.circle")
                    .font(.subheadline.weight(.semibold))
                Text("В отличие от push-уведомлений с собственного сервера, приложение проверяет треды средствами фонового обновления iOS. Система сама выбирает время и частоту таких запусков. Проверка может задерживаться или не выполняться вовсе — например, при отключённом фоновом обновлении, энергосбережении, отсутствии сети или ограничениях iOS. Поэтому уведомления могут приходить с опозданием или не приходить.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("Для работы нужны разрешение на уведомления и включённое фоновое обновление приложения в настройках iOS. Приватный режим и отключённая история приостанавливают проверку.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if authorizationStatus == .denied {
                Section {
                    Button("Открыть настройки уведомлений iOS") {
                        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                        UIApplication.shared.open(url)
                    }
                } footer: {
                    Text("Разрешение ранее было запрещено. Изменить его можно только в настройках iOS.")
                }
            }
        }
        .navigationTitle("Уведомления")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            authorizationStatus = await ThreadNotificationService.authorizationStatus()
            if enabled { ThreadNotificationService.scheduleNext() }
        }
        .onChange(of: enabled) { nextValue in
            if nextValue {
                Task {
                    let granted = await ThreadNotificationService.requestAuthorization()
                    let status = await ThreadNotificationService.authorizationStatus()
                    await MainActor.run {
                        authorizationStatus = status
                        if !granted { enabled = false }
                    }
                }
            } else {
                ThreadNotificationService.disable()
            }
        }
        .onChange(of: authorizationStatus) { _ in
            if authorizationStatus == .denied && enabled {
                enabled = false
            }
        }
    }
}
