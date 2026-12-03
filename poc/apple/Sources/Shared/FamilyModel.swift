import Foundation
import Combine
import Security
import PoruchCore
#if os(iOS)
import UIKit
#else
import AppKit
import UserNotifications
#endif

@MainActor
final class FamilyModel: ObservableObject {
    @Published private(set) var requestTimeline = SessionTimeline()
    private var observedRequestId: String?
    @Published private(set) var snapshot: FamilySnapshot?
    @Published private(set) var configured = false
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var offline = false
    @Published private(set) var invite: FamilyInvite?
    @Published private(set) var preview: InvitePreview?
    @Published private(set) var activeSessionId: String?
    @Published private(set) var conversationName = ""
    @Published private(set) var incomingEnrollment: FamilyConfiguration?
    @Published private(set) var pendingInviteText: String?
    @Published private(set) var pushRegistrationSummary = "Дозвольте сповіщення, щоб не пропустити прохання про допомогу, коли «Поруч» згорнуто."
    @Published private(set) var showFeedback = false
    @Published private(set) var feedback: String?

    var hasConfirmedFamily: Bool {
        guard let snapshot else { return false }
        return snapshot.families.contains { family in
            guard !family.pendingConfirmation, family.ownerId != nil else { return false }
            if role == .recipient { return family.helpers.contains(where: \.confirmed) }
            return family.helpers.contains { $0.id == snapshot.device.id && $0.confirmed }
        }
    }
    var setupCompleted: Bool {
        guard let id = snapshot?.device.id else { return false }
        return UserDefaults.standard.bool(forKey: "poruch.setup.\(id)")
    }
    func completeSetup() {
        guard hasConfirmedFamily, let id = snapshot?.device.id else { return }
        UserDefaults.standard.set(true, forKey: "poruch.setup.\(id)")
    }
    func receiveInvite(_ token: String) {
        pendingInviteText = token
    }
    func reportImportFailure() { error = "Не вдалося відкрити файл. Спробуйте вибрати його ще раз." }
    func submitFeedback(_ value: String?) {
        feedback = value
        showFeedback = false
    }
    @Published var fallbackNumber = "" {
        didSet { UserDefaults.standard.set(fallbackNumber, forKey: "poruch.fallbackNumber") }
    }
    var fallbackNumberIsInvalid: Bool {
        !fallbackNumber.isEmpty && FallbackPhone.normalized(fallbackNumber) == nil
    }
    var canCallFallback: Bool {
        role == .recipient && !Silence.enabled && FallbackPhone.normalized(fallbackNumber) != nil
    }
    let role: StandRole
    let media: StandModel
    private var api: FamilyAPI?
    private var config: FamilyConfiguration?
    private var refreshTask: Task<Void,Never>?
    private var generation = UUID()
    private var requestKey: String?
    private var inviteToClaim: String?
    private var requestedCallId: String?

