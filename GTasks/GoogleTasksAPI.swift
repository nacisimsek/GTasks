import Foundation
import AppKit
import UserNotifications
import Security
import CommonCrypto

// MARK: - Google Tasks API Client

class GoogleTasksAPI: ObservableObject {
    static let shared = GoogleTasksAPI()

    private var clientID: String? { keychainGet(key: "oauthClientID") }
    private var clientSecret: String? { keychainGet(key: "oauthClientSecret") }
    var hasCredentials: Bool { clientID != nil && clientSecret != nil }
    private let scope = "https://www.googleapis.com/auth/tasks.readonly"
    private let tokenURL = "https://oauth2.googleapis.com/token"
    private let tasksBaseURL = "https://tasks.googleapis.com/tasks/v1"

    @Published var isSignedIn = false
    @Published var overdueCount = 0
    @Published var todayCount = 0

    var onBadgeUpdate: ((Int, Int, [String]) -> Void)?

    private var accessToken: String?
    private var refreshToken: String?
    private var tokenExpiry: Date?
    private var pollTimer: Timer?
    private var notifiedTaskIDs: Set<String> = []
    private var isFirstPoll = true
    private var callbackServer: OAuthCallbackServer?
    private var currentCodeVerifier: String?

    init() {
        loadTokens()
        if refreshToken != nil && hasCredentials {
            isSignedIn = true
            refreshAccessToken { [weak self] success in
                if success {
                    DispatchQueue.main.async { self?.startPolling() }
                } else {
                    DispatchQueue.main.async {
                        self?.isSignedIn = false
                        print("[GTasks API] Token refresh failed on launch, falling back to DOM scanner")
                    }
                }
            }
        } else if refreshToken != nil && !hasCredentials {
            // Stale tokens without credentials — clean up
            print("[GTasks API] Found tokens but no credentials, cleaning up")
            deleteTokens()
        }
    }

    // MARK: - Credential Management

    func saveCredentials(clientID: String, clientSecret: String) {
        keychainSet(key: "oauthClientID", value: clientID)
        keychainSet(key: "oauthClientSecret", value: clientSecret)
    }

    func clearCredentials() {
        keychainDelete(key: "oauthClientID")
        keychainDelete(key: "oauthClientSecret")
    }

