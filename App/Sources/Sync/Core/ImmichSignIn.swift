import AuthenticationServices
import CryptoKit
import Foundation
import SwiftUI

/// Signing in to Immich once, so that this app can make a key of its own that may do little. Written from api.immich.app.
///
/// The sign-in itself may do everything. It is never written down, and it ends as soon as the key is there.
nonisolated struct ImmichSignIn: Sendable {
    /// How the server lets people in.
    struct Ways: Equatable, Sendable {
        /// Through a page of the person's sign-in service, where passkeys work if the service has them.
        var browser: Bool
        var password: Bool
    }
    /// One visit to that page. What comes back is taken for this visit only.
    struct Visit: Sendable { let page: URL; let state: String; let verifier: String }
    struct Session: Sendable, Equatable { let token: String; let person: String }
    struct Made: Sendable, Equatable {
        let id: String
        let person: String
        /// The server did not answer when the sign-in was to end, so it goes on there.
        let isLeftOpen: Bool
    }

    enum Problem: LocalizedError, Equatable {
        case wrongPassword, noWay, strangeAnswer, refused(String)
        var errorDescription: String? {
            switch self {
            case .wrongPassword: String(localized: "The server did not accept this email and password.")
            case .noWay: String(localized: "This server offers no sign-in that works here. Make a key on the server and enter it yourself.")
            case .strangeAnswer: String(localized: "The answer does not belong to this sign-in. Try again.")
            case .refused(let why): String(localized: "The sign-in service answered: \(why)")
            }
        }
    }

    /// Where the sign-in service sends people back to: the address Immich names for apps. Those who set up a sign-in service have
    /// allowed it there already, for Immich's own app.
    static let scheme = "app.immich"
    static let back = "app.immich:///oauth-callback"

    let server: Immich

    // MARK: The server

    /// The address that answers for what was typed. Without `http` or `https` in it, the encrypted one is tried first.
    static func find(_ typed: String) async throws -> String {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix("/api") { text.removeLast(4) }
        let bare = text.contains("://") ? text.components(separatedBy: "://").dropFirst().joined(separator: "://") : text
        let tried = text.hasPrefix("https://") ? [text] : text.hasPrefix("http://") ? [text, "https://\(bare)"] : ["https://\(bare)", "http://\(bare)"]
        guard !bare.isEmpty, tried.allSatisfy({ Immich(address: $0, key: "") != nil }) else {
            throw ImmichError.refused(0, String(localized: "This is not the address of a server. It looks like https://photos.example.com."))
        }
        for address in tried where await Immich(address: address, key: "")?.answers(within: 8) == true { return address }
        try Task.checkCancellation()
        throw ImmichError.unreachable(String(localized: "No Immich answers at this address."))
    }

    func ways() async throws -> Ways {
        let features = try await server.ask("GET", "/server/features")
        return Ways(browser: features["oauth"].bool ?? false, password: features["passwordLogin"].bool ?? false)
    }

    // MARK: Signing in

    func visit() async throws -> Visit {
        let (state, verifier) = (Self.random(), Self.random())
        let challenge = Self.text(Data(SHA256.hash(data: Data(verifier.utf8))))
        let answer = try await server.ask("POST", "/oauth/authorize", ["redirectUri": .string(Self.back), "state": .string(state), "codeChallenge": .string(challenge)])
        guard let page = answer["url"].string.flatMap(URL.init(string:)), ["http", "https"].contains(page.scheme) else { throw Problem.strangeAnswer }
        return Visit(page: page, state: state, verifier: verifier)
    }

    /// `answer`: where the page went in the end.
    func finish(_ visit: Visit, _ answer: URL) async throws -> Session {
        let parts = URLComponents(url: answer, resolvingAgainstBaseURL: false), items = parts?.queryItems ?? []
        func item(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard item("state") == visit.state else { throw Problem.strangeAnswer }
        if let why = item("error") { throw Problem.refused(item("error_description") ?? why) }
        guard item("code") != nil else { throw Problem.strangeAnswer }
        // The service compares this address with the one it was asked with, letter by letter, but may itself write it as
        // `app.immich:/oauth-callback` (Authentik does). So: ours, with its answer.
        let url = "\(Self.back)?\(parts?.percentEncodedQuery ?? "")"
        return try session(await server.ask("POST", "/oauth/callback", ["url": .string(url), "state": .string(visit.state), "codeVerifier": .string(visit.verifier)]))
    }

    func logIn(email: String, password: String) async throws -> Session {
        do {
            return try session(await server.ask("POST", "/auth/login", ["email": .string(email.trimmingCharacters(in: .whitespacesAndNewlines)), "password": .string(password)]))
        } catch ImmichError.keyRejected { throw Problem.wrongPassword }
    }

    /// Shows the page in the system's own window: the app sees neither what is typed there nor a passkey. The window forgets
    /// everything afterwards, so the person chooses the account each time.
    @MainActor
    func throughBrowser(_ browser: WebAuthenticationSession) async throws -> Session {
        let visit = try await visit()
        do {
            return try await finish(visit, browser.authenticate(using: visit.page, callback: .customScheme(Self.scheme), preferredBrowserSession: .ephemeral, additionalHeaderFields: [:]))
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin { throw CancellationError() }
    }

    // MARK: The key

    /// Makes a key that has `rights` only, gives it to `keep`, removes the one this device made before, and ends the sign-in,
    /// whatever happens.
    func makeKey(_ session: Session, name: String, rights: [String], replacing old: String?, keep: @MainActor (String) async throws -> Void) async throws -> Made {
        var me = server
        me.token = session.token
        let id: String
        do {
            let made = try await me.ask("POST", "/api-keys", ["name": .string(name), "permissions": JSON(rights)])
            guard let secret = made["secret"].string, let new = made["id"].string ?? made["apiKey"]["id"].string else { throw Problem.strangeAnswer }
            id = new
            do { try await keep(secret) } catch {
                await Self.surely { [me] in try await me.ask("DELETE", "/api-keys/\(new)") }
                throw error
            }
            // (one that somebody deleted already is no trouble)
            if let old, old != new { await Self.surely { [me] in try await me.ask("DELETE", "/api-keys/\(old)") } }
        } catch {
            await Self.surely { [me] in try await me.ask("POST", "/auth/logout") }
            throw error
        }
        let isOver = await Self.surely { [me] in try await me.ask("POST", "/auth/logout") }
        return Made(id: id, person: session.person, isLeftOpen: !isOver)
    }

    /// What the key is for and when it was made, so that no two have the same name.
    static func name(_ use: String, _ time: Date = .now) -> String {
        let form = DateFormatter()
        (form.locale, form.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyy-MM-dd HH:mm:ss")
        return "\(use), \(form.string(from: time))"
    }

    /// Goes on when the person closes the window, and tries again when the server did not answer.
    @discardableResult
    private static func surely(_ work: @escaping @Sendable () async throws -> JSON) async -> Bool {
        await Task.detached {
            for _ in 0..<3 {
                do { _ = try await work(); return true } catch { if (error as? ImmichError)?.passes != true { return false } }
                try? await Task.sleep(for: .seconds(1))
            }
            return false
        }.value
    }

    private func session(_ answer: JSON) throws -> Session {
        guard let token = answer["accessToken"].string, !token.isEmpty else { throw Problem.strangeAnswer }
        let name = answer["name"].string ?? ""
        return Session(token: token, person: name.isEmpty ? answer["userEmail"].string ?? "" : name)
    }

    private static func random() -> String { text(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }
    private static func text(_ data: Data) -> String { data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
}
