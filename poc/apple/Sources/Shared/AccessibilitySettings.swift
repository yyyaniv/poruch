import SwiftUI
import AVFoundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

@MainActor
final class SpeechPrompts {
    static let shared = SpeechPrompts()
    private let synthesizer = AVSpeechSynthesizer()
    private var lastKey: String?
    func say(_ text: String, key: String) {
        guard !Silence.enabled, UserDefaults.standard.bool(forKey: "poruch.spokenPrompts"), lastKey != key else { return }
        #if os(iOS)
        guard !UIAccessibility.isVoiceOverRunning else { return }
        #else
        guard !NSWorkspace.shared.isVoiceOverEnabled else { return }
        #endif
        lastKey = key
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "uk-UA")
        synthesizer.speak(utterance)
    }
    func stop() { synthesizer.stopSpeaking(at: .immediate); lastKey = nil }
}

struct AccessibilitySettingsView: View {
    @AppStorage("poruch.largerText") private var largerText = false
    @AppStorage("poruch.highContrast") private var highContrast = false
    @AppStorage("poruch.spokenPrompts") private var spokenPrompts = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Великий текст", isOn: $largerText)
                    Text("Усі написи в «Поруч» стануть більшими.").foregroundStyle(Theme.muted)
                }
                Section {
                    Toggle("Чіткіші кнопки", isOn: $highContrast)
                    Text("Кнопки й написи стануть контрастнішими.").foregroundStyle(Theme.muted)
                }
                Section {
                    Toggle("Озвучувати підказки", isOn: $spokenPrompts)
                    Text("«Поруч» уголос коротко скаже, що відбувається.").foregroundStyle(Theme.muted)
                }
            }
            .navigationTitle("Зручність читання")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
        .preferredColorScheme(.light)
        #if os(macOS)
        .frame(width: 440, height: 380)
        #endif
        .onChange(of: spokenPrompts) { _, enabled in if !enabled { SpeechPrompts.shared.stop() } }
    }
}
