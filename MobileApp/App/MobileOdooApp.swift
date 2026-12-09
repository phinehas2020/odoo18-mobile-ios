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
                } else { RootView() }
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
