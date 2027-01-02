import Foundation

/// Minimal Hugging Face Hub client: list repo files and download them.
struct HuggingFaceClient {
    struct RepoFile: Decodable, Hashable, Identifiable {
        struct LFS: Decodable, Hashable {
            var size: Int64
            /// SHA-256 of the file contents.
            var oid: String?
        }
        var type: String
        var path: String
        var size: Int64?
        var lfs: LFS?

        var id: String { path }
        var isFile: Bool { type == "file" }
        var bytes: Int64 { lfs?.size ?? size ?? 0 }
        var name: String { (path as NSString).lastPathComponent }
    }

    enum HFError: LocalizedError {
        case badRepo, http(Int), notFound
        var errorDescription: String? {
            switch self {
            case .badRepo: loc("Неверное имя репозитория. Формат: автор/модель")
            case .http(401), .http(403): loc("Нет доступа. Добавьте токен Hugging Face в настройках")
            case .http(let code): loc("Hugging Face ответил ошибкой \(code)")
            case .notFound: loc("В репозитории не найдено подходящих файлов")
            }
        }
    }

    var token: String? = Keychain.read("hf_token")
    var endpoint = URL(string: "https://huggingface.co")!

    /// Recursively lists files (optionally inside `path`).
    func listFiles(repo: String, path: String? = nil, revision: String = "main") async throws -> [RepoFile] {
        guard repo.split(separator: "/").count == 2 else { throw HFError.badRepo }
        var url = endpoint.appending(path: "api/models/\(repo)/tree/\(revision)")
        if let path, !path.isEmpty { url = url.appending(path: path) }
        url.append(queryItems: [URLQueryItem(name: "recursive", value: "true")])
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        authorize(&request)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            // Overload and server errors go through the downloader's retry.
            if http.statusCode == 429 || http.statusCode >= 500 {
                throw ChunkedDownloader.Failure.http(http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
            }
            throw HFError.http(http.statusCode)
        }
        return try JSONDecoder().decode([RepoFile].self, from: data).filter(\.isFile)
    }

    func downloadURL(repo: String, path: String, revision: String = "main") -> URL {
        endpoint.appending(path: "\(repo)/resolve/\(revision)/\(path)")
    }

    func authorize(_ request: inout URLRequest) {
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }
}

/// Tiny Keychain helper for secrets like the Hugging Face token.
enum Keychain {
    struct NotSaved: LocalizedError { var errorDescription: String? { loc("Не удалось сохранить ключ в Связке ключей. Попробуйте ещё раз") } }

    private static let service = "app.murmeow.voice"
    private static func query(_ key: String, _ more: [String: Any] = [:]) -> CFDictionary {
        ([kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key] as [String: Any]).merging(more) { $1 } as CFDictionary
    }
    private static let ours: [String: Any] = [kSecAttrService as String: service]
    /// Syncing goes on while the phone is locked, but the secrets do not move to another device with a backup.
    private static var kept: [String: Any] {
        #if os(iOS)
        ours.merging([kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        #else
        // The Keychain of a Mac app without a team knows no such classes.
        ours
        #endif
    }

    /// An empty value takes the secret away. When this fails, what was there before still is.
    static func save(_ value: String, for key: String) throws {
        guard !value.isEmpty else {
            // The second one is what earlier versions saved, without a service.
            for q in [query(key, ours), query(key)] {
                let s = SecItemDelete(q)
                guard s == errSecSuccess || s == errSecItemNotFound else { throw NotSaved() }
            }
            return
        }
        let new = kept.merging([kSecValueData as String: Data(value.utf8)]) { $1 }
        var s = SecItemUpdate(query(key, ours), new as CFDictionary)
        if s == errSecItemNotFound { s = SecItemUpdate(query(key), new as CFDictionary) }
        if s == errSecItemNotFound { s = SecItemAdd(query(key, new), nil) }
        guard s == errSecSuccess else { throw NotSaved() }
    }

    static func read(_ key: String) -> String? {
        let one: [String: Any] = [kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        if SecItemCopyMatching(query(key, ours.merging(one) { $1 }), &out) != errSecSuccess {
            guard SecItemCopyMatching(query(key, one), &out) == errSecSuccess else { return nil }
            #if os(iOS)
            // Saved by an earlier version. If it cannot be moved now, it is at the next launch.
            SecItemUpdate(query(key), kept as CFDictionary)
            #endif
        }
        return (out as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }
}
