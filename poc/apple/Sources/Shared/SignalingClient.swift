import Foundation
import PoruchCore
import Security

final class StandTrustDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    let certificate: Data?
    let hostname: String

    init(connection: StandConnection) {
        certificate = connection.trustedCertificate.flatMap { Data(base64Encoded: $0) }
        hostname = connection.server.host ?? ""
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let certificate else { completionHandler(.performDefaultHandling, nil); return }
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == hostname,
              let trust = challenge.protectionSpace.serverTrust,
              PinnedCertificateTrust.evaluate(trust, certificate: certificate, hostname: hostname) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

@MainActor
final class SignalingClient {
    var onSignal: ((Signal) -> Void)?
    var onFailure: (() -> Void)?
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var watchdog: Timer?
    private var lastPing = Date()
    private var generation = UUID()

    func connect(_ connection: StandConnection) {
        close()
        let current = UUID()
        generation = current
        var request = URLRequest(url: connection.server)
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral, delegate: StandTrustDelegate(connection: connection), delegateQueue: nil)
        self.session = session
        let socket = session.webSocketTask(with: request)
        task = socket
        lastPing = Date()
        socket.resume()
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == current, Date().timeIntervalSince(self.lastPing) > 5 else { return }
                self.fail()
            }
        }
        Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let value = try await socket.receive()
                    guard let self, self.generation == current else { return }
                    let data: Data
                    switch value {
                    case .string(let string): data = Data(string.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: continue
                    }
                    let signal = try JSONDecoder().decode(Signal.self, from: data)
                    if signal.type == "ping" {
                        self.lastPing = Date()
                        self.send(Signal("pong"))
                    } else {
                        self.onSignal?(signal)
                    }
                }
            } catch {
                guard let self, self.generation == current else { return }
                self.fail()
            }
        }
    }

    func send(_ signal: Signal) {
        guard let task, let data = try? JSONEncoder().encode(signal), let string = String(data: data, encoding: .utf8) else { return }
        let current = generation
        task.send(.string(string)) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.fail()
            }
        }
    }

    func close() {
        generation = UUID()
        watchdog?.invalidate()
        watchdog = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    private func fail() {
        close()
        onFailure?()
    }
}
