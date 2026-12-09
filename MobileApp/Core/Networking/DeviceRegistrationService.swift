import Foundation

final class DeviceRegistrationService {
    /// "1.0 (16)". The server reads the build number to know which features this phone has,
    /// for example whether it can open a chat notification.
    static var appVersion: String? { appVersion(info: Bundle.main.infoDictionary ?? [:]) }

    static func appVersion(info: [String: Any]) -> String? {
        guard let version = info["CFBundleShortVersionString"] as? String else { return nil }
        guard let build = info["CFBundleVersion"] as? String, !build.isEmpty else { return version }
        return "\(version) (\(build))"
    }

    func register(apiClient: APIClient) async {
        let token = UserDefaults.standard.string(forKey: "apns_token")
        let payload = DeviceRegisterPayload(
            deviceId: DeviceStore.shared.deviceId,
            deviceName: DeviceStore.shared.deviceName,
            platform: "ios",
            model: DeviceStore.shared.deviceName,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            appVersion: Self.appVersion,
            pushToken: token
        )
        do {
            let body = try DateCoding.encoder.encode(payload)
            let endpoint = Endpoint(path: "/api/v1/device/register", method: "POST", body: body)
            try await apiClient.sendNoResponse(endpoint)
        } catch {
            // ignore
        }
    }

    func heartbeat(apiClient: APIClient) async {
        let token = UserDefaults.standard.string(forKey: "apns_token")
        let payload = DeviceHeartbeatPayload(
            deviceId: DeviceStore.shared.deviceId,
            appVersion: Self.appVersion,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            pushToken: token
        )
        do {
            let body = try DateCoding.encoder.encode(payload)
            let endpoint = Endpoint(path: "/api/v1/device/heartbeat", method: "POST", body: body)
            try await apiClient.sendNoResponse(endpoint)
        } catch {
            // ignore
        }
    }
}

struct DeviceRegisterPayload: Codable {
    let deviceId: String
    let deviceName: String
    let platform: String
    let model: String
    let osVersion: String
    let appVersion: String?
    let pushToken: String?

    enum CodingKeys: String, CodingKey {
        case deviceId = "device_id"
        case deviceName = "device_name"
        case platform, model
        case osVersion = "os_version"
        case appVersion = "app_version"
        case pushToken = "push_token"
    }
}

struct DeviceHeartbeatPayload: Codable {
    let deviceId: String
    let appVersion: String?
    let osVersion: String
    let pushToken: String?

    enum CodingKeys: String, CodingKey {
        case deviceId = "device_id"
        case appVersion = "app_version"
        case osVersion = "os_version"
        case pushToken = "push_token"
    }
}
