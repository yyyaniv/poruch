import Foundation

public struct FamilyConfiguration: Codable, Sendable {
    public var api: URL
    public var role: StandRole
    public var token: String?
    public var enrollmentToken: String?
    public var trustedCertificate: String?

    public func validated(for expected: StandRole) throws -> Self {
        guard api.scheme == "https", api.host != nil, api.user == nil, api.password == nil,
              api.query == nil, api.fragment == nil, api.path.isEmpty || api.path == "/", role == expected,
              (token ?? enrollmentToken ?? "").count == 64 else { throw StandError.invalidConfiguration }
        var components = URLComponents(url: api, resolvingAgainstBaseURL: false)!
        components.scheme = "wss"
        let signal = components.url!
        _ = try StandConnection(server: signal, token: token ?? enrollmentToken!, role: role,
                                iceServers: [], relayOnly: false, trustedCertificate: trustedCertificate)
        return self
    }
}

public enum RecipientEnrollment {
    public static func decode(_ data: Data) throws -> FamilyConfiguration {
        guard data.count < 65_536 else { throw StandError.invalidConfiguration }
        let configuration = try JSONDecoder().decode(FamilyConfiguration.self, from: data).validated(for: .recipient)
        guard configuration.token == nil, configuration.enrollmentToken != nil,
              configuration.trustedCertificate != nil else { throw StandError.invalidConfiguration }
        return configuration
    }

    public static func decode(_ url: URL) throws -> FamilyConfiguration {
        guard url.absoluteString.utf8.count < 65_536,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "poruch", components.host == "enroll",
              components.path.isEmpty, components.user == nil, components.password == nil,
              components.port == nil, components.fragment == nil,
              let items = components.queryItems, items.count == 1, items.first?.name == "d",
              let payload = items.first?.value, !payload.isEmpty,
              payload.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { throw StandError.invalidConfiguration }
        var base64 = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64) else { throw StandError.invalidConfiguration }
        return try decode(data)
    }

    public static func link(for configuration: FamilyConfiguration) throws -> URL {
        let data = try JSONEncoder().encode(configuration)
        _ = try decode(data)
        let payload = data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return URL(string: "poruch://enroll?d=\(payload)")!
    }
}

public struct DeviceProfile: Codable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let role: StandRole
}
public struct HelperProfile: Codable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let confirmed: Bool
}
public struct RecipientProfile: Codable, Sendable, Identifiable {
    public let id: String
    public let name: String
}
public struct HelpRequest: Codable, Sendable, Identifiable {
    public let id: String
    public let familyId: String
    public let state: String
    public let acceptedBy: String?
    public let expiresAt: String
    public let declinedBy: [String]?
}
public struct HelpSession: Codable, Sendable, Identifiable {
    public let id: String
    public let requestId: String
    public let recipientId: String
    public let helperId: String
    public let state: String
    public let createdAt: String?
}
public struct FamilyState: Codable, Sendable, Identifiable {
    public let id: String
    public let creatorId: String
    public let ownerId: String?
    public let recipient: RecipientProfile?
    public let helpers: [HelperProfile]
    public let requests: [HelpRequest]
    public let sessions: [HelpSession]
    public let pendingConfirmation: Bool
}
public struct FamilySnapshot: Codable, Sendable {
    public let device: DeviceProfile
    public let families: [FamilyState]
    public let revision: Int
}

public struct IncomingCall: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let expiresAt: String

    public struct TakenOver: Equatable, Sendable {
        public let recipientName: String
        public let helperName: String
    }

    public static func takenOver(previous: Self, in snapshot: FamilySnapshot?) -> TakenOver? {
        guard let snapshot, snapshot.device.role == .helper else { return nil }
        let me = snapshot.device.id
        for family in snapshot.families where !family.pendingConfirmation {
            guard family.helpers.contains(where: { $0.id == me && $0.confirmed }),
                  let request = family.requests.first(where: { $0.id == previous.id }),
                  request.state == "accepted", request.declinedBy?.contains(me) != true,
                  let session = family.sessions.first(where: { $0.requestId == request.id && $0.helperId != me }),
                  let helper = family.helpers.first(where: { $0.id == session.helperId }) else { continue }
            return TakenOver(recipientName: family.recipient?.name ?? previous.name, helperName: helper.name)
        }
        return nil
    }

    /// Дзвінок звучить обмежений час, але панель лишається до відповіді чи завершення запиту.
    public static let ringLimit: TimeInterval = 45
    public static func isRinging(since start: Date, now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(start)
        return elapsed >= 0 && elapsed < ringLimit
    }

    public static func current(in snapshot: FamilySnapshot?, now: Date, offline: Bool) -> Self? {
        guard let snapshot, snapshot.device.role == .helper, !offline else { return nil }
        for family in snapshot.families where !family.pendingConfirmation {
            guard let recipient = family.recipient,
                  family.helpers.contains(where: { $0.id == snapshot.device.id && $0.confirmed }) else { continue }
            if let request = family.requests.first(where: {
                $0.state == "pending" && $0.declinedBy?.contains(snapshot.device.id) != true &&
                    RequestCountdown.state(expiresAt: $0.expiresAt, now: now, offline: false).canAccept
            }) {
                return Self(id: request.id, name: recipient.name, expiresAt: request.expiresAt)
            }
        }
        return nil
    }
}
public struct EnrollmentResponse: Codable, Sendable { public let device: DeviceProfile; public let token: String }
public struct FamilyInvite: Codable, Sendable { public let token: String; public let expiresAt: String; public let familyId: String }
public struct InvitePreview: Codable, Sendable { public let familyId: String; public let kind: String; public let helperName: String }
public struct OperationResult: Codable, Sendable { public let ok: Bool?; public let familyId: String? }
