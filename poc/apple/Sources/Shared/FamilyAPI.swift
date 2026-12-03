import Foundation
import PoruchCore

@MainActor
final class FamilyAPI {
    let config: FamilyConfiguration
    private let session: URLSession
    private var socket: URLSessionWebSocketTask?
    private var receiving: Task<Void, Never>?

    init(_ config: FamilyConfiguration) throws {
        self.config = config
        var components = URLComponents(url: config.api, resolvingAgainstBaseURL: false)!
        components.scheme = "wss"
        let url = components.url!
        let stand = try StandConnection(server: url, token: config.token ?? config.enrollmentToken ?? "", role: config.role,
                                       iceServers: [], relayOnly: false, trustedCertificate: config.trustedCertificate)
        session = URLSession(configuration: .ephemeral, delegate: StandTrustDelegate(connection: stand), delegateQueue: nil)
    }

    func call<T: Decodable>(_ path: String, method: String = "GET", body: [String: String]? = nil) async throws -> T {
        let url = config.api.appendingPathComponent(path)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 10
        if let token = config.token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data,response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw FamilyAPIError.network }
        guard (200..<300).contains(http.statusCode) else { throw FamilyAPIError.status(http.statusCode) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    func events(_ onSnapshot: @escaping (FamilySnapshot) -> Void) {
        receiving?.cancel()
        socket?.cancel(with: .normalClosure, reason: nil)
        receiving = Task { [weak self] in
            var delay = 2
            while !Task.isCancelled {
                guard let self else { return }
                var components = URLComponents(url: self.config.api.appendingPathComponent("events"), resolvingAgainstBaseURL: false)!
                components.scheme = "wss"
                var request = URLRequest(url: components.url!)
                request.setValue("Bearer \(self.config.token ?? "")", forHTTPHeaderField: "Authorization")
                let task = self.session.webSocketTask(with: request)
                self.socket = task
                task.resume()
                do {
                    while !Task.isCancelled {
                        let value = try await task.receive()
                        let data: Data
                        switch value {
                        case .string(let text): data = Data(text.utf8)
                        case .data(let bytes): data = bytes
                        @unknown default: continue
                        }
                        let decoder = JSONDecoder()
                        decoder.keyDecodingStrategy = .convertFromSnakeCase
                        let snapshot = try decoder.decode(FamilySnapshot.self, from: data)
                        if !Task.isCancelled { onSnapshot(snapshot) }
                        delay = 2
                    }
                } catch { }
                task.cancel(with: .normalClosure, reason: nil)
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
    }

    func close() {
        receiving?.cancel()
        receiving = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        session.invalidateAndCancel()
    }
}

enum FamilyAPIError: Error, LocalizedError {
    case network, status(Int)
    var errorDescription: String? {
        switch self {
        case .network: "Не вдалося з’єднатися. Перевірте інтернет і спробуйте ще раз."
        case .status(401): "Цей пристрій відключено. Попросіть близьку людину підключити його знову."
        case .status(403): "Цю дію зараз виконати не можна."
        case .status(404): "Запрошення вже недійсне або прохання скасовано."
        case .status(409): "Щось уже змінилося. Спробуйте ще раз."
        case .status(429): "Забагато спроб. Зачекайте хвилину й спробуйте знову."
        case .status: "Щось пішло не так. Спробуйте ще раз трохи згодом."
        }
    }
}
