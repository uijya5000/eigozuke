#if os(iOS)
import Foundation
import Security

struct AIDeck: Decodable {
    let title: String
    let phrases: [Phrase]
    var summary: String? = nil
}

struct AIGrade: Decodable {
    let correct: Bool
    let feedback: String
    var correction: String? = nil
}

struct AICoaching: Decodable, Equatable {
    let text: String
    let hint: String
    let example: String
    let correction: String
    let review: String
    let correct: Bool?
}

struct AIUsage: Decodable {
    let provider: String
    let openAIReady: Bool
    let textReady: Bool
    let day: String
    let used: Int
    let limit: Int
    let estimate: Double?
    let dailyYen: Double?

    var providerName: String { AIClient.providerName(for: provider) }
}

struct AIMessage: Codable, Equatable {
    let role: String
    let content: String
}

private struct AIError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// Never replay a recording, conversation or password at a redirected address.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct AIClient {
    private struct Credentials: Codable {
        let url: URL
        let password: String
        var configurationID: String? = nil
    }

    private let credentials: Credentials
    var server: String { credentials.url.absoluteString }

    var configurationID: String { credentials.configurationID ?? server }
    static let limitKey = "AI.dailyLimit"
    private static let consentKey = "AI.consent"
    private var approvedProvider: String? {
        let record = UserDefaults.standard.dictionary(forKey: Self.consentKey)
        guard record?["id"] as? String == configurationID,
              let provider = record?["provider"] as? String,
              ["deepseek", "kimi"].contains(provider) else { return nil }
        return provider
    }

    var consentGranted: Bool { approvedProvider != nil }
    var providerName: String { Self.providerName(for: approvedProvider ?? "") }

    static func providerName(for id: String) -> String {
        switch id {
        case "kimi": return "Kimi（Moonshot AI）"
        case "deepseek": return "DeepSeek"
        default: return "未確認"
        }
    }

    func approved(_ status: AIUsage) -> Bool { approvedProvider == status.provider }

    func approve(_ status: AIUsage?) {
        if let status, ["deepseek", "kimi"].contains(status.provider) {
            UserDefaults.standard.set(["id": configurationID, "provider": status.provider], forKey: Self.consentKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.consentKey)
        }
    }

    func usage() async throws -> AIUsage {
        try await post("status", [String: String]())
    }

    private static var keychainItem: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Eigozuke") + ".practice",
            kSecAttrAccount as String: "server"
        ]
    }

    static func load() -> AIClient? {
        var query = keychainItem
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let stored = try? JSONDecoder().decode(Credentials.self, from: data)
        else { return nil }
        return AIClient(credentials: stored)
    }

    static func save(server: String, password: String) throws {
        var address = server.trimmingCharacters(in: .whitespacesAndNewlines)
        while address.hasSuffix("/") { address.removeLast() }
        guard let parts = URLComponents(string: address),
              parts.scheme?.lowercased() == "https", parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let url = parts.url else {
            throw AIError("サーバーのHTTPSアドレスを入力してください。")
        }
        var pass = password.trimmingCharacters(in: .whitespacesAndNewlines)
        if pass.isEmpty, let previous = load(), previous.credentials.url == url {
            pass = previous.credentials.password
        }
        guard !pass.isEmpty, pass.utf8.count <= 512 else {
            throw AIError("このサーバーの練習用パスワードを入力してください。")
        }

        // Save the URL and its password together, including when switching servers.
        let data = try JSONEncoder().encode(Credentials(url: url, password: pass, configurationID: UUID().uuidString))
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(keychainItem as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = keychainItem.merging(attributes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw AIError("接続設定をキーチェーンに保存できませんでした。")
        }
        UserDefaults.standard.removeObject(forKey: Self.consentKey)
    }

    static func clear() throws {
        let status = SecItemDelete(keychainItem as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AIError("キーチェーンから接続設定を削除できませんでした。")
        }
        UserDefaults.standard.removeObject(forKey: Self.consentKey)
    }

    func generate(topic: String, notes: String = "", level: String = "standard",
                  count: Int = 5, style: String = "daily", news: NewsArticle? = nil,
                  focus: String = "") async throws -> AIDeck {
        struct Request: Encodable {
            let topic: String
            let notes: String
            let level: String
            let count: Int
            let style: String
            let newsID: String?
            let focus: String
        }
        let body = Request(topic: news == nil ? topic : "", notes: news == nil ? notes : "",
                           level: level, count: count, style: style, newsID: news?.id,
                           focus: news == nil ? focus : "")
        let deck: AIDeck = try await post("phrases", body)
        guard deck.phrases.count == count, !deck.phrases.isEmpty,
              deck.phrases.allSatisfy({ !$0.japanese.isEmpty && !$0.english.isEmpty }) else {
            throw AIError("作成したフレーズを確認できません。もう一度お試しください。")
        }
        return deck
    }

    func grade(phrase: Phrase, answer: String, level: String = "standard") async throws -> AIGrade {
        try await post("grade", ["japanese": phrase.japanese, "english": phrase.english, "answer": answer, "level": level])
    }

    func chat(scenario: String, level: String = "standard", history: [AIMessage]) async throws -> String {
        struct Request: Encodable {
            let scenario: String
            let level: String
            let history: [AIMessage]
        }
        let body = Request(scenario: scenario, level: level, history: Array(history.suffix(12)))
        let reply: TextResponse = try await post("chat", body)
        return reply.text
    }

    func coach(scenario: String, level: String = "standard", role: String = "",
               history: [AIMessage], news: NewsArticle? = nil, review: Bool = false) async throws -> AICoaching {
        struct Request: Encodable {
            let scenario: String
            let level: String
            let role: String
            let history: [AIMessage]
            let newsID: String?
            let review: Bool
        }
        return try await post("coach", Request(scenario: news == nil ? scenario : "", level: level, role: role,
                                                history: Array(history.suffix(12)), newsID: news?.id, review: review))
    }

    func news(_ action: NewsAction) async throws -> NewsBulletin {
        try await post("news", action)
    }

    func speak(_ text: String, voice: String? = nil) async throws -> Data {
        let body = try JSONEncoder().encode(["text": text, "voice": voice ?? "coral"])
        return try await send("speech", body: body, contentType: "application/json", accept: "audio/mpeg")
    }

    func transcribe(_ audio: Data, allowEmpty: Bool = false) async throws -> String {
        let data = try await send("transcribe", body: audio, contentType: "audio/mp4")
        let result = try decode(TextResponse.self, from: data).text
        guard allowEmpty || !result.trimmed.isEmpty else {
            throw AIError("声を聞き取れませんでした。もう一度話してください。")
        }
        return result
    }

    private struct TextResponse: Decodable { let text: String }
    private struct ServerError: Decodable { let error: String }

    private func post<Body: Encodable, Result: Decodable>(_ route: String, _ body: Body) async throws -> Result {
        let data = try await send(route, body: JSONEncoder().encode(body), contentType: "application/json")
        return try decode(Result.self, from: data)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard let value = try? JSONDecoder().decode(type, from: data) else {
            throw AIError("サーバーの応答を読み取れません。接続先を確認してください。")
        }
        return value
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 90
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private func send(_ route: String, body: Data, contentType: String,
                      accept: String = "application/json") async throws -> Data {
        try Task.checkCancellation()
        let url = credentials.url.appending(path: "api/mobile").appending(path: route)
        var request = URLRequest(url: url, timeoutInterval: 75)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let pass = credentials.password.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw AIError("練習用パスワードを確認してください。")
        }
        if route != "status" && route != "news" {
            guard let provider = approvedProvider else {
                throw AIError("設定でAIの送信先を確認し、送信を許可してください。")
            }
            let target = (route == "phrases" || route == "grade") ? provider : "openai"
            let limit = (UserDefaults.standard.object(forKey: Self.limitKey) as? Int) ?? 100
            request.setValue(target, forHTTPHeaderField: "X-AI-Provider")
            request.setValue(String(limit), forHTTPHeaderField: "X-Daily-Limit")
            request.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
        }
        request.httpMethod = "POST"
        request.setValue("Bearer " + pass, forHTTPHeaderField: "Authorization")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.httpBody = body
        do {
            let (data, response) = try await Self.session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else {
                throw AIError("サーバーから応答がありません。")
            }
            guard http.statusCode == 200 else {
                if let problem = try? JSONDecoder().decode(ServerError.self, from: data) {
                    throw AIError(String(problem.error.prefix(180)))
                }
                throw AIError("接続先と練習用パスワードを確認してください（HTTP \(http.statusCode)）。")
            }
            guard http.mimeType == accept, !data.isEmpty else {
                throw AIError("AIサーバーのアドレスを確認してください。")
            }
            return data
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw AIError("応答がタイムアウトしました。時間をおいてお試しください。")
            case .notConnectedToInternet: throw AIError("インターネットに接続してください。")
            default: throw AIError("AIサーバーに接続できません。設定と通信状況を確認してください。")
            }
        }
    }
}
#endif
