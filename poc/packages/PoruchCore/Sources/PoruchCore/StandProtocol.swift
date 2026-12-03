import Foundation

public enum StandRole: String, Codable, Sendable {
    case recipient, helper
}

public struct ICEConfiguration: Codable, Sendable {
    public let urls: [String]
    public let username: String?
    public let credential: String?

    public init(urls: [String], username: String? = nil, credential: String? = nil) {
        self.urls = urls
        self.username = username
        self.credential = credential
    }
}

public struct StandConnection: Codable, Sendable {
    public let server: URL
    public let token: String
    public let role: StandRole
    public let iceServers: [ICEConfiguration]
    public let relayOnly: Bool
    public let trustedCertificate: String?

    public init(server: URL, token: String, role: StandRole, iceServers: [ICEConfiguration], relayOnly: Bool, trustedCertificate: String? = nil) throws {
        guard server.scheme == "wss", server.host != nil, server.user == nil, server.password == nil,
              server.query == nil, server.fragment == nil, token.count >= 32,
              !relayOnly || iceServers.contains(where: { $0.urls.contains(where: { $0.hasPrefix("turn:") || $0.hasPrefix("turns:") }) })
        else { throw StandError.invalidConfiguration }
        if let trustedCertificate {
            guard let bytes = Data(base64Encoded: trustedCertificate), (256...16384).contains(bytes.count)
            else { throw StandError.invalidConfiguration }
        }
        self.server = server
        self.token = token
        self.role = role
        self.iceServers = iceServers
        self.relayOnly = relayOnly
        self.trustedCertificate = trustedCertificate
    }

    public static func decode(_ data: Data, expectedRole: StandRole) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.role == expectedRole else { throw StandError.wrongRole }
        return try Self(server: value.server, token: value.token, role: value.role,
                        iceServers: value.iceServers, relayOnly: value.relayOnly, trustedCertificate: value.trustedCertificate)
    }
}

public enum StandError: Error, LocalizedError {
    case invalidConfiguration, wrongRole

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration: "Не вдалося підключитися. Спробуйте налаштувати «Поруч» ще раз."
        case .wrongRole: "Цей файл призначений для іншого пристрою."
        }
    }
}

public struct Signal: Codable, Sendable {
    public var type: String
    public var sdp: String?
    public var candidate: String?
    public var sdpMid: String?
    public var sdpMLineIndex: Int32?
    public var epoch: Int?
    public var revision: Int?
    public var message: String?

    public init(_ type: String, sdp: String? = nil, candidate: String? = nil, sdpMid: String? = nil,
                sdpMLineIndex: Int32? = nil, epoch: Int? = nil, revision: Int? = nil, message: String? = nil) {
        self.type = type
        self.sdp = sdp
        self.candidate = candidate
        self.sdpMid = sdpMid
        self.sdpMLineIndex = sdpMLineIndex
        self.epoch = epoch
        self.revision = revision
        self.message = message
    }
}

public struct SessionGuard: Sendable {
    public private(set) var ended = false
    public private(set) var conversationStarted = false
    public private(set) var shareEpoch = 0
    public private(set) var sharing = false
    public private(set) var videoMode: VideoMode = .none
    public private(set) var revision = 0

    public init() {}

    @discardableResult
    public mutating func receive(_ signal: Signal) -> Bool {
        guard !ended else { return false }
        if let incoming = signal.revision {
            guard incoming > revision else { return false }
            revision = incoming
        }
        switch signal.type {
        case "started": conversationStarted = true
        case "shareStarted":
            guard conversationStarted, let epoch = signal.epoch, epoch > shareEpoch else { return false }
            shareEpoch = epoch
            sharing = true
            videoMode = .screen
        case "cameraStarted":
            guard conversationStarted, let epoch = signal.epoch, epoch > shareEpoch, !sharing else { return false }
            shareEpoch = epoch
            sharing = true
            videoMode = .camera
        case "shareStopped", "cameraStopped":
            guard let epoch = signal.epoch, epoch == shareEpoch else { return false }
            sharing = false
            videoMode = .none
        case "ended": end()
        default: break
        }
        return true
    }

    public mutating func end() {
        ended = true
        sharing = false
        videoMode = .none
        conversationStarted = false
    }
}
