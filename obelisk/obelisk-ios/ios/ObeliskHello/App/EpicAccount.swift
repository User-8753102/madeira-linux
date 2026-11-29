import Foundation
import Security
import SwiftUI
import WebKit

// Compte Epic dans l'app (16 nov. 2026, ADR-0034). Même chemin que Legendary : connexion sur la vraie page Epic
// (le mot de passe et la double authentification ne passent jamais par l'app), code d'autorisation échangé contre un
// jeton de rafraîchissement rangé dans le Trousseau, puis un code d'échange neuf à chaque lancement du jeu.
// Aucun jeton ni code n'est écrit dans un journal. EAC et le jeu ne sont pas touchés.
@MainActor
final class EpicAccount: ObservableObject {
    static let shared = EpicAccount()

    // Client « launcher » public d'Epic, celui de Legendary et de Heroic.
    private static let clientId = "34a02cf8f4414e29b15921876da36f9a"
    private static let clientSecret = "daafbccc737745039dffe53d94fc76cf"
    private static let oauthHost = "https://account-public-service-prod03.ol.epicgames.com"
    private static let catalogHost = "https://catalog-public-service-prod06.ol.epicgames.com"
    static let loginURL: URL = {
        let redirect = "https://www.epicgames.com/id/api/redirect?clientId=\(clientId)&responseType=code"
        let q = redirect.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? redirect
        return URL(string: "https://www.epicgames.com/id/login?redirectUrl=\(q)")!
    }()

    // Rocket League sur Epic (reçu d'installation d'Obelisk).
    static let appName = "Sugar"
    static let namespace = "9773aa1aa54f4f7b80e44bef04986cea"
    static let catalogItemId = "530145df28a24424923f5828cc9031a1"

    @Published private(set) var displayName: String?
    @Published private(set) var accountId: String?
    @Published private(set) var busy = false
    @Published var lastError: String?
    @Published private(set) var banner: UIImage?
    @Published private(set) var cover: UIImage?

    var loggedIn: Bool { accountId != nil && Keychain.read("epic.refresh") != nil }

    private init() {
        displayName = Keychain.read("epic.name")
        accountId = Keychain.read("epic.account")
        loadCachedImages()
    }

    // ---- connexion ----

    func finishLogin(authorizationCode: String) async {
        busy = true
        defer { busy = false }
        do {
            let j = try await token(["grant_type": "authorization_code", "code": authorizationCode, "token_type": "eg1"])
            try store(j)
            lastError = nil
            await refreshImages(accessToken: j["access_token"] as? String)
        } catch {
            lastError = "Connexion Epic refusée : \(error.localizedDescription)"
        }
    }

    func logout() {
        Keychain.delete("epic.refresh")
        Keychain.delete("epic.name")
        Keychain.delete("epic.account")
        displayName = nil
        accountId = nil
    }

    // Code d'échange neuf, à donner au jeu tout de suite (il expire en quelques minutes).
    func freshExchangeCode() async throws -> String {
        let access = try await freshAccessToken()
        var r = URLRequest(url: URL(string: "\(Self.oauthHost)/account/api/oauth/exchange")!)
        r.setValue("bearer \(access)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let e = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = e["code"] as? String, code.range(of: "^[A-Za-z0-9_-]{8,512}$", options: .regularExpression) != nil
        else { throw EpicError.badReply }
        if banner == nil { await refreshImages(accessToken: access) }
        return code
    }

    func rocketLeagueDownloadSources() async throws -> (mirrors: [EpicGameDownload.Mirror], hash: String) {
        struct Assets: Decodable {
            struct Element: Decodable {
                struct Manifest: Decodable {
                    struct Parameter: Decodable {
                        let name: String
                        let value: String
                    }

                    let uri: URL
                    let queryParams: [Parameter]?
                }

                let hash: String
                let manifests: [Manifest]
            }

            let elements: [Element]
        }

        let access = try await freshAccessToken()
        let host = "https://launcher-public-service-prod06.ol.epicgames.com"
        let path = "/launcher/api/public/assets/v2/platform/Windows/namespace/\(Self.namespace)"
            + "/catalogItem/\(Self.catalogItemId)/app/\(Self.appName)/label/Live"
        var request = URLRequest(url: URL(string: host + path)!)
        request.setValue("bearer \(access)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw EpicError.badReply }
        guard status == 200 else { throw EpicDownloadError.server(status) }
        let assets = try JSONDecoder().decode(Assets.self, from: data)
        guard assets.elements.count == 1, let element = assets.elements.first,
              element.hash.range(of: "^[0-9a-fA-F]{40}$", options: .regularExpression) != nil
        else { throw EpicError.badReply }
        let mirrors = element.manifests.compactMap { entry -> EpicGameDownload.Mirror? in
            guard var url = URLComponents(url: entry.uri, resolvingAgainstBaseURL: false),
                  url.scheme == "https", url.host != nil else { return nil }
            if let parameters = entry.queryParams, !parameters.isEmpty {
                url.queryItems = (url.queryItems ?? []) + parameters.map { URLQueryItem(name: $0.name, value: $0.value) }
            }
            guard let manifest = url.url else { return nil }
            url.query = nil
            guard let base = url.url?.deletingLastPathComponent() else { return nil }
            return EpicGameDownload.Mirror(manifest: manifest, base: base)
        }
        guard !mirrors.isEmpty else { throw EpicError.badReply }
        return (mirrors, element.hash.lowercased())
    }

    private func freshAccessToken() async throws -> String {
        guard let refresh = Keychain.read("epic.refresh") else { throw EpicError.notLoggedIn }
        let j = try await token(["grant_type": "refresh_token", "refresh_token": refresh, "token_type": "eg1"])
        try store(j)
        guard let access = j["access_token"] as? String else { throw EpicError.badReply }
        return access
    }

    // Arguments du jeu, un par ligne, au format de tools/ios/send-epic-code.py, écrits en 0600 exclusif à
    // l'endroit où RocketLeague.prepare() les attend. Le code ne passe par aucun journal.
    func stageLaunchArguments(locale: String = "fr") async throws {
        let code = try await freshExchangeCode()
        guard let name = displayName, let account = accountId else { throw EpicError.notLoggedIn }
        let args = [
            "-AUTH_LOGIN=unused", "-AUTH_PASSWORD=\(code)", "-AUTH_TYPE=exchangecode",
            "-epicapp=\(Self.appName)", "-epicenv=Prod", "-EpicPortal",
            "-epicusername=\(name)", "-epicuserid=\(account)", "-epiclocale=\(locale)",
            "-epicsandboxid=\(Self.namespace)",
        ]
        guard !args.contains(where: { $0.contains("\n") || $0.contains("\r") || $0.contains("\0") }) else { throw EpicError.badReply }
        var data = Data((args.joined(separator: "\n") + "\n").utf8)
        defer { data.resetBytes(in: 0..<data.count) }
        let url = RocketLeague.incoming
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw EpicError.file }
        let n = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        fsync(fd)
        close(fd)
        guard n == data.count else { try? FileManager.default.removeItem(at: url); throw EpicError.file }
    }

    // ---- images du jeu (servies par Epic, gardées en cache local) ----

    private static var imageDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("epic-images")
    }

