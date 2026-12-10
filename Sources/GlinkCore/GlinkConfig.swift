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

    /// Optional release channel slug (`^[A-Za-z0-9._-]{1,64}$`) forwarded as `?channel=...` when fetching changelogs.
    public let channelSlug: String?

    /// Optional release app slug (`^[A-Za-z0-9._-]{1,64}$`) forwarded as `?app=...` when fetching changelogs.
    public let appSlug: String?

    /// Optional async provider collecting diagnostics off the main thread when the user opts in on report submission.
    /// `GlinkStore` automatically redacts common PII/secrets (home directories, email addresses, and common token prefixes)
    /// and caps output at 32 KB before previewing or attaching diagnostics to a report.
    public let diagnosticsProvider: (@Sendable () async -> String?)?

    /// Optional custom external URL opener (defaults to `NSWorkspace.shared.open` on macOS / `UIApplication.shared.open` on iOS in `GlinkStore`).
    public let openExternalURL: (@Sendable (URL) async -> Void)?

    /// Optional URLSession whose `protocolClasses` are used by tests (production uses ephemeral cookie-free sessions).
    public let urlSession: URLSession?

    public init(
        baseURL: URL,
        authHeadersProvider: (@Sendable () async -> [String: String])? = nil,
        tokenStore: any GlinkTokenStorage = GlinkKeychainTokenStore(service: GlinkConfiguration.defaultKeychainService()),
        deepLinkScheme: String? = nil,
        deviceName: String = GlinkConfiguration.defaultDeviceName(),
        channelSlug: String? = nil,
        appSlug: String? = nil,
        diagnosticsProvider: (@Sendable () async -> String?)? = nil,
        openExternalURL: (@Sendable (URL) async -> Void)? = nil,
        urlSession: URLSession? = nil
    ) throws {
        let validatedBaseURL = try GlinkValidator.validateBaseURL(baseURL)
        self.baseURL = Self.stripTrailingSlash(from: validatedBaseURL)
        self.authHeadersProvider = authHeadersProvider
        self.tokenStore = tokenStore
        self.deepLinkScheme = deepLinkScheme?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDevice = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.deviceName = trimmedDevice.isEmpty ? Self.defaultDeviceName() : trimmedDevice
        self.channelSlug = try channelSlug.map { try GlinkValidator.validateScopeSlug($0, label: "channelSlug") }
        self.appSlug = try appSlug.map { try GlinkValidator.validateScopeSlug($0, label: "appSlug") }
        self.diagnosticsProvider = diagnosticsProvider
        self.openExternalURL = openExternalURL
        self.urlSession = urlSession
    }

    /// Convenience factory for ReleaseFlow-backed native apps (Supermac, Sotto, Passlock, Invi, DMX, etc.).
    ///
    /// Configures `baseURL` to `https://releaseflow.net/api/glink/{username}/{slug}` and injects
    /// `X-ReleaseFlow-License-Key` and `X-ReleaseFlow-Activation-Id` headers on BFF requests.
    /// Validates `username` and `slug` against `^[A-Za-z0-9_-]{1,64}$` to prevent path traversal,
    /// and validates optional `channelSlug` and `appSlug` against `^[A-Za-z0-9._-]{1,64}$`.
    public static func releaseFlow(
        username: String,
        slug: String,
        baseOrigin: URL = URL(string: "https://releaseflow.net")!,
        channelSlug: String? = nil,
        appSlug: String? = nil,
        licenseKeyProvider: @escaping @Sendable () async -> String? = { nil },
        activationIDProvider: @escaping @Sendable () async -> String? = { nil },
        tokenStore: (any GlinkTokenStorage)? = nil,
        deepLinkScheme: String? = nil,
        deviceName: String = GlinkConfiguration.defaultDeviceName(),
        diagnosticsProvider: (@Sendable () async -> String?)? = nil,
        openExternalURL: (@Sendable (URL) async -> Void)? = nil,
        urlSession: URLSession? = nil
    ) throws -> GlinkConfiguration {
        let safeUsername = try GlinkValidator.validatePathSegment(username, label: "username")
        let safeSlug = try GlinkValidator.validatePathSegment(slug, label: "slug")
        let validatedOrigin = try GlinkValidator.validateBaseURL(baseOrigin)

        guard var components = URLComponents(url: validatedOrigin, resolvingAgainstBaseURL: false) else {
            throw GlinkAPIError(status: 400, code: "INVALID_BASE_URL", message: "Invalid base origin URL.")
        }
        let originPath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = "\(originPath)/api/glink/\(safeUsername)/\(safeSlug)"
        guard let endpointURL = components.url else {
            throw GlinkAPIError(status: 400, code: "INVALID_BASE_URL", message: "Failed to construct ReleaseFlow endpoint URL.")
        }

        let resolvedTokenStore = tokenStore ?? GlinkKeychainTokenStore(
            service: "net.releaseflow.glink.\(safeUsername).\(safeSlug)"
        )

        return try GlinkConfiguration(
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
            channelSlug: channelSlug,
            appSlug: appSlug,
            diagnosticsProvider: diagnosticsProvider,
            openExternalURL: openExternalURL,
            urlSession: urlSession
        )
    }

    public static func defaultKeychainService() -> String {
        "\(Bundle.main.bundleIdentifier ?? "so.glink.kit").glink"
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
