import AppKit
import CryptoKit
import LocalAuthentication
import Network
import PadStepsCore
import Security

enum PadError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

/// Signs in to Google Health and keeps the token in this Mac's Keychain.
@MainActor
final class GoogleConnection: ObservableObject {
    private struct Token: Codable { var access: String, refresh: String, expires: Date }
    private static let scopes = ["activity_and_fitness.readonly", "activity_and_fitness.writeonly", "health_metrics_and_measurements.readonly"]
        .map { "https://www.googleapis.com/auth/googlehealth.\($0)" }

    @Published private(set) var connected = false
    @Published private(set) var signingIn = false
    @Published private(set) var problem: String?
    let clientID: String
    private let clientSecret: String
    private var token: Token?
    private var listener: NWListener?
    private var timeout: Task<Void, Never>?
    private var verifier = "", expectedState = "", redirect = ""
    private let keychainItem: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "org.padsteps.desktop") + ".google",
        kSecAttrAccount as String: "oauth"]

    init() {
        let json = Bundle.main.url(forResource: "oauth-client", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: Any]] }
        clientID = json?["installed"]?["client_id"] as? String ?? ""
        clientSecret = json?["installed"]?["client_secret"] as? String ?? ""
        restore()
    }

    // MARK: Token

    /// Called before every sync, because the Keychain can be locked when the Mac starts.
    func restore() {
        guard token == nil else { return }
        var result: CFTypeRef?
        let context = LAContext()
        context.interactionNotAllowed = true
        let query = keychainItem.merging([kSecReturnData as String: true, kSecUseAuthenticationContext as String: context]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return }
        token = try? JSONDecoder().decode(Token.self, from: data)
        connected = token != nil
    }

    private func store(_ fresh: Token) throws {
        let value: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(fresh)]
        var status = SecItemUpdate(keychainItem as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            let access = [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as Any]
            status = SecItemAdd(keychainItem.merging(value) { $1 }.merging(access) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PadError.message("Couldn’t save Google access in the Keychain (\(status)).") }
        token = fresh; connected = true; problem = nil
    }

    private func requestToken(_ fields: [String: String]) async throws -> [String: Any] {
        var form = URLComponents()
        form.queryItems = fields.merging(["client_id": clientID, "client_secret": clientSecret]) { $1 }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if (response as? HTTPURLResponse)?.statusCode == 200 { return json }
        if json["error"] as? String == "invalid_grant" {
            // Google ended this sign-in. Anything else, such as an outage, is worth retrying.
            SecItemDelete(keychainItem as CFDictionary)
            token = nil; connected = false
            throw PadError.message("Google signed you out. Connect again to keep syncing.")
        }
        throw PadError.message("Google isn’t responding. PadSteps will try again.")
    }

    private func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let saved = token else { throw PadError.message("Connect Google Health.") }
        if !forceRefresh, saved.expires.timeIntervalSinceNow > 120 { return saved.access }
        let json = try await requestToken(["refresh_token": saved.refresh, "grant_type": "refresh_token"])
        return try accept(json, refresh: saved.refresh)
    }

    @discardableResult private func accept(_ json: [String: Any], refresh: String?) throws -> String {
        guard let access = json["access_token"] as? String, let refresh = json["refresh_token"] as? String ?? refresh else {
            throw PadError.message("Google didn’t finish signing in. Try again.")
        }
        try store(Token(access: access, refresh: refresh, expires: Date().addingTimeInterval(json["expires_in"] as? Double ?? 3600)))
        return access
    }

    // MARK: Sign-in

    func signIn() async {
        guard !signingIn else { return }
        signingIn = true; problem = nil
        do {
            guard !clientID.isEmpty else { throw PadError.message("This build has no Google client. See docs/SETUP.md.") }
            verifier = randomText(); expectedState = randomText()
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let server = try NWListener(using: parameters)
            listener = server
            server.newConnectionHandler = { [weak self] connection in
                connection.start(queue: .main)
                Task { @MainActor in self?.receive(connection, so: Data()) }
            }
            server.stateUpdateHandler = { [weak self] status in
                Task { @MainActor in
                    switch status {
                    case .ready: self?.openBrowser(port: server.port?.rawValue ?? 0)
                    case .failed: self?.endSignIn(problem: "Couldn’t start Google sign-in. Try again.")
                    default: break
                    }
                }
            }
            server.start(queue: .main)
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(600))
                if !Task.isCancelled { self?.endSignIn(problem: "Sign-in timed out. Try again.") }
            }
        } catch { endSignIn(problem: error.localizedDescription) }
    }

    private func openBrowser(port: UInt16) {
        redirect = "http://127.0.0.1:\(port)/"
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = ["client_id": clientID, "redirect_uri": redirect, "response_type": "code", "state": expectedState,
                          "scope": Self.scopes.joined(separator: " "), "code_challenge_method": "S256",
                          "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL,
                          "access_type": "offline", "prompt": "consent"].map { URLQueryItem(name: $0.key, value: $0.value) }
        NSWorkspace.shared.open(url.url!)
    }

    /// Reads the one request Google's redirect makes to this Mac.
    private func receive(_ connection: NWConnection, so far: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            Task { @MainActor in
                let bytes = far + (data ?? Data())
                guard let self, error == nil, bytes.count < 16384 else { connection.cancel(); return }
                guard let text = String(data: bytes, encoding: .utf8), text.contains("\r\n\r\n") else {
                    if complete { connection.cancel() } else { self.receive(connection, so: bytes) }
                    return
                }
                let line = text.prefix { $0 != "\r\n" }.split(separator: " ")
                let items = line.count > 1 ? URLComponents(string: "http://127.0.0.1" + line[1])?.queryItems ?? [] : []
                func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
                guard self.signingIn, value("state") == self.expectedState else { connection.cancel(); return }
                self.expectedState = self.randomText()  // A sign-in answer is used once.
                let body = "You’re connected. You can close this page and go back to PadSteps."
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                await self.finishSignIn(code: value("code"))
            }
        }
    }

    private func finishSignIn(code: String?) async {
        do {
            guard let code else { throw PadError.message("Google sign-in was cancelled.") }
            let json = try await requestToken(["code": code, "code_verifier": verifier, "redirect_uri": redirect, "grant_type": "authorization_code"])
            let granted = Set((json["scope"] as? String ?? "").split(separator: " ").map(String.init))
            guard granted.isSuperset(of: Self.scopes) else { throw PadError.message("Connect again and tick every box Google shows.") }
            try accept(json, refresh: nil)
            endSignIn(problem: nil)
        } catch { endSignIn(problem: error.localizedDescription) }
    }

    private func endSignIn(problem: String?) {
        timeout?.cancel(); timeout = nil; listener?.cancel(); listener = nil
        signingIn = false; self.problem = problem
    }

    private func randomText() -> String { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64URL } }

    // MARK: Requests

    func request(_ method: String = "GET", _ path: String, query: [String: String] = [:], body: [String: Any]? = nil) async throws -> [String: Any] {
        var url = URLComponents(string: "https://health.googleapis.com/v4/" + path)!
        if !query.isEmpty { url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: url.url!, timeoutInterval: 30)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for forceRefresh in [false, true] {
            request.setValue("Bearer " + (try await accessToken(forceRefresh: forceRefresh)), forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, !forceRefresh { continue }
            guard (200..<300).contains(status) else { throw PadError.message("Google Health had a problem (\(status)). PadSteps will try again.") }
            return try JSONSerialization.jsonObject(with: data.isEmpty ? Data("{}".utf8) : data) as? [String: Any] ?? [:]
        }
        throw PadError.message("Google refused access. Connect again.")
    }

    func points(_ type: String, filter: String, query: [String: String] = [:]) async throws -> [[String: Any]] {
        var query = query, points: [[String: Any]] = []
        query["filter"] = filter
        for _ in 0..<100 {
            let page = try await request("GET", "users/me/dataTypes/\(type)/dataPoints", query: query)
            points += page["dataPoints"] as? [[String: Any]] ?? []
            guard let next = page["nextPageToken"] as? String, !next.isEmpty else { return points }
            query["pageToken"] = next
        }
        throw PadError.message("Google returned too much data to read.")
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
