import SwiftUI

/// The one sign-in session and server connection for this process.
///
/// Notification actions and Siri run without the app's windows, sometimes before they exist.
/// They must use the same session as the screens: the server replaces the refresh token on
/// every use, so two separate copies would sign the person out.
@MainActor
enum AppServices {
    static let authStore = AuthStore()
    static let config = EnvironmentConfig()
    static let apiProvider = APIClientProvider(config: config, authStore: authStore)
    static let appState = AppState()

    /// The connection to use right now, or nil when nobody is signed in.
    static var signedInClient: APIClient? { authStore.accessToken == nil ? nil : apiProvider.client }
}

@main
struct MobileOdooApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    @StateObject private var authStore: AuthStore
    @StateObject private var appState: AppState
    @StateObject private var config: EnvironmentConfig
    @StateObject private var apiProvider: APIClientProvider
    @StateObject private var syncEngine: SyncEngine
    @StateObject private var networkMonitor = NetworkMonitor()

    init() {
        let authStore = AppServices.authStore
        let config = AppServices.config
        let provider = AppServices.apiProvider
        _appState = StateObject(wrappedValue: AppServices.appState)
        _authStore = StateObject(wrappedValue: authStore)
        _config = StateObject(wrappedValue: config)
        _apiProvider = StateObject(wrappedValue: provider)
        _syncEngine = StateObject(wrappedValue: SyncEngine())
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if ProcessInfo.processInfo.arguments.contains("--test-scanner") {
                    NavigationStack { ScannerTestView() }
                } else {
                    #if DEBUG && targetEnvironment(simulator)
                    if ProcessInfo.processInfo.environment["WORKSPACE_FIXTURES"] != nil {
                        FixtureWorkspace()
                    } else if ProcessInfo.processInfo.arguments.contains("--test-login") {
                        LoginView()
                    } else { RootView() }
                    #else
                    RootView()
                    #endif
                }
            }
                .environmentObject(authStore)
                .environmentObject(appState)
                .environmentObject(config)
                .environmentObject(apiProvider)
                .environmentObject(syncEngine)
                .environmentObject(networkMonitor)
                .onReceive(apiProvider.$client) { client in
                    syncEngine.updateClient(client)
                }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Exercise navigation without signing in, registering a device or contacting Odoo.
/// The UI test supplies a dictionary of read-only responses keyed by endpoint path.
private struct FixtureWorkspace: View {
    @StateObject private var provider: APIClientProvider
    @StateObject private var sync = SyncEngine()

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        let client = APIClient(baseURL: URL(string: "https://workspace.invalid")!, authStore: AuthStore(),
                               session: URLSession(configuration: config), errorStore: nil)
        _provider = StateObject(wrappedValue: APIClientProvider(client: client))
    }

    var body: some View {
        HomeView().environmentObject(provider).environmentObject(sync)
    }
}

private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET",
              let json = ProcessInfo.processInfo.environment["WORKSPACE_FIXTURES"],
              let responses = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)),
              let body = responses[url.path],
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