    init(role: StandRole, media: StandModel) {
        self.role = role
        self.media = media
        fallbackNumber = UserDefaults.standard.string(forKey: "poruch.fallbackNumber") ?? ""
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"ua.poruch.family",
                                   kSecAttrAccount as String:role.rawValue,kSecReturnData as String:true]
        var value: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
           let data = value as? Data,
           let config = try? JSONDecoder().decode(FamilyConfiguration.self, from: data).validated(for: role) {
            try? activate(config)
        }
    }

    func importFile(_ url: URL) async {
        guard activeSessionId == nil else { return }
        await perform {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard ((try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0) < 65536 else { throw StandError.invalidConfiguration }
            let config = try JSONDecoder().decode(FamilyConfiguration.self, from: Data(contentsOf: url)).validated(for: self.role)
            try await self.connectDevice(config)
        }
    }

    func previewEnrollment(_ url: URL) {
        guard role == .recipient, activeSessionId == nil, !busy else { return }
        do {
            incomingEnrollment = try RecipientEnrollment.decode(url)
        } catch {
            self.error = "Посилання для підключення недійсне. Попросіть близьку людину показати чинний QR-код."
        }
    }

    func dismissEnrollment() { incomingEnrollment = nil }

    func clearError() { error = nil }

    func confirmEnrollment() async {
        guard let configuration = incomingEnrollment, activeSessionId == nil else { return }
        incomingEnrollment = nil
        await perform {
            do {
                try await self.connectDevice(configuration)
            } catch FamilyAPIError.status(403) {
                self.error = "Код підключення вже використано або його строк дії минув. Попросіть новий код."
            }
        }
    }

    private func connectDevice(_ configuration: FamilyConfiguration) async throws {
        var config = configuration
        if let enrollment = config.enrollmentToken {
            let temporary = try FamilyAPI(config)
            defer { temporary.close() }
            let result: EnrollmentResponse = try await temporary.call("enroll",method:"POST",body:["token":enrollment])
            guard result.device.role == role else { throw StandError.wrongRole }
            config.token = result.token
            config.enrollmentToken = nil
        }
        try save(config)
        try activate(config)
    }

    private func save(_ config: FamilyConfiguration) throws {
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"ua.poruch.family",kSecAttrAccount as String:role.rawValue]
        var item = query
        item[kSecValueData as String] = try JSONEncoder().encode(config)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String:item[kSecValueData as String]!] as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(item as CFDictionary,nil) == errSecSuccess else { throw FamilyAPIError.network }
        } else if status != errSecSuccess { throw FamilyAPIError.network }
    }

    private func activate(_ config: FamilyConfiguration) throws {
        refreshTask?.cancel()
        api?.close()
        generation = UUID()
        requestedCallId = nil
        requestKey = nil
        snapshot = nil
        self.config = config
        let client = try FamilyAPI(config)
        api = client
        configured = true
        let current = generation
        client.events { [weak self] value in
            guard let self, self.generation == current else { return }
            self.apply(value)
        }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.generation == current else { return }
                await self.refresh()
                try? await Task.sleep(for:.seconds(2))
            }
        }
    }

    func refresh() async {
        guard let api else { return }
        let current = generation
        do {
            let value: FamilySnapshot = try await api.call("snapshot")
            guard generation == current else { return }
            offline = false
            apply(value)
        } catch {
            guard generation == current else { return }
            offline = true
        }
    }

    private func apply(_ value: FamilySnapshot) {
        if let prior = snapshot, value.revision < prior.revision { return }
        snapshot = value
        if role == .helper,
           let request = value.families.flatMap(\.requests).first(where: { $0.state == "pending" }),
           observedRequestId != request.id {
            observedRequestId = request.id
            requestTimeline = SessionTimeline()
            requestTimeline.record(.requestObserved)
        }
        offline = false
        if let id = activeSessionId, !value.families.contains(where:{$0.sessions.contains(where:{$0.id == id})}) {
            media.end()
            activeSessionId = nil
            showFeedback = role == .recipient
        }
        joinRequestedCallIfReady()
    }

    private func joinRequestedCallIfReady() {
        guard role == .recipient, !busy, activeSessionId == nil,
              let requestId = requestedCallId, let snapshot,
              let family = snapshot.families.first(where: { $0.requests.contains { $0.id == requestId } }) else { return }
        if let session = family.sessions.first(where: { $0.requestId == requestId && $0.recipientId == snapshot.device.id }) {
            requestedCallId = nil
            Task { await begin(session.id) }
        } else if family.requests.contains(where: { $0.id == requestId && ["cancelled", "expired", "declined"].contains($0.state) }) {
            requestedCallId = nil
        }
    }

    private func perform(_ operation: @escaping () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false; joinRequestedCallIfReady() }
        do { try await operation(); await refresh() }
        catch {
            if let failure = error as? FamilyAPIError {
                #if os(iOS)
                switch failure {
                case .network: self.error = "Не вдалося підключитися. Перевірте інтернет і спробуйте ще раз."
                case .status(401), .status(403), .status(404), .status(409), .status(429):
                    self.error = failure.errorDescription
                case .status: self.error = "Не вдалося виконати дію. Спробуйте ще раз."
                }
                #else
                self.error = failure.errorDescription
                #endif
            } else if let failure = error as? StandError {
                self.error = failure.errorDescription
            } else if let failure = error as? URLError, failure.code == .notConnectedToInternet || failure.code == .networkConnectionLost {
                self.error = "Немає зв’язку з інтернетом. Перевірте Wi-Fi і спробуйте ще раз."
            } else if let failure = error as? URLError, failure.code == .timedOut || failure.code == .cannotConnectToHost || failure.code == .cannotFindHost {
                self.error = "Немає зв’язку з близькими. Перевірте інтернет і спробуйте ще раз."
            } else if error is URLError {
                self.error = "Не вдалося підключитися. Попросіть близьку людину показати новий QR-код."
            } else {
                self.error = "Не вдалося підключитися. Перевірте інтернет і спробуйте ще раз."
            }
            await refresh()
        }
    }

    func createFamily() async { await perform { let _: FamilyStateResponse = try await self.requireAPI().call("families",method:"POST",body:[:]) } }
    func createInvite(_ family: String) async { await perform { self.invite = try await self.requireAPI().call("families/\(family)/invites",method:"POST",body:[:]) } }
    func previewInvite(_ token: String) async { await perform {
        self.preview = nil
        self.inviteToClaim = nil
        let text = token.trimmingCharacters(in:.whitespacesAndNewlines)
        let candidate = URLComponents(string:text)?.queryItems?.first(where:{$0.name=="token"})?.value ?? text
        self.preview = try await self.requireAPI().call("invites/preview",method:"POST",body:["token":candidate])
        self.inviteToClaim = candidate
    } }
    func claimInvite() async { await perform {
        guard let token = self.inviteToClaim else { return }
        let _: OperationResult = try await self.requireAPI().call("invites/claim",method:"POST",body:["token":token])
        self.preview = nil
        self.inviteToClaim = nil
        self.pendingInviteText = nil
    } }
    func membership(_ family:String,helper:String,action:String) async { await perform {
        let _: OperationResult = try await self.requireAPI().call("families/\(family)/helpers/\(helper)/\(action)",method:"POST",body:[:])
    } }
    func request(_ family:String) async { await perform {
        self.showFeedback = false
        self.feedback = nil
        if self.requestKey == nil {
            self.requestKey = UUID().uuidString
            self.requestTimeline = SessionTimeline()
            self.requestTimeline.record(.requestSending)
        }
        let request: HelpRequest = try await self.requireAPI().call("families/\(family)/requests",method:"POST",body:["idempotencyKey":self.requestKey!])
        self.requestedCallId = request.id
        self.requestTimeline.record(.requestCreated)
        self.requestKey = nil
    } }
    func cancel(_ id:String) async { await perform {
        let _: OperationResult = try await self.requireAPI().call("requests/\(id)/cancel",method:"POST",body:[:])
        self.requestedCallId = nil
        self.requestKey = nil
    } }
    func decline(_ id:String) async { await perform {
        let _: OperationResult = try await self.requireAPI().call("requests/\(id)/decline",method:"POST",body:[:])
    } }
    func accept(_ id:String) async { await perform {
        guard !self.offline,
              let request = self.snapshot?.families.flatMap(\.requests).first(where: { $0.id == id && $0.state == "pending" }),
              RequestCountdown.state(expiresAt: request.expiresAt, now: Date(), offline: false).canAccept else {
            self.error = "Це прохання вже неактуальне."
            return
        }
        let session: HelpSession
        do {
            session = try await self.requireAPI().call("requests/\(id)/accept",method:"POST",body:[:])
        } catch FamilyAPIError.status(409) {
            await self.refresh()
            self.error = "Уже допомагає хтось інший або прохання скасовано."
            return
        }
        self.requestTimeline.record(.requestAccepted)
        await self.refresh()
        try await self.join(session.id)
    } }
    func begin(_ id:String) async { await perform { try await self.join(id) } }
    private func join(_ id:String) async throws {
        guard activeSessionId == nil, let snapshot,
              let family = snapshot.families.first(where: { $0.sessions.contains { $0.id == id } }),
              let session = family.sessions.first(where: { $0.id == id }) else { throw FamilyAPIError.status(409) }
        if role == .recipient {
            conversationName = family.helpers.first(where: { $0.id == session.helperId })?.name ?? "Помічник"
        } else {
            conversationName = family.recipient?.name ?? "Близька людина"
        }
        let raw: StandConnection = try await requireAPI().call("sessions/\(id)/join",method:"POST",body:[:])
        guard raw.role == role else { throw StandError.wrongRole }
        let connection = try StandConnection(server:raw.server,token:raw.token,role:raw.role,iceServers:raw.iceServers,relayOnly:raw.relayOnly,trustedCertificate:raw.trustedCertificate)
        activeSessionId = id
        showFeedback = false
        feedback = nil
        media.useSession(connection, automaticVoice: true)
        media.connect()
    }
    func endSession(_ id:String) async { await perform {
        let _: OperationResult = try await self.requireAPI().call("sessions/\(id)/end",method:"POST",body:[:])
    } }
    func finishMedia() async {
        guard let id = activeSessionId else { return }
        activeSessionId = nil
        let mediaError = media.error
        media.end()
        if let mediaError { error = mediaError }
        showFeedback = role == .recipient
        do { let _: OperationResult = try await requireAPI().call("sessions/\(id)/end",method:"POST",body:[:]) }
        catch { self.error = "Розмову завершено." }
        await refresh()
    }
    func callFallback() async {
        guard !Silence.enabled else { return }
        guard let number = FallbackPhone.normalized(fallbackNumber), let url = URL(string: "tel:\(number)") else {
            error = "Номер для звичайного дзвінка недійсний. Перевірте його в налаштуваннях."
            return
        }
        #if os(iOS)
        await finishMedia()
        if let pending = snapshot?.families.flatMap(\.requests).first(where:{$0.state == "pending"}) { await cancel(pending.id) }
        guard await UIApplication.shared.open(url) else {
            error = "Не вдалося відкрити звичайний дзвінок. Перевірте номер і зателефонуйте через застосунок «Телефон»."
            return
        }
        #endif
    }
    #if os(macOS)
    func notificationRegistrationFailed() { // Локальні сповіщення працюють і без APNs, тож користувачу тут нічого робити.
        pushRegistrationSummary = "Тримайте «Поруч» запущеним, щоб не пропустити прохання про допомогу." }
    func enableNotifications() async {
        do {
            if try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert]) {
                pushRegistrationSummary = "Сповіщення увімкнено. Тримайте «Поруч» запущеним."
                if Bundle.main.object(forInfoDictionaryKey: "PoruchRegisterAPNs") as? Bool == true {
                    NSApplication.shared.registerForRemoteNotifications()
                }
            } else {
                pushRegistrationSummary = "Сповіщення вимкнено. Дозвольте їх у системних налаштуваннях."
                self.error = "Сповіщення вимкнено. Тримайте «Поруч» відкритим, щоб не пропустити прохання про допомогу."
            }
        } catch { self.error = "Не вдалося ввімкнути сповіщення." }
    }
    func pushToken(_ token:String) async {
        do {
            let _: OperationResult = try await requireAPI().call("push-token",method:"POST",body:["token":token])
            pushRegistrationSummary = "Сповіщення увімкнено."
        }
        catch { pushRegistrationSummary = "Тримайте «Поруч» запущеним, щоб не пропустити прохання про допомогу." }
    }
    #endif
    func logout() async { await perform {
        do { let _: OperationResult = try await self.requireAPI().call("device",method:"DELETE") }
        catch FamilyAPIError.status(401) { }
        self.media.end()
        self.refreshTask?.cancel()
        self.api?.close()
        self.api = nil
        self.generation = UUID()
        SecItemDelete([kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"ua.poruch.family",kSecAttrAccount as String:self.role.rawValue] as CFDictionary)
        self.snapshot = nil
        self.requestTimeline = SessionTimeline()
        self.observedRequestId = nil
        self.config = nil
        self.configured = false
        self.activeSessionId = nil
        self.preview = nil
        self.invite = nil
        self.inviteToClaim = nil
        self.pendingInviteText = nil
        self.requestedCallId = nil
        self.showFeedback = false
        self.feedback = nil
    } }
    private func requireAPI() throws -> FamilyAPI { guard let api else { throw FamilyAPIError.network }; return api }
}
private struct FamilyStateResponse: Decodable { let id: String }
