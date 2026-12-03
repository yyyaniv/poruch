#if DEBUG
import Foundation
import PoruchCore
#if os(macOS)
import AppKit
import SwiftUI
#endif

/// DEBUG-хук для наскрізної перевірки без ручних натискань. Неактивний, доки не задано
/// PORUCH_AUTOTEST_DIR; у Release-збірці не компілюється.
@MainActor
enum AutoTest {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    #if os(macOS)
    static func start(model: FamilyModel, calls: CallCenter) {
        run(model: model, calls: calls)
        // Демо-запуск: сам підключає помічника з helper-enrollment.json (лише DEBUG).
        if environment["PORUCH_AUTOTEST_DIR"] == nil, let dir = environment["PORUCH_ENROLL_DIR"], !model.configured {
            Task {
                try? await Task.sleep(for: .seconds(1))
                await model.importFile(URL(fileURLWithPath: dir).appendingPathComponent("helper-enrollment.json"))
            }
        }
    }
    #else
    static func start(model: FamilyModel) { run(model: model, calls: nil) }
    #endif

    #if os(macOS)
    private typealias Calls = CallCenter
    #else
    private typealias Calls = AnyObject
    #endif

    private static func run(model: FamilyModel, calls: Calls?) {
        guard let dir = Silence.option("PORUCH_AUTOTEST_DIR") else { return }
        let folder = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ name: String, _ text: String) { try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        func read(_ name: String) -> String? {
            (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let delay = Double(Silence.option("PORUCH_AUTOTEST_ANSWER_DELAY") ?? "") ?? 10
        let manual = Silence.option("PORUCH_AUTOTEST_MANUAL") == "1"
        func consume(_ name: String) -> Bool {
            let file = folder.appendingPathComponent(name)
            do { try FileManager.default.removeItem(at: file); return true }
            catch { return false }
        }
        Task {
            var enrolled = false, previewed = false, claimed = false, requested = false
            var inviteForFamily: String?
            var confirmedAt: Date?, ringSeen: Date?
            while true {
                try? await Task.sleep(for: .seconds(1))
                let media = model.media
                write("status-\(model.role.rawValue).txt",
                      "configured=\(model.configured) family=\(model.hasConfirmedFamily) session=\(model.activeSessionId != nil) " +
                      "started=\(media.conversationStarted) voice=\(media.mediaConnected) sharing=\(media.sharing) " +
                      "name=\(model.conversationName) error=\(model.error ?? "-")\n")
                if model.busy { continue }
                if media.conversationStarted && consume("end-\(model.role.rawValue)") { media.end(); continue }
                if model.role == .helper {
                    if !model.configured {
                        if !enrolled, let enroll = environment["PORUCH_ENROLL_DIR"] {
                            enrolled = true
                            await model.importFile(URL(fileURLWithPath: enroll).appendingPathComponent("helper-enrollment.json"))
                        }
                        continue
                    }
                    guard let snapshot = model.snapshot else { continue }
                    if snapshot.families.isEmpty { await model.createFamily(); continue }
                    if let family = snapshot.families.first(where: { $0.ownerId == nil }), inviteForFamily != family.id {
                        await model.createInvite(family.id)
                        if let token = model.invite?.token {
                            inviteForFamily = family.id
                            write("invite.txt", token)
                        }
                        continue
                    }
                    #if os(macOS)
                    if let calls, calls.current != nil {
                        if ringSeen == nil { ringSeen = Date(); write("panel-shown.txt", "ok") }
                        if manual {
                            if consume("answer") { calls.answer() }
                        } else if let seen = ringSeen, Date().timeIntervalSince(seen) > delay {
                            calls.answer()
                        }
                    } else { ringSeen = nil }
                    if manual, consume("capture-mac") {
                        let stage = calls?.current != nil ? "incoming" : media.conversationStarted ? "conversation" : "home"
                        let window = NSApp.windows.first {
                            stage == "incoming" ? $0 is CallPanel && $0.isVisible : $0.canBecomeMain && !($0 is NSPanel)
                        }
                        if let window, window.attachedSheet == nil, let view = window.contentView {
                            write("window-mac-\(stage).txt", "\(window.windowNumber)")
                            let appearance = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
                            let content = Group {
                                if stage == "incoming", let calls { IncomingCallPanelView(center: calls) }
                                else { FamilyView(model: model) }
                            }
                            .frame(width: view.bounds.width, height: view.bounds.height)
                            .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)
                            .environment(\.poruchOffscreenCapture, true)
                            let renderer = ImageRenderer(content: content)
                            renderer.scale = 2
                            if let image = renderer.cgImage,
                               let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                                try? png.write(to: folder.appendingPathComponent("mac-\(stage)-app-content.png"))
                            }
                        }
                    }
                    #endif
                } else {
                    if model.incomingEnrollment != nil { await model.confirmEnrollment(); continue }
                    guard model.configured, let snapshot = model.snapshot else { continue }
                    if !model.hasConfirmedFamily {
                        guard let token = read("invite.txt") else { continue }
                        if !previewed { previewed = true; await model.previewInvite(token) }
                        else if model.preview != nil, !claimed { claimed = true; await model.claimInvite() }
                    } else if !manual, !requested, model.activeSessionId == nil, let family = snapshot.families.first {
                        if confirmedAt == nil { confirmedAt = Date() }
                        if Date().timeIntervalSince(confirmedAt!) > 4 { requested = true; await model.request(family.id) }
                    }
                }
            }
        }
    }
}
#endif
