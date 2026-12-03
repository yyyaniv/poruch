import Foundation

public enum RequestCountdown {
    public enum State: Equatable, Sendable {
        case remaining(seconds: Int)
        case expiredAwaitingServer
        case offlineStale
        case unknownExpiry

        public var canAccept: Bool {
            if case .remaining = self { return true }
            return false
        }
    }

    public static func state(expiresAt: String, now: Date, offline: Bool) -> State {
        if offline { return .offlineStale }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expiry = formatter.date(from: expiresAt) ?? {
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: expiresAt)
        }()
        guard let expiry else { return .unknownExpiry }
        let seconds = expiry.timeIntervalSince(now)
        guard seconds > 0 else { return .expiredAwaitingServer }
        return .remaining(seconds: Int(ceil(seconds)))
    }
}

public enum FallbackPhone {
    /// Keeps only familiar visual separators; rejects controls, extensions and URL syntax.
    public static func normalized(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !text.isEmpty else { return nil }
        var digits = ""
        var parentheses = 0
        var plus = false
        for (index, character) in text.enumerated() {
            if character >= "0" && character <= "9" {
                digits.append(character)
            } else if character == "+" && index == 0 {
                plus = true
            } else if character == "(" && parentheses == 0 {
                parentheses = 1
            } else if character == ")" && parentheses == 1 {
                parentheses = 0
            } else if character == " " || character == "-" || character == "." {
                continue
            } else {
                return nil
            }
        }
        guard parentheses == 0, (3...15).contains(digits.count) else { return nil }
        return (plus ? "+" : "") + digits
    }
}
