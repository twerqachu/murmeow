import CryptoKit
import Foundation

/// Signing in to Google, without its SDK: the system's own window and PKCE. The app may only touch files it has made
/// itself (`drive.file`); nothing else in the user's Drive is visible to it.
enum GoogleAccount {
    static let scope = "https://www.googleapis.com/auth/drive.file"

    /// An OAuth client of the kind "iOS" for this bundle id, see README. Not a secret. Without it Google is not offered.
    static let clientID: String? = {
        let s = (Bundle.main.object(forInfoDictionaryKey: "GoogleClientID") as? String ?? "").trimmingCharacters(in: .whitespaces)
        return s.hasSuffix(".apps.googleusercontent.com") ? s : nil
    }()

    enum Failure: LocalizedError, Equatable {
        case signIn, access, again, full, http(Int)
        var errorDescription: String? {
            switch self {
            case .signIn: loc("Не удалось войти в Google")
            case .access: loc("Без доступа к своим файлам на Диске синхронизация не работает. Войдите ещё раз и разрешите его")
            case .again: loc("Google просит войти заново")
            case .full: loc("На Google Диске закончилось место")
            case .http(let code): loc("Google ответил ошибкой \(code)")
            }
        }
    }

    /// One attempt to sign in.
    struct Attempt {
        let client: String
        let verifier = Attempt.random(), state = Attempt.random()

        /// "123-abc.apps.googleusercontent.com" → "com.googleusercontent.apps.123-abc".
        var scheme: String { client.split(separator: ".").reversed().joined(separator: ".") }
        private var redirect: String { scheme + ":/oauth2redirect" }

        var url: URL {
            var u = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            u.append(queryItems: ["client_id": client, "redirect_uri": redirect, "response_type": "code", "scope": GoogleAccount.scope, "state": state,
                                  "code_challenge": Self.text(Data(SHA256.hash(data: Data(verifier.utf8)))), "code_challenge_method": "S256"].map { URLQueryItem(name: $0.key, value: $0.value) })
            return u
        }

        /// The one-time code from the address Google came back with.
        func code(_ back: URL) throws -> String {
            let q = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ n: String) -> String? { q.first { $0.name == n }?.value }
            // Somebody else's answer must not sign the user in to somebody else's Drive.
            guard value("state") == state else { throw Failure.signIn }
            if value("error") == "access_denied" { throw Failure.access }
            guard let c = value("code"), !c.isEmpty else { throw Failure.signIn }
            return c
        }

        /// The key that stays, for the Keychain.
        func finish(_ back: URL) async throws -> String {
            let t = try await GoogleAccount.token(["client_id": client, "code": code(back), "code_verifier": verifier, "grant_type": "authorization_code", "redirect_uri": redirect])
            // The box can be left unticked.
            guard (t.scope ?? "").split(separator: " ").contains(Substring(GoogleAccount.scope)) else { throw Failure.access }
            guard let r = t.refresh_token else { throw Failure.signIn }
            return r
        }

        private static func random() -> String { text(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })) }
        private static func text(_ d: Data) -> String {
            d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
    }

    struct Token: Decodable { var access_token: String; var expires_in: Double; var refresh_token: String?; var scope: String? }

    static func token(_ form: [String: String]) async throws -> Token {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        r.httpBody = Data(form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&").utf8)
        let s = URLSession(configuration: .ephemeral)
        defer { s.finishTasksAndInvalidate() }
        let (d, answer) = try await s.data(for: r)
        let code = (answer as? HTTPURLResponse)?.statusCode ?? 0
        // Taken back in the Google account, or expired.
        if code == 400 || code == 401 { throw form["grant_type"] == "refresh_token" ? Failure.again : Failure.signIn }
        guard code == 200, let t = try? JSONDecoder().decode(Token.self, from: d) else { throw Failure.http(code) }
        return t
    }
}

/// Hands out the short-lived key and gets a new one when it runs out.
actor GoogleKeys {
    private let client: String, refresh: String
    private var now: (key: String, until: Date)?

    init(client: String, refresh: String) { (self.client, self.refresh) = (client, refresh) }

    func key(fresh: Bool = false) async throws -> String {
        if !fresh, let now, now.until > .now { return now.key }
        let t = try await GoogleAccount.token(["client_id": client, "refresh_token": refresh, "grant_type": "refresh_token"])
        now = (t.access_token, .now.addingTimeInterval(t.expires_in - 60))
        return t.access_token
    }
}
