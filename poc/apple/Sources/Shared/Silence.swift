import Foundation

/// Беззвучний режим для перевірок: без рингтону, звуку сповіщень, мікрофона й аудіосеансу.
/// Лише DEBUG: PORUCH_SILENT=1 або будь-який запуск з PORUCH_AUTOTEST_DIR. У Release завжди вимкнено.
enum Silence {
    static var enabled: Bool {
        #if DEBUG
        return option("PORUCH_SILENT") == "1" || option("PORUCH_AUTOTEST_DIR") != nil
        #else
        return false
        #endif
    }
    #if DEBUG
    /// Launch arguments cover simulator runners that cannot set process environment variables.
    static func option(_ name: String) -> String? {
        let process = ProcessInfo.processInfo
        if let value = process.environment[name] { return value }
        let arguments = process.arguments
        guard let flag = arguments.firstIndex(of: "-\(name)"),
              arguments.indices.contains(flag + 1) else { return nil }
        return arguments[flag + 1]
    }
    #endif
}