    private func loadCachedImages() {
        banner = UIImage(contentsOfFile: Self.imageDir.appendingPathComponent("DieselGameBox.jpg").path)
        cover = UIImage(contentsOfFile: Self.imageDir.appendingPathComponent("DieselGameBoxTall.jpg").path)
    }

    func refreshImages(accessToken: String?) async {
        guard let accessToken else { return }
        var c = URLComponents(string: "\(Self.catalogHost)/catalog/api/shared/namespace/\(Self.namespace)/bulk/items")!
        c.queryItems = [URLQueryItem(name: "id", value: Self.catalogItemId), URLQueryItem(name: "includeDLCDetails", value: "false"),
                        URLQueryItem(name: "includeMainGameDetails", value: "false"), URLQueryItem(name: "country", value: "FR"),
                        URLQueryItem(name: "locale", value: "fr")]
        var r = URLRequest(url: c.url!)
        r.setValue("bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await URLSession.shared.data(for: r),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let item = j[Self.catalogItemId] as? [String: Any],
              let images = item["keyImages"] as? [[String: Any]] else { return }
        try? FileManager.default.createDirectory(at: Self.imageDir, withIntermediateDirectories: true)
        for wanted in ["DieselGameBox", "DieselGameBoxTall"] {
            guard let entry = images.first(where: { $0["type"] as? String == wanted }),
                  let s = entry["url"] as? String, let u = URL(string: s), u.scheme == "https",
                  let (img, _) = try? await URLSession.shared.data(from: u), UIImage(data: img) != nil else { continue }
            try? img.write(to: Self.imageDir.appendingPathComponent("\(wanted).jpg"), options: .atomic)
        }
        loadCachedImages()
    }

    // ---- OAuth ----

    private func token(_ params: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "\(Self.oauthHost)/account/api/oauth/token")!)
        r.httpMethod = "POST"
        let basic = Data("\(Self.clientId):\(Self.clientSecret)".utf8).base64EncodedString()
        r.setValue("basic \(basic)", forHTTPHeaderField: "Authorization")
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        r.httpBody = params.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw EpicError.badReply }
        if let err = j["errorCode"] as? String {
            if err.hasSuffix("invalid_grant") { logout() }
            throw EpicError.server(err)
        }
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw EpicError.badReply }
        return j
    }

    private func store(_ j: [String: Any]) throws {
        guard let refresh = j["refresh_token"] as? String, let account = j["account_id"] as? String else { throw EpicError.badReply }
        Keychain.write("epic.refresh", refresh)
        Keychain.write("epic.account", account)
        if let name = j["displayName"] as? String { Keychain.write("epic.name", name); displayName = name }
        accountId = account
    }
}

enum EpicError: LocalizedError {
    case notLoggedIn, badReply, file, server(String)
    var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "pas de compte Epic connecté"
        case .badReply: return "réponse Epic inattendue"
        case .file: return "fichier d’arguments refusé"
        case .server(let e): return e
        }
    }
}

// Trousseau iOS : éléments génériques de l'app, accessibles après le premier déverrouillage, jamais synchronisés.
enum Keychain {
    private static let service = "com.obelisk.hello.epic"
    static func write(_ key: String, _ value: String) {
        delete(key)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(q as CFDictionary, nil)
    }
    static func read(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(_ key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
    }
}

// Page de connexion Epic. Après la connexion, Epic affiche en JSON la page /id/api/redirect qui contient
// « authorizationCode » : on le lit dans la page, puis la feuille se ferme.
struct EpicLoginView: UIViewRepresentable {
    let onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: EpicAccount.loginURL))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onCode: (String) -> Void
        private var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !done, let url = webView.url, url.host == "www.epicgames.com", url.path.hasPrefix("/id/api/redirect") else { return }
            webView.evaluateJavaScript("document.body.innerText") { [weak self] result, _ in
                guard let self, !self.done, let text = result as? String, let data = text.data(using: .utf8),
                      let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let code = j["authorizationCode"] as? String, !code.isEmpty else { return }
                self.done = true
                self.onCode(code)
            }
        }
    }
}