    func promptForCredentials() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Google API Credentials"
        alert.informativeText = "To enable notifications, enter your Google Cloud OAuth credentials.\n\nSee the README on GitHub for setup instructions."
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .informational

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 58))

        let idField = NSTextField(frame: NSRect(x: 0, y: 32, width: 400, height: 22))
        idField.placeholderString = "Client ID (xxxxx.apps.googleusercontent.com)"
        idField.font = .systemFont(ofSize: 12)

        let secretField = NSTextField(frame: NSRect(x: 0, y: 4, width: 400, height: 22))
        secretField.placeholderString = "Client Secret (GOCSPX-xxxxx)"
        secretField.font = .systemFont(ofSize: 12)

        container.addSubview(idField)
        container.addSubview(secretField)
        alert.accessoryView = container

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()

        if response == .alertFirstButtonReturn {
            let id = idField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let secret = secretField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !secret.isEmpty else { return false }
            saveCredentials(clientID: id, clientSecret: secret)
            return true
        }
        return false
    }

    // MARK: - OAuth 2.0 Flow (Local HTTP Server)

    func signIn() {
        if !hasCredentials {
            guard promptForCredentials() else { return }
        }
        guard let clientID = clientID else { return }

        let server = OAuthCallbackServer()
        callbackServer = server

        server.onCodeReceived = { [weak self] code in
            guard let self = self, let verifier = self.currentCodeVerifier else { return }
            let port = self.callbackServer?.port ?? 0
            self.exchangeCodeForTokens(code: code, codeVerifier: verifier, port: port)
            self.callbackServer = nil
            self.currentCodeVerifier = nil
        }

        let port = server.start()
        guard port > 0 else {
            print("[GTasks API] Failed to start callback server")
            return
        }

        let codeVerifier = generateCodeVerifier()
        let codeChallenge = generateCodeChallenge(from: codeVerifier)
        currentCodeVerifier = codeVerifier

        let redirectURI = "http://127.0.0.1:\(port)"

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]

        let authURL = components.url!
        print("[GTasks API] Opening browser for sign-in (callback port: \(port))")
        NSWorkspace.shared.open(authURL)
    }

    func signOut(clearCreds: Bool = false) {
        accessToken = nil
        refreshToken = nil
        tokenExpiry = nil
        isSignedIn = false
        pollTimer?.invalidate()
        pollTimer = nil
        notifiedTaskIDs.removeAll()
        isFirstPoll = true
        deleteTokens()
        if clearCreds { clearCredentials() }
        overdueCount = 0
        todayCount = 0
        onBadgeUpdate?(0, 0, [])
        print("[GTasks API] Signed out\(clearCreds ? " (credentials cleared)" : "")")
    }

    // MARK: - Token Exchange

    private func exchangeCodeForTokens(code: String, codeVerifier: String, port: UInt16) {
        guard let clientID = clientID, let clientSecret = clientSecret else { return }
        let params = [
            "code": code,
            "client_id": clientID,
            "client_secret": clientSecret,
            "redirect_uri": "http://127.0.0.1:\(port)",
            "grant_type": "authorization_code",
            "code_verifier": codeVerifier,
        ]

        postTokenRequest(params: params) { [weak self] in
            self?.startPolling()
        }
    }

    private func refreshAccessToken(completion: @escaping (Bool) -> Void) {
        guard let refreshToken = refreshToken,
              let clientID = clientID,
              let clientSecret = clientSecret else {
            completion(false)
            return
        }

        let params = [
            "refresh_token": refreshToken,
            "client_id": clientID,
            "client_secret": clientSecret,
            "grant_type": "refresh_token",
        ]

        postTokenRequest(params: params, completion: { completion(true) })
    }

    private func postTokenRequest(params: [String: String], completion: (() -> Void)? = nil) {
        var request = URLRequest(url: URL(string: tokenURL)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = params.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)" }
            .joined(separator: "&").data(using: .utf8)

        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            guard let data = data, error == nil,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                print("[GTasks API] Token request failed: \(error?.localizedDescription ?? "parse error")")
                return
            }

            if let errorMsg = json["error"] as? String {
                print("[GTasks API] Token error: \(errorMsg) - \(json["error_description"] as? String ?? "")")
                return
            }

            DispatchQueue.main.async {
                if let access = json["access_token"] as? String {
                    self?.accessToken = access
                    let expiresIn = json["expires_in"] as? Int ?? 3600
                    self?.tokenExpiry = Date().addingTimeInterval(TimeInterval(expiresIn - 60))
                }
                if let refresh = json["refresh_token"] as? String {
                    self?.refreshToken = refresh
                }
                self?.isSignedIn = true
                self?.saveTokens()
                print("[GTasks API] Tokens updated, signed in")
                completion?()
            }
        }.resume()
    }

    // MARK: - API Polling

    func startPolling() {
        pollTimer?.invalidate()
        print("[GTasks API] Starting API polling (every 60s)")
        fetchOverdueTasks()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.fetchOverdueTasks()
        }
    }

    private func ensureValidToken(completion: @escaping (Bool) -> Void) {
        if let expiry = tokenExpiry, Date() < expiry, accessToken != nil {
            completion(true)
            return
        }
        refreshAccessToken(completion: completion)
    }

    func fetchOverdueTasks() {
        ensureValidToken { [weak self] success in
            guard success else {
                print("[GTasks API] Token refresh failed, skipping poll")
                return
            }
            self?.fetchAllTaskLists()
        }
    }

    private func fetchAllTaskLists() {
        apiGet(path: "/users/@me/lists?maxResults=100") { [weak self] json in
            guard let items = json["items"] as? [[String: Any]] else { return }
            let listIDs = items.compactMap { $0["id"] as? String }
            print("[GTasks API] Found \(listIDs.count) task lists")
            self?.fetchTasksFromLists(listIDs: listIDs)
        }
    }

    private func fetchTasksFromLists(listIDs: [String]) {
        var allOverdue: [(id: String, title: String, due: Date)] = []
        var allToday: [(id: String, title: String, due: Date)] = []
        var allUpcoming: [(id: String, title: String, due: Date)] = []
        let group = DispatchGroup()

        let now = Date()
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday)!
        let upcoming24h = now.addingTimeInterval(24 * 3600)

        for listID in listIDs {
            group.enter()
            let encodedID = listID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
            apiGet(path: "/lists/\(encodedID)/tasks?maxResults=100&showCompleted=false&showHidden=false") { json in
                defer { group.leave() }
                guard let items = json["items"] as? [[String: Any]] else { return }

                for item in items {
                    guard let title = item["title"] as? String, !title.isEmpty,
                          let dueStr = item["due"] as? String,
                          let id = item["id"] as? String,
                          let status = item["status"] as? String, status != "completed" else { continue }

                    let formatter = ISO8601DateFormatter()
                    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    guard let dueDate = formatter.date(from: dueStr)
                            ?? ISO8601DateFormatter().date(from: dueStr) else { continue }

                    if dueDate < startOfToday {
                        allOverdue.append((id: id, title: title, due: dueDate))
                    } else if dueDate < startOfTomorrow {
                        allToday.append((id: id, title: title, due: dueDate))
                    } else if dueDate < upcoming24h {
                        allUpcoming.append((id: id, title: title, due: dueDate))
                    }
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            let totalBadge = allOverdue.count + allToday.count
            let overdueNames = allOverdue.map { $0.title }

            self.overdueCount = allOverdue.count
            self.todayCount = allToday.count

            print("[GTasks API] Results — Overdue: \(allOverdue.count), Today: \(allToday.count), Upcoming: \(allUpcoming.count)")

            self.onBadgeUpdate?(totalBadge, allToday.count, overdueNames)
            self.processNotifications(overdue: allOverdue, today: allToday, upcoming: allUpcoming)
        }
    }

    // MARK: - Notifications

    private func processNotifications(
        overdue: [(id: String, title: String, due: Date)],
        today: [(id: String, title: String, due: Date)],
        upcoming: [(id: String, title: String, due: Date)]
    ) {
        // First poll: silently record existing overdue tasks (no spam)
        if isFirstPoll {
            notifiedTaskIDs = Set(overdue.map { $0.id })
            isFirstPoll = false
            return
        }

        // Clean up completed/removed tasks from tracking
        let currentOverdueIDs = Set(overdue.map { $0.id })
        notifiedTaskIDs = notifiedTaskIDs.intersection(currentOverdueIDs)

        // Only notify for tasks that NEWLY became overdue (due date fully passed)
        // We do NOT notify for "due today" — we can't know the exact time
        let newOverdue = overdue.filter { !notifiedTaskIDs.contains($0.id) }
        if !newOverdue.isEmpty {
            for task in newOverdue { notifiedTaskIDs.insert(task.id) }
            sendNotification(
                title: newOverdue.count == 1 ? "Task Overdue" : "\(newOverdue.count) Tasks Overdue",
                body: newOverdue.map { $0.title }.prefix(5).joined(separator: "\n")
            )
            print("[GTasks API] Notified for \(newOverdue.count) newly overdue task(s)")
        }
    }

    private func sendNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - API Helper

    private func apiGet(path: String, completion: @escaping ([String: Any]) -> Void) {
        guard let token = accessToken else { return }
        var request = URLRequest(url: URL(string: tasksBaseURL + path)!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let data = data, error == nil,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                print("[GTasks API] API error: \(error?.localizedDescription ?? "parse error")")
                return
            }

            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 401 {
                print("[GTasks API] Token expired, will refresh on next poll")
                DispatchQueue.main.async { self?.tokenExpiry = nil }
                return
            }

            completion(json)
        }.resume()
    }

    // MARK: - PKCE Helpers

    private func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func generateCodeChallenge(from verifier: String) -> String {
        let data = Data(verifier.utf8)
        var hash = [UInt8](repeating: 0, count: 32)
        data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &hash) }
        return Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Keychain Token Storage

    private let keychainService = "com.nacisimsek.GTasks"

    private func saveTokens() {
        if let access = accessToken { keychainSet(key: "accessToken", value: access) }
        if let refresh = refreshToken { keychainSet(key: "refreshToken", value: refresh) }
        if let expiry = tokenExpiry {
            keychainSet(key: "tokenExpiry", value: String(expiry.timeIntervalSince1970))
        }
    }

    private func loadTokens() {
        accessToken = keychainGet(key: "accessToken")
        refreshToken = keychainGet(key: "refreshToken")
        if let expiryStr = keychainGet(key: "tokenExpiry"), let interval = Double(expiryStr) {
            tokenExpiry = Date(timeIntervalSince1970: interval)
        }
    }

    private func deleteTokens() {
        keychainDelete(key: "accessToken")
        keychainDelete(key: "refreshToken")
        keychainDelete(key: "tokenExpiry")
    }

    private func keychainSet(key: String, value: String) {
        let data = value.data(using: .utf8)!
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }

    private func keychainGet(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func keychainDelete(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - OAuth Callback Server (Local HTTP)

class OAuthCallbackServer {
    private var serverSocket: Int32 = -1
    private(set) var port: UInt16 = 0
    var onCodeReceived: ((String) -> Void)?

    func start() -> UInt16 {
        serverSocket = socket(AF_INET, SOCK_STREAM, 0)
        guard serverSocket >= 0 else { return 0 }

        var reuse: Int32 = 1
        setsockopt(serverSocket, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(serverSocket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { Darwin.close(serverSocket); return 0 }

        guard listen(serverSocket, 1) == 0 else { Darwin.close(serverSocket); return 0 }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(serverSocket, $0, &addrLen)
            }
        }
        port = UInt16(bigEndian: boundAddr.sin_port)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptConnection()
        }

        return port
    }

    private func acceptConnection() {
        let clientSocket = accept(serverSocket, nil, nil)
        guard clientSocket >= 0 else { return }

        var buffer = [UInt8](repeating: 0, count: 8192)
        let bytesRead = read(clientSocket, &buffer, buffer.count)
        guard bytesRead > 0 else { Darwin.close(clientSocket); return }

        let request = String(bytes: buffer.prefix(bytesRead), encoding: .utf8) ?? ""

        if let firstLine = request.split(separator: "\r\n").first,
           let urlPart = firstLine.split(separator: " ").dropFirst().first,
           let components = URLComponents(string: "http://localhost\(urlPart)"),
           let code = components.queryItems?.first(where: { $0.name == "code" })?.value {

            let html = """
            <html><body style="font-family:-apple-system,system-ui;text-align:center;padding:80px 20px;">
            <h2 style="color:#34A853;">Sign-in successful!</h2>
            <p style="color:#666;">You can close this tab and return to GTasks.</p>
            </body></html>
            """
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            _ = response.withCString { write(clientSocket, $0, Int(strlen($0))) }
            Darwin.close(clientSocket)

            DispatchQueue.main.async {
                self.onCodeReceived?(code)
            }
        } else {
            Darwin.close(clientSocket)
        }

        stop()
    }

    func stop() {
        if serverSocket >= 0 {
            Darwin.close(serverSocket)
            serverSocket = -1
        }
    }
}
