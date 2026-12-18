import Foundation
import LocalAuthentication
import Security
import OrbitCueCore

/// Separate the network and Keychain boundary so the same save path can be
/// exercised in a disposable workspace without touching account data.
struct DeploymentClient: Sendable {
    typealias Service = IntegrationService
    var read: @Sendable (Service, UUID, Bool) throws -> String? = {
        try ServiceCredentials.read($0, $1, interactive: $2)
    }
    var write: @Sendable (String?, Service, UUID) throws -> Void = {
        try ServiceCredentials.set($0, $1, $2)
    }
    var fetch: @Sendable (Service, DeveloperProject, String?) async throws -> [Deployment] = {
        try await DeploymentFeed.fetch($0, project: $1, credential: $2)
    }
}

/// Tokens are scoped to a saved project and a single provider. The project
/// settings file never holds the value. Don't trigger authentication UI on a
/// background refresh, especially after an ad hoc source rebuild.
enum ServiceCredentials {
    private static func key(_ provider: IntegrationService, _ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dev.orbitcue.mac.deployments",
         kSecAttrAccount as String: provider.rawValue + "-" + id.uuidString,
         kSecAttrSynchronizable as String: false]
    }

    static func read(_ provider: IntegrationService, _ id: UUID, interactive: Bool = false) throws -> String? {
        var query = key(provider, id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext()
        context.interactionNotAllowed = !interactive
        query[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data, let value = String(data: bytes, encoding: .utf8)
        else { throw DeveloperError.noCredentials }
        return value
    }

    static func set(_ value: String?, _ provider: IntegrationService, _ id: UUID) throws {
        var query = key(provider, id)
        guard let value, !value.isEmpty else {
            let code = SecItemDelete(query as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { throw DeveloperError.noAccess }
            return
        }
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        let result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if result == errSecSuccess { return }
        guard result == errSecItemNotFound else { throw DeveloperError.noAccess }
        query.merge(attributes) { _, rhs in rhs }
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecAttrLabel as String] = "OrbitCue · " + provider.rawValue
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw DeveloperError.noAccess }
    }
}
