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
    static func save(_ value: String, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func read(_ key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
