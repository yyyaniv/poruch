import SwiftUI
import AVFoundation
#if os(iOS)
import UIKit
#else
import AppKit
import UserNotifications
#endif

/// Reads permissions only. Checking readiness never starts a microphone or a session.
@MainActor
final class SetupReadiness: ObservableObject {
    @Published private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published private(set) var camera = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var notificationSummary = ""
    @Published private(set) var notificationsAllowed = false

    func refresh() async {
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        camera = AVCaptureDevice.authorizationStatus(for: .video)
        #if os(macOS)
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsAllowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        notificationSummary = notificationsAllowed
            ? "Сповіщення увімкнено."
            : "Сповіщення вимкнено. Без них ви не дізнаєтеся про прохання, коли «Поруч» згорнуто."
        #endif
    }

    func requestMicrophone() async {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
        await refresh()
    }
    func requestCamera() async {
        _ = await AVCaptureDevice.requestAccess(for: .video)
        await refresh()
    }

    var microphoneSummary: String {
        switch microphone {
        case .authorized: "Мікрофон дозволено."
        case .denied: "Мікрофон вимкнено. Дозвольте його в налаштуваннях, щоб вас було чути."
        case .restricted: "Мікрофон недоступний на цьому пристрої."
        default: "Дозвольте мікрофон, щоб вас було чути під час розмови."
        }
    }

    #if os(macOS)
    static func openNotificationSettings() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
    #endif

    static func openSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }
}
