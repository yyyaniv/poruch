import Foundation
import Testing
@testable import PoruchCore

@Test func requestCountdownAtBoundaryAndOffline() {
    let now = Date(timeIntervalSince1970: 1_000)
    #expect(RequestCountdown.state(expiresAt: "1970-01-01T00:16:41.000Z", now: now, offline: false) == .remaining(seconds: 1))
    #expect(RequestCountdown.state(expiresAt: "1970-01-01T00:16:40Z", now: now, offline: false) == .expiredAwaitingServer)
    #expect(RequestCountdown.state(expiresAt: "1970-01-01T00:16:39Z", now: now, offline: true) == .offlineStale)
    #expect(RequestCountdown.state(expiresAt: "1970-01-01T00:16:41Z", now: now, offline: true) == .offlineStale)
}

@Test func requestCountdownRejectsMissingOrMalformedDate() {
    let now = Date(timeIntervalSince1970: 1_000)
    #expect(RequestCountdown.state(expiresAt: "", now: now, offline: false) == .unknownExpiry)
    #expect(RequestCountdown.state(expiresAt: "tomorrow", now: now, offline: false) == .unknownExpiry)
    #expect(RequestCountdown.state(expiresAt: "tomorrow", now: now, offline: true) == .offlineStale)
}

@Test func phoneNormalizesInternationalFormatting() {
    #expect(FallbackPhone.normalized(" +380 (67) 123-45-67 ") == "+380671234567")
    #expect(FallbackPhone.normalized("(044) 123 45 67") == "0441234567")
    #expect(FallbackPhone.normalized("123") == "123")
    #expect(FallbackPhone.normalized("+123456789012345") == "+123456789012345")
}

@Test func phoneRejectsUnsafeOrAmbiguousInput() {
    for value in ["", "12", "+", "++38067", "38+067", "1234567890123456", "123;456", "123#45", "123x45", "123\n456", "\t123", "１２３４５", "(123", "123)"] {
        #expect(FallbackPhone.normalized(value) == nil)
    }
}
