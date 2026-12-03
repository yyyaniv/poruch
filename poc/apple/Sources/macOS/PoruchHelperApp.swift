import SwiftUI
import AppKit
import UserNotifications

@MainActor
final class PushDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        UNUserNotificationCenter.current().delegate = self
    }
    /// Закриття вікна не завершує застосунок: звернення мають долітати й тоді.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        let text = token.map { String(format: "%02x", $0) }.joined()
        NotificationCenter.default.post(name: .init("poruchPushToken"), object: text)
    }
    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NotificationCenter.default.post(name: .init("poruchPushError"), object: nil)
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                           withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // The in-app presentation supplies the alert while the app is frontmost.
        let isLocalCall = notification.request.content.userInfo["callId"] is String
        completionHandler(isLocalCall ? [.list] : [])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                           withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let callId = response.notification.request.content.userInfo["callId"] as? String
        Task { @MainActor in CallCenter.shared.handleNotification(action: action, callId: callId) }
        completionHandler()
    }
}

@main
struct PoruchHelperApp: App {
    @NSApplicationDelegateAdaptor(PushDelegate.self) private var delegate
    @StateObject private var model: FamilyModel
    @StateObject private var calls = CallCenter.shared
    init() {
        Theme.registerFonts()
        let media = StandModel(role: .helper)
        let value = FamilyModel(role: .helper, media: media)
        _model = StateObject(wrappedValue: value)
        CallCenter.shared.attach(value)
        #if DEBUG
        AutoTest.start(model: value, calls: CallCenter.shared)
        #endif
    }
    var body: some Scene {
        WindowGroup {
            FamilyView(model: model)
                .preferredColorScheme(.light)
                .frame(minWidth: 780, minHeight: 600)
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in model.media.end() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.media.end() }
                .onReceive(NotificationCenter.default.publisher(for: .init("poruchPushError"))) { _ in model.notificationRegistrationFailed() }
                .onReceive(NotificationCenter.default.publisher(for: .init("poruchPushToken"))) { event in
                    if let token = event.object as? String { Task { await model.pushToken(token) } }
                }
        }
        .defaultSize(width: 940, height: 690)
        MenuBarExtra {
            HelperMenu(model: model, calls: calls)
        } label: {
            Image(systemName: calls.current == nil ? "phone.bubble" : "phone.arrow.down.left.fill")
                .accessibilityLabel(calls.current == nil ? "Поруч" : "Прохання про допомогу")
        }
    }
}

private struct HelperMenu: View {
    @ObservedObject var model: FamilyModel
    @ObservedObject var calls: CallCenter
    @AppStorage(HelperAlertMode.storageKey) private var alertMode: HelperAlertMode = .call
    var body: some View {
        if let call = calls.current {
            Text("\(call.name) просить допомогу")
            Button("Відповісти") { calls.answer() }
            Button("Зараз не можу") { calls.decline() }
            Divider()
        } else {
            Text(model.offline ? "Немає з’єднання" : model.configured ? "На зв’язку" : "Не налаштовано")
        }
        Picker("Як повідомляти про прохання", selection: $alertMode) {
            ForEach(HelperAlertMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        Button("Відкрити «Поруч»") { calls.showMainWindow() }
        Divider()
        Button("Закрити «Поруч»") { NSApp.terminate(nil) }
    }
}
