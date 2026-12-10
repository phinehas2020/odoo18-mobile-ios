import Foundation

/// Where the app signs in. Staff always use the Homestead Gristmill production
/// server, so it is built in and they only enter a username and password.
/// A different server (staging, a dev machine) is an override that is stored
/// only while it differs from production, so a later change to the built-in
/// value reaches every install that never chose another server.
@MainActor
final class EnvironmentConfig: ObservableObject {
    static let productionURL = URL(string: "https://internal.homesteadgristmill.com")!
    static let productionDatabase = "homestead-gristmill"

    @Published var baseURL: URL? {
        didSet { save() }
    }
    @Published var database: String {
        didSet { save() }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Installs from before the server was built in saved whatever was typed.
        // Keep it, so anyone signed in to another server stays signed in there.
        if let urlString = defaults.string(forKey: "server_url"),
           let url = URL(string: urlString), url.host != nil {
            baseURL = url
        } else {
            baseURL = Self.productionURL
        }
        let savedDatabase = defaults.string(forKey: "server_db")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        database = savedDatabase.isEmpty ? Self.productionDatabase : savedDatabase
        save()
    }

    /// True when the app points somewhere other than the built-in production server.
    var isCustomServer: Bool {
        guard let baseURL else { return true }
        return !Self.isProduction(baseURL) || database != Self.productionDatabase
    }

    func useProductionServer() {
        baseURL = Self.productionURL
        database = Self.productionDatabase
    }

    static func isProduction(_ url: URL) -> Bool {
        let trimmedPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return url.scheme?.lowercased() == productionURL.scheme
            && url.host?.lowercased() == productionURL.host
            && (url.port == nil || url.port == 443)
            && trimmedPath.isEmpty
    }

    private func save() {
        if let baseURL, !Self.isProduction(baseURL) {
            defaults.set(baseURL.absoluteString, forKey: "server_url")
        } else {
            defaults.removeObject(forKey: "server_url")
        }
        if database != Self.productionDatabase {
            defaults.set(database, forKey: "server_db")
        } else {
            defaults.removeObject(forKey: "server_db")
        }
    }
}
