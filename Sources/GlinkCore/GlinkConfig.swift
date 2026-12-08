import Foundation

/// Configuration for `GlinkClient` and `GlinkStore`.
public struct GlinkConfiguration: Sendable {
    /// Host app BFF base URL (e.g., `https://releaseflow.net/api/glink/kitze/supermac`).
    public let baseURL: URL

    /// Async provider supplying host-specific non-cookie credentials (e.g., ReleaseFlow license headers or Sizzy token).
    public let authHeadersProvider: (@Sendable () async -> [String: String])?

    /// Persistence layer for self-service desktop OTP session tokens (`glk_desk_...`).
    public let tokenStore: any GlinkTokenStorage

    /// Optional custom URL scheme (e.g. `"supermac"`) for RFC 8252 system-browser OAuth return deep link.
    public let deepLinkScheme: String?

    /// Human-readable device name sent during desktop OTP authentication.
    public let deviceName: String

    /// Optional custom external URL opener (defaults to `NSWorkspace.shared.open` on macOS / `UIApplication.shared.open` on iOS in `GlinkStore`).
    public let openExternalURL: (@Sendable (URL) async -> Void)?

    /// Optional URLSession whose `protocolClasses` are used by tests (production uses ephemeral cookie-free sessions).
    public let urlSession: URLSession?

    public init(
        baseURL: URL,
        authHeadersProvider: (@Sendable () async -> [String: String])? = nil,
        tokenStore: any GlinkTokenStorage = GlinkKeychainTokenStore(service: "so.glink.kit"),
        deepLinkScheme: String? = nil,
        deviceName: String = GlinkConfiguration.defaultDeviceName(),
        openExternalURL: (@Sendable (URL) async -> Void)? = nil,
        urlSession: URLSession? = nil
    ) {
        self.baseURL = Self.stripTrailingSlash(from: baseURL)
        self.authHeadersProvider = authHeadersProvider
        self.tokenStore = tokenStore
        self.deepLinkScheme = deepLinkScheme?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDevice = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.deviceName = trimmedDevice.isEmpty ? Self.defaultDeviceName() : trimmedDevice
        self.openExternalURL = openExternalURL
        self.urlSession = urlSession
    }

    /// Convenience factory for ReleaseFlow-backed native apps (Supermac, Sotto, Passlock, Invi, DMX, etc.).
    ///
    /// Configures `baseURL` to `https://releaseflow.net/api/glink/{username}/{slug}` and injects
    /// `X-ReleaseFlow-License-Key` and `X-ReleaseFlow-Activation-Id` headers on BFF requests.
    public static func releaseFlow(
        username: String,
        slug: String,
        baseOrigin: URL = URL(string: "https://releaseflow.net")!,
        licenseKeyProvider: @escaping @Sendable () async -> String?,
        activationIDProvider: @escaping @Sendable () async -> String?,
        tokenStore: (any GlinkTokenStorage)? = nil,
        deepLinkScheme: String? = nil,
        deviceName: String = GlinkConfiguration.defaultDeviceName(),
        openExternalURL: (@Sendable (URL) async -> Void)? = nil,
        urlSession: URLSession? = nil
    ) -> GlinkConfiguration {
        let safeUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)

        let endpointURL = baseOrigin
            .appending(path: "api", directoryHint: .isDirectory)
            .appending(path: "glink", directoryHint: .isDirectory)
            .appending(path: safeUsername, directoryHint: .isDirectory)
            .appending(path: safeSlug, directoryHint: .notDirectory)

        let resolvedTokenStore = tokenStore ?? GlinkKeychainTokenStore(
            service: "net.releaseflow.glink.\(safeUsername).\(safeSlug)"
        )

        return GlinkConfiguration(
            baseURL: endpointURL,
            authHeadersProvider: {
                var headers: [String: String] = [:]
                if let licenseKey = await licenseKeyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !licenseKey.isEmpty {
                    headers["X-ReleaseFlow-License-Key"] = licenseKey
                }
                if let activationID = await activationIDProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !activationID.isEmpty {
                    headers["X-ReleaseFlow-Activation-Id"] = activationID
                }
                return headers
            },
            tokenStore: resolvedTokenStore,
            deepLinkScheme: deepLinkScheme,
            deviceName: deviceName,
            openExternalURL: openExternalURL,
            urlSession: urlSession
        )
    }

    public static func defaultDeviceName() -> String {
        #if os(macOS)
        if let localized = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !localized.isEmpty {
            return localized
        }
        return ProcessInfo.processInfo.hostName
        #else
        let host = ProcessInfo.processInfo.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.isEmpty ? "Apple Device" : host
        #endif
    }

    private static func stripTrailingSlash(from url: URL) -> URL {
        let raw = url.absoluteString
        guard raw.count > 1, raw.hasSuffix("/") else { return url }
        var trimmed = raw
        while trimmed.count > 1, trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return URL(string: trimmed) ?? url
    }
}
