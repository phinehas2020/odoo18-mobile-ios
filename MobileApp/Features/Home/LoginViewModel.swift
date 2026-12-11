import Foundation

@MainActor
final class LoginViewModel: ObservableObject {
    @Published var login: String = ""
    @Published var password: String = ""
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var pendingCompanies: [CompanyInfo] = []
    @Published var showCompanyPicker = false

    private var pendingResponse: AuthTokensResponse?
    private var username: String { login.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSubmit: Bool { !isLoading && !username.isEmpty && !password.isEmpty }

    static func signInMessage(_ error: Error) -> String {
        switch error {
        case APIError.httpStatus(401), APIError.rejected(401, _):
            return "Check your email or username and password, then try again."
        case APIError.httpStatus(403), APIError.rejected(403, _):
            return "Ask your manager to check access for this device."
        case APIError.httpStatus(429):
            return "Too many sign-in attempts. Wait a few minutes and try again."
        case let error as URLError where error.code == .notConnectedToInternet:
            return "You’re offline. Reconnect and try again."
        default:
            return "We couldn’t reach your workspace. Check your connection and try again."
        }
    }

    func submit(
        serverURL: URL?,
        database: String,
        authStore: AuthStore
    ) async {
        guard canSubmit else { return }
        guard let serverURL else {
            errorMessage = "Server URL required"
            return
        }
        if database.isEmpty {
            errorMessage = "Database required"
            return
        }
        isLoading = true
        defer { isLoading = false }
        pendingResponse = nil
        pendingCompanies = []
        showCompanyPicker = false

        let client = APIClient(baseURL: serverURL, authStore: authStore)
        let payload = LoginRequest(
            db: database,
            login: username,
            password: password,
            deviceId: DeviceStore.shared.deviceId,
            deviceName: DeviceStore.shared.deviceName,
            companyId: authStore.activeCompanyId
        )
        do {
            let body = try DateCoding.encoder.encode(payload)
            let endpoint = Endpoint(
                path: "/api/v1/auth/login",
                method: "POST",
                queryItems: [URLQueryItem(name: "db", value: database)],
                body: body
            )
            let response: AuthTokensResponse = try await client.send(endpoint, retryOnAuth: false)
            if response.companies.count > 1 {
                pendingResponse = response
                pendingCompanies = response.companies
                showCompanyPicker = true
            } else {
                authStore.setSession(
                    accessToken: response.accessToken,
                    refreshToken: response.refreshToken,
                    user: response.user,
                    companies: response.companies,
                    activeCompanyId: response.user.companyId
                )
            }
        } catch {
            errorMessage = Self.signInMessage(error)
        }
    }

    func selectCompany(
        companyId: Int,
        serverURL: URL?,
        authStore: AuthStore
    ) async {
        guard let serverURL, let pendingResponse else { return }
        isLoading = true
        defer { isLoading = false }
        if companyId == pendingResponse.user.companyId {
            authStore.setSession(
                accessToken: pendingResponse.accessToken,
                refreshToken: pendingResponse.refreshToken,
                user: pendingResponse.user,
                companies: pendingResponse.companies,
                activeCompanyId: pendingResponse.user.companyId
            )
            self.pendingResponse = nil
            pendingCompanies = []
            showCompanyPicker = false
            return
        }
        do {
            let client = APIClient(baseURL: serverURL, authStore: authStore)
            let payload = RefreshRequest(
                refreshToken: pendingResponse.refreshToken,
                deviceId: DeviceStore.shared.deviceId,
                companyId: companyId
            )
            let body = try DateCoding.encoder.encode(payload)
            let endpoint = Endpoint(path: "/api/v1/auth/refresh", method: "POST", body: body)
            let response: AuthTokensResponse = try await client.send(endpoint, retryOnAuth: false)
            authStore.setSession(
                accessToken: response.accessToken,
                refreshToken: response.refreshToken,
                user: response.user,
                companies: response.companies,
                activeCompanyId: response.user.companyId
            )
            self.pendingResponse = nil
            pendingCompanies = []
            showCompanyPicker = false
        } catch {
            errorMessage = "Check your connection and try opening this workplace again."
        }
    }
}
