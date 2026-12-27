import Foundation

// MARK: - Upload & URL Validation Constants

public enum GlinkUploadConstraints {
    public static let maxIntakeImageBytes = 10 * 1024 * 1024
    public static let maxIntakeVideoBytes = 25 * 1024 * 1024
    public static let maxIntakeBytes = maxIntakeImageBytes
    public static let maxRawImageInputBytes = 50 * 1024 * 1024
    public static let maxRawVideoInputBytes = 250 * 1024 * 1024

    public static func maxIntakeBytes(for mimeType: String) -> Int {
        isVideoMIME(mimeType) ? maxIntakeVideoBytes : maxIntakeImageBytes
    }

    package static func validateIntake(mimeType: String, byteCount: Int) throws -> String {
        let limit = maxIntakeBytes(for: mimeType)
        guard byteCount > 0, byteCount <= limit else {
            throw GlinkAPIError(status: 413, message: "Choose a nonempty file up to \(limit / 1024 / 1024) MiB.")
        }
        let type = try validate(mimeType: mimeType, byteCount: byteCount)
        guard type != "video/quicktime" else {
            throw GlinkAPIError(status: 415, message: "Choose an MP4 or WebM video.")
        }
        return type
    }

    public static let allowedImageMIMETypes: Set<String> = [
        "image/png",
        "image/jpeg",
        "image/gif",
        "image/webp",
        "image/avif",
    ]

    public static let allowedVideoMIMETypes: Set<String> = [
        "video/mp4",
        "video/webm",
        "video/quicktime",
    ]

    public static let allowedMIMETypes: Set<String> = allowedImageMIMETypes.union(allowedVideoMIMETypes)

    public static let maxImageBytes: Int = 10 * 1024 * 1024 // 10 MiB
    public static let maxVideoBytes: Int = 100 * 1024 * 1024 // 100 MiB

    public static func isImageMIME(_ mimeType: String) -> Bool {
        allowedImageMIMETypes.contains(mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func isVideoMIME(_ mimeType: String) -> Bool {
        allowedVideoMIMETypes.contains(mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func validate(mimeType: String, byteCount: Int) throws -> String {
        let normalized = mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isImage = allowedImageMIMETypes.contains(normalized)
        let isVideo = allowedVideoMIMETypes.contains(normalized)

        guard isImage || isVideo else {
            throw GlinkAPIError(
                status: 400,
                code: "INVALID_FILE_TYPE",
                message: "Unsupported file type \"\(mimeType)\". Allowed: PNG, JPEG, GIF, WebP, AVIF, MP4, WebM, MOV."
            )
        }

        guard byteCount > 0 else {
            throw GlinkAPIError(
                status: 400,
                code: "EMPTY_FILE",
                message: "File is empty."
            )
        }

        if isImage && byteCount > maxImageBytes {
            let mb = String(format: "%.1f", Double(byteCount) / (1024.0 * 1024.0))
            throw GlinkAPIError(
                status: 400,
                code: "FILE_TOO_LARGE",
                message: "Image exceeds 10 MiB limit (\(mb) MiB)."
            )
        }

        if isVideo && byteCount > maxVideoBytes {
            let mb = String(format: "%.1f", Double(byteCount) / (1024.0 * 1024.0))
            throw GlinkAPIError(
                status: 400,
                code: "FILE_TOO_LARGE",
                message: "Video exceeds 100 MiB limit (\(mb) MiB)."
            )
        }

        return normalized
    }
}

public enum GlinkValidator {
    /// Validates `requestID` against `^[A-Za-z0-9_-]{1,128}$` before URL path construction.
    public static func validateRequestID(_ requestID: String) throws -> String {
        guard !requestID.isEmpty, requestID.count <= 128 else {
            throw GlinkAPIError(
                status: 400,
                code: "INVALID_REQUEST_ID",
                message: "Invalid request identifier."
            )
        }
        for scalar in requestID.unicodeScalars {
            let valid = (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)      // A-Z
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)      // a-z
                || scalar.value == 0x2D                                // -
                || scalar.value == 0x5F                                // _
            if !valid {
                throw GlinkAPIError(
                    status: 400,
                    code: "INVALID_REQUEST_ID",
                    message: "Invalid request identifier."
                )
            }
        }
        return requestID
    }

    /// Validates a ReleaseFlow `username` or `slug` path segment against `^[A-Za-z0-9_-]{1,64}$`.
    public static func validatePathSegment(_ segment: String, label: String = "path segment") throws -> String {
        let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else {
            throw GlinkAPIError(
                status: 400,
                code: "INVALID_PATH_SEGMENT",
                message: "Invalid \(label): must match ^[A-Za-z0-9_-]{1,64}$."
            )
        }
        for scalar in trimmed.unicodeScalars {
            let valid = (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)      // A-Z
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)      // a-z
                || scalar.value == 0x2D                                // -
                || scalar.value == 0x5F                                // _
            if !valid {
                throw GlinkAPIError(
                    status: 400,
                    code: "INVALID_PATH_SEGMENT",
                    message: "Invalid \(label): must match ^[A-Za-z0-9_-]{1,64}$."
                )
            }
        }
        return trimmed
    }

    /// Validates a release channel or app scope slug against `^[A-Za-z0-9._-]{1,64}$` (excluding `.` and `..`).
    public static func validateScopeSlug(_ slug: String, label: String = "slug") throws -> String {
        let trimmed = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64, trimmed != ".", trimmed != ".." else {
            throw GlinkAPIError(
                status: 400,
                code: "INVALID_SCOPE_SLUG",
                message: "Invalid \(label): must match ^[A-Za-z0-9._-]{1,64}$."
            )
        }
        for scalar in trimmed.unicodeScalars {
            let valid = (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)      // A-Z
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)      // a-z
                || scalar.value == 0x2E                                // .
                || scalar.value == 0x2D                                // -
                || scalar.value == 0x5F                                // _
            if !valid {
                throw GlinkAPIError(
                    status: 400,
                    code: "INVALID_SCOPE_SLUG",
                    message: "Invalid \(label): must match ^[A-Za-z0-9._-]{1,64}$."
                )
            }
        }
        return trimmed
    }

    /// Validates a BFF `baseURL`: enforces HTTPS (or loopback HTTP), forbids embedded credentials,
    /// and rejects query strings or fragments.
    public static func validateBaseURL(_ url: URL) throws -> URL {
        let validated = try validateSafeRemoteURL(url.absoluteString, errorCode: "INVALID_BASE_URL")
        guard let components = URLComponents(url: validated, resolvingAgainstBaseURL: false),
              components.query == nil,
              components.fragment == nil else {
            throw GlinkAPIError(
                status: 400,
                code: "INVALID_BASE_URL",
                message: "Base URL must not contain a query or fragment."
            )
        }
        return validated
    }

    /// Ensures a remote URL uses `https://` (or loopback `http://localhost` / `127.0.0.1` / `::1`) without embedded credentials.
    public static func validateSafeRemoteURL(_ raw: String, errorCode: String = "INVALID_URL") throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil else {
            throw GlinkAPIError(
                status: 400,
                code: errorCode,
                message: "Invalid or unsafe URL."
            )
        }

        switch scheme {
        case "https":
            return url
        case "http":
            if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]" {
                return url
            }
            throw GlinkAPIError(
                status: 400,
                code: errorCode,
                message: "Insecure HTTP URL rejected; only HTTPS or localhost is allowed."
            )
        default:
            throw GlinkAPIError(
                status: 400,
                code: errorCode,
                message: "Unsupported URL scheme \"\(scheme)\"."
            )
        }
    }
}

// MARK: - Redirect-Refusing Delegate

private final class GlinkNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Refuse all automatic 3xx redirects so auth/license tokens never leak across hosts.
        completionHandler(nil)
    }
}

// MARK: - GlinkClient

/// Concurrency-safe actor implementing Intake v1, the Glink Host BFF (Section 2) and Desktop Protocol (Section 3).
public actor GlinkClient {
    public let configuration: GlinkConfiguration

    private let bffSession: URLSession
    private let uploadSession: URLSession
    private let redirectDelegate: GlinkNoRedirectDelegate
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public init(configuration: GlinkConfiguration) {
        self.configuration = configuration
        self.redirectDelegate = GlinkNoRedirectDelegate()
        self.decoder = GlinkJSONCoding.makeDecoder()
        self.encoder = GlinkJSONCoding.makeEncoder()

        let injectedProtocols = configuration.urlSession?.configuration.protocolClasses

        let bffConfig = URLSessionConfiguration.ephemeral
        bffConfig.httpShouldSetCookies = false
        bffConfig.httpCookieAcceptPolicy = .never
        bffConfig.httpCookieStorage = nil
        bffConfig.urlCache = nil
        bffConfig.urlCredentialStorage = nil
        bffConfig.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        if let injectedProtocols, !injectedProtocols.isEmpty {
            bffConfig.protocolClasses = injectedProtocols
        }

        let uploadConfig = URLSessionConfiguration.ephemeral
        uploadConfig.httpShouldSetCookies = false
        uploadConfig.httpCookieAcceptPolicy = .never
        uploadConfig.httpCookieStorage = nil
        uploadConfig.urlCache = nil
        uploadConfig.urlCredentialStorage = nil
        uploadConfig.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        if let injectedProtocols, !injectedProtocols.isEmpty {
            uploadConfig.protocolClasses = injectedProtocols
        }

        self.bffSession = URLSession(configuration: bffConfig, delegate: redirectDelegate, delegateQueue: nil)
        self.uploadSession = URLSession(configuration: uploadConfig, delegate: redirectDelegate, delegateQueue: nil)
    }

    deinit {
        bffSession.finishTasksAndInvalidate()
        uploadSession.finishTasksAndInvalidate()
    }

    /// Returns whether a persisted desktop OTP session token is currently stored.
    public func hasDesktopToken() async -> Bool {
        guard !configuration.isIntake, let token = try? await configuration.tokenStore.loadToken() else {
            return false
        }
        return !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Status & Changelogs

    public func getStatus() async throws -> GlinkStatus {
        if configuration.isIntake { return try await getIntakeStatus().status }
        return try await requestJSON(path: "/status", method: "GET", queryItems: scopeQuery())
    }

    public func getChangelogs(
        limit: Int? = nil,
        channelSlug: String? = nil,
        appSlug: String? = nil
    ) async throws -> GlinkChangelogsResponse {
        var queryItems: [URLQueryItem] = []
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        let resolvedChannel: String?
        if let channelSlug {
            resolvedChannel = try GlinkValidator.validateScopeSlug(channelSlug, label: "channelSlug")
        } else {
            resolvedChannel = configuration.channelSlug
        }
        if let resolvedChannel {
            queryItems.append(URLQueryItem(name: "channel", value: resolvedChannel))
        }

        let resolvedApp: String?
        if let appSlug {
            resolvedApp = try GlinkValidator.validateScopeSlug(appSlug, label: "appSlug")
        } else {
            resolvedApp = configuration.appSlug
        }
        if let resolvedApp {
            queryItems.append(URLQueryItem(name: "app", value: resolvedApp))
        }

        if configuration.isIntake { return try await intakeChangelogs(query: queryItems) }
        return try await requestJSON(path: "/changelogs", method: "GET", queryItems: queryItems)
    }

    public func markChangelogsSeen(ids: [String]? = nil) async throws -> GlinkOkCountResponse {
        let body = OptionalIDsPayload(ids: ids)
        return try await requestJSON(path: "/changelogs/seen", method: "POST", body: body)
    }

    public func markChangelogsRead(ids: [String]? = nil) async throws -> GlinkOkCountResponse {
        let body = OptionalIDsPayload(ids: ids)
        return try await requestJSON(path: "/changelogs/read", method: "POST", body: body)
    }

    public func markChangelogsUnread(ids: [String]) async throws -> GlinkOkCountResponse {
        let body = RequiredIDsPayload(ids: ids)
        return try await requestJSON(path: "/changelogs/unread", method: "POST", body: body)
    }

    // MARK: - Requests & Threads

    public func getRequests(status: GlinkRequestStatusFilter? = nil) async throws -> GlinkRequestsResponse {
        var queryItems: [URLQueryItem] = []
        if let status {
            queryItems.append(URLQueryItem(name: "status", value: status.rawValue))
        }
        return try await requestJSON(path: "/requests", method: "GET", queryItems: queryItems)
    }

    public func createRequest(_ input: GlinkCreateRequestInput) async throws -> GlinkCreatedRequest {
        try await requestJSON(path: "/requests", method: "POST", body: input)
    }

    public func getRequest(id: String) async throws -> GlinkThread {
        let safeID = try GlinkValidator.validateRequestID(id)
        return try await requestJSON(path: "/requests/\(safeID)", method: "GET")
    }

    public func markRequestRead(id: String) async throws -> GlinkOkResponse {
        let safeID = try GlinkValidator.validateRequestID(id)
        return try await requestJSON(path: "/requests/\(safeID)/read", method: "POST")
    }

    public func markRequestUnread(id: String) async throws -> GlinkOkResponse {
        let safeID = try GlinkValidator.validateRequestID(id)
        return try await requestJSON(path: "/requests/\(safeID)/unread", method: "POST")
    }

    public func addComment(
        requestId: String,
        text: String,
        imageIds: [String]? = nil
    ) async throws -> GlinkComment {
        let safeID = try GlinkValidator.validateRequestID(requestId)
        let body = CreateCommentPayload(text: text, imageIds: imageIds)
        return try await requestJSON(path: "/requests/\(safeID)/comments", method: "POST", body: body)
    }

    public func closeRequest(id: String) async throws -> GlinkCloseReopenResponse {
        let safeID = try GlinkValidator.validateRequestID(id)
        return try await requestJSON(path: "/requests/\(safeID)/close", method: "POST")
    }

    public func reopenRequest(id: String) async throws -> GlinkCloseReopenResponse {
        let safeID = try GlinkValidator.validateRequestID(id)
        return try await requestJSON(path: "/requests/\(safeID)/reopen", method: "POST")
    }

    // MARK: - Direct Presigned Uploads

    public func createUpload(
        fileName: String,
        fileType: String,
        fileSize: Int,
        emailProof: String? = nil
    ) async throws -> GlinkUploadInitResponse {
        let payload = CreateUploadPayload(
            fileName: fileName,
            fileType: fileType,
            fileSize: fileSize,
            emailProof: emailProof
        )
        return try await requestJSON(path: "/uploads", method: "POST", body: payload)
    }

    /// Validates MIME type and size limits, initializes a presigned upload via `POST /uploads`,
    /// and PUTs raw bytes directly to R2/S3 via an ephemeral cookie-free session with ZERO auth headers.
    public func uploadFile(
        data: Data,
        fileName: String,
        mimeType: String,
        emailProof: String? = nil
    ) async throws -> GlinkUploadedAttachment {
        let normalizedMIME = try GlinkUploadConstraints.validate(mimeType: mimeType, byteCount: data.count)
        let trimmedName = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = trimmedName.isEmpty ? "upload-\(Int(Date().timeIntervalSince1970))" : trimmedName

        if configuration.isIntake {
            let file = try await uploadIntakeAttachment(data, mimeType: normalizedMIME)
            return GlinkUploadedAttachment(
                imageId: file.id, publicUrl: file.url, fileName: effectiveName,
                mimeType: file.mimeType, fileSize: data.count
            )
        }

        let initResp = try await createUpload(
            fileName: effectiveName,
            fileType: normalizedMIME,
            fileSize: data.count,
            emailProof: emailProof
        )

        let uploadURL = try GlinkValidator.validateSafeRemoteURL(
            initResp.uploadUrl,
            errorCode: "INVALID_UPLOAD_URL"
        )

        var putRequest = URLRequest(url: uploadURL)
        putRequest.httpMethod = "PUT"
        putRequest.httpShouldHandleCookies = false
        // Strictly Content-Type only: NEVER send Authorization, license keys, X-Requested-With, or cookies to S3/R2!
        putRequest.setValue(normalizedMIME, forHTTPHeaderField: "Content-Type")

        let (respData, response) = try await uploadSession.upload(for: putRequest, from: data)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GlinkAPIError(status: 0, code: "INVALID_RESPONSE", message: "Invalid upload response.")
        }

        if (300..<400).contains(httpResponse.statusCode) {
            throw GlinkAPIError(
                status: httpResponse.statusCode,
                code: "REDIRECT_REJECTED",
                message: "Unexpected HTTP redirect was blocked for security."
            )
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            throw parseError(status: httpResponse.statusCode, data: respData, response: httpResponse)
        }

        return GlinkUploadedAttachment(
            imageId: initResp.imageId,
            publicUrl: initResp.publicUrl,
            fileName: effectiveName,
            mimeType: normalizedMIME,
            fileSize: data.count
        )
    }

    // MARK: - Email Verification

    public func startVerify() async throws -> GlinkVerifyStart {
        try await requestJSON(path: "/verify/start", method: "POST")
    }

    public func confirmVerify(challengeId: String, code: String) async throws -> GlinkVerifyConfirm {
        let payload = VerifyConfirmPayload(challengeId: challengeId, code: code)
        return try await requestJSON(path: "/verify/confirm", method: "POST", body: payload)
    }

    // MARK: - Desktop Self-Service OTP Device Auth

    public func startDesktopAuth(
        email: String,
        deviceName: String? = nil
    ) async throws -> GlinkVerifyStart {
        let resolvedDevice = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = DesktopAuthStartPayload(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            deviceName: (resolvedDevice?.isEmpty == false) ? resolvedDevice! : configuration.deviceName
        )
        return try await requestJSON(
            path: "/desktop/auth/start",
            method: "POST",
            body: payload,
            includeAuth: false
        )
    }

    public func confirmDesktopAuth(
        challengeId: String,
        email: String,
        code: String,
        deviceName: String? = nil
    ) async throws -> GlinkDesktopAuthSession {
        let resolvedDevice = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = DesktopAuthConfirmPayload(
            challengeId: challengeId,
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            code: code.trimmingCharacters(in: .whitespacesAndNewlines),
            deviceName: (resolvedDevice?.isEmpty == false) ? resolvedDevice! : configuration.deviceName
        )
        let session: GlinkDesktopAuthSession = try await requestJSON(
            path: "/desktop/auth/confirm",
            method: "POST",
            body: payload,
            includeAuth: false
        )
        try await configuration.tokenStore.saveToken(session.token)
        return session
    }

    public func signOutDesktop() async throws -> GlinkOkResponse {
        guard !configuration.isIntake else {
            throw GlinkAPIError(status: 400, message: "Intake has no desktop session.")
        }
        let storedToken = (try? await configuration.tokenStore.loadToken())?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var extraHeaders: [String: String] = [:]
        var includeAuth = true
        if let storedToken, !storedToken.isEmpty {
            extraHeaders["Authorization"] = "Bearer \(storedToken)"
            includeAuth = false
        }

        do {
            let result: GlinkOkResponse = try await requestJSON(
                path: "/desktop/auth",
                method: "DELETE",
                extraHeaders: extraHeaders,
                includeAuth: includeAuth
            )
            try? await configuration.tokenStore.deleteToken()
            return result
        } catch let error as GlinkAPIError where error.status == 401 {
            try? await configuration.tokenStore.deleteToken()
            return GlinkOkResponse(ok: true)
        }
    }

    // MARK: - Glink Account Linking & 2-Way Claim Handshake

    public func disconnectAccount() async throws -> GlinkOkResponse {
        try await requestJSON(path: "/account", method: "DELETE")
    }

    public func startClaimHandoff() async throws -> GlinkClaimHandoff {
        let handoff: GlinkClaimHandoff = try await requestJSON(
            path: "/account/claim-handoff",
            method: "POST"
        )
        _ = try GlinkValidator.validateSafeRemoteURL(handoff.claimUrl, errorCode: "INVALID_CLAIM_URL")
        return handoff
    }

    public func previewClaim(handoffToken: String) async throws -> GlinkClaimPreview {
        let payload = ClaimPreviewPayload(handoffToken: handoffToken)
        return try await requestJSON(path: "/account/claim/preview", method: "POST", body: payload)
    }

    public func confirmClaim(
        handoffToken: String,
        requestIds: [String],
        dismissIds: [String] = []
    ) async throws -> GlinkClaimConfirmResult {
        let payload = ClaimConfirmPayload(
            handoffToken: handoffToken,
            requestIds: requestIds,
            dismissIds: dismissIds
        )
        return try await requestJSON(path: "/account/claim/confirm", method: "POST", body: payload)
    }

    // MARK: - RFC 8252 Desktop System-Browser OAuth

    public func startDesktopOAuth(deepLinkScheme: String? = nil) async throws -> GlinkDesktopOAuthStart {
        let scheme = (deepLinkScheme ?? configuration.deepLinkScheme)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = DesktopOAuthStartPayload(
            deepLinkScheme: (scheme?.isEmpty == false) ? scheme : nil
        )
        let response: GlinkDesktopOAuthStart = try await requestJSON(
            path: "/desktop/oauth/start",
            method: "POST",
            body: payload
        )
        _ = try GlinkValidator.validateSafeRemoteURL(
            response.authorizeUrl,
            errorCode: "INVALID_AUTHORIZE_URL"
        )
        return response
    }

    public func pollDesktopOAuth(pollToken: String) async throws -> GlinkDesktopOAuthPoll {
        let trimmed = pollToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GlinkAPIError(status: 400, code: "MISSING_POLL_TOKEN", message: "Missing OAuth poll token.")
        }
        return try await requestJSON(
            path: "/desktop/oauth/poll",
            method: "GET",
            extraHeaders: ["X-Glink-Poll-Token": trimmed]
        )
    }

    // MARK: - Embed URL

    public func buildEmbedURL(_ options: GlinkEmbedURLOptions) async throws -> GlinkEmbedURLResponse {
        var queryItems = [URLQueryItem(name: "kind", value: options.kind.rawValue)]
        if let theme = options.theme {
            queryItems.append(URLQueryItem(name: "theme", value: theme.rawValue))
        }
        if let backgroundColor = options.backgroundColor, !backgroundColor.isEmpty {
            queryItems.append(URLQueryItem(name: "backgroundColor", value: backgroundColor))
        }
        if let slug = options.slug, !slug.isEmpty {
            queryItems.append(URLQueryItem(name: "slug", value: slug))
        }
        if let version = options.version, !version.isEmpty {
            queryItems.append(URLQueryItem(name: "version", value: version))
        }
        if let versionFrom = options.versionFrom, !versionFrom.isEmpty {
            queryItems.append(URLQueryItem(name: "versionFrom", value: versionFrom))
        }
        if let versionTo = options.versionTo, !versionTo.isEmpty {
            queryItems.append(URLQueryItem(name: "versionTo", value: versionTo))
        }
        if let contentOnly = options.contentOnly {
            queryItems.append(URLQueryItem(name: "contentOnly", value: contentOnly ? "1" : "0"))
        }
        if let authenticated = options.authenticated {
            queryItems.append(URLQueryItem(name: "authenticated", value: authenticated ? "1" : "0"))
        }
        if let activationId = options.activationId, !activationId.isEmpty {
            queryItems.append(URLQueryItem(name: "activationId", value: activationId))
        }

        let response: GlinkEmbedURLResponse = try await requestJSON(
            path: "/embed-url",
            method: "GET",
            queryItems: queryItems
        )
        _ = try GlinkValidator.validateSafeRemoteURL(response.url, errorCode: "INVALID_EMBED_URL")
        return response
    }

    // MARK: - Core HTTP Transport

    private func requestJSON<Response: Decodable>(
        path: String,
        method: String,
        queryItems: [URLQueryItem] = [],
        extraHeaders: [String: String] = [:],
        includeAuth: Bool = true
    ) async throws -> Response {
        try await sendRequest(
            path: path,
            method: method,
            queryItems: queryItems,
            bodyData: nil,
            extraHeaders: extraHeaders,
            includeAuth: includeAuth
        )
    }

    private func requestJSON<Body: Encodable, Response: Decodable>(
        path: String,
        method: String,
        queryItems: [URLQueryItem] = [],
        body: Body,
        extraHeaders: [String: String] = [:],
        includeAuth: Bool = true
    ) async throws -> Response {
        let encodedBody = try encoder.encode(body)
        return try await sendRequest(
            path: path,
            method: method,
            queryItems: queryItems,
            bodyData: encodedBody,
            extraHeaders: extraHeaders,
            includeAuth: includeAuth
        )
    }

    private func sendRequest<Response: Decodable>(
        path: String,
        method: String,
        queryItems: [URLQueryItem],
        bodyData: Data?,
        extraHeaders: [String: String],
        includeAuth: Bool
    ) async throws -> Response {
        guard !configuration.isIntake else {
            throw GlinkAPIError(status: 400, message: "This operation requires a host BFF.")
        }
        _ = try GlinkValidator.validateBaseURL(configuration.baseURL)

        let url = try buildURL(path: path, queryItems: queryItems)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("glink", forHTTPHeaderField: "X-Requested-With")

        if let bodyData {
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData
        }

        if includeAuth {
            var hasAuthorizationHeader = false
            if let provider = configuration.authHeadersProvider {
                let authHeaders = await provider()
                for (key, value) in authHeaders {
                    let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedKey.isEmpty, !trimmedValue.isEmpty else { continue }
                    if trimmedKey.caseInsensitiveCompare("Authorization") == .orderedSame {
                        hasAuthorizationHeader = true
                    }
                    request.setValue(trimmedValue, forHTTPHeaderField: trimmedKey)
                }
            }

            if !hasAuthorizationHeader,
               let rawDesktopToken = try? await configuration.tokenStore.loadToken() {
                let desktopToken = rawDesktopToken.trimmingCharacters(in: .whitespacesAndNewlines)
                if !desktopToken.isEmpty {
                    request.setValue("Bearer \(desktopToken)", forHTTPHeaderField: "Authorization")
                }
            }
        }

        for (key, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (data, httpResponse) = try await perform(request)
        if (httpResponse.statusCode == 204 || data.isEmpty),
           let empty = GlinkOkResponse(ok: true) as? Response {
            return empty
        }

        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw GlinkAPIError(
                status: httpResponse.statusCode,
                code: "DECODE_ERROR",
                message: "Failed to decode Glink response: \(error.localizedDescription)"
            )
        }
    }

    func perform(_ request: URLRequest) async throws -> (data: Data, response: HTTPURLResponse) {
        let (data, response) = try await bffSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GlinkAPIError(status: 0, code: "INVALID_RESPONSE", message: "Invalid server response.")
        }

        if (300..<400).contains(httpResponse.statusCode) {
            throw GlinkAPIError(
                status: httpResponse.statusCode,
                code: "REDIRECT_REJECTED",
                message: "Unexpected HTTP redirect was blocked for security."
            )
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            throw parseError(status: httpResponse.statusCode, data: data, response: httpResponse)
        }

        return (data, httpResponse)
    }

    func buildURL(path: String, queryItems: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: configuration.baseURL, resolvingAgainstBaseURL: false) else {
            throw GlinkAPIError(status: 400, code: "INVALID_URL", message: "Failed to build request URL.")
        }
        guard components.query == nil, components.fragment == nil else {
            throw GlinkAPIError(status: 400, code: "INVALID_BASE_URL", message: "Base URL must not contain a query or fragment.")
        }
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + normalizedPath
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw GlinkAPIError(status: 400, code: "INVALID_URL", message: "Failed to build request URL.")
        }
        return url
    }

    private func parseError(status: Int, data: Data, response: HTTPURLResponse) -> GlinkAPIError {
        if !data.isEmpty,
           let parsed = try? decoder.decode(ErrorEnvelope.self, from: data) {
            let msg = parsed.error?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? parsed.message?.trimmingCharacters(in: .whitespacesAndNewlines)
            let code = parsed.code?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let msg, !msg.isEmpty {
                return GlinkAPIError(status: status, code: code?.isEmpty == false ? code : nil, message: msg)
            }
        }

        if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            let clipped = String(text.prefix(300))
            return GlinkAPIError(status: status, code: nil, message: clipped)
        }

        return GlinkAPIError(
            status: status,
            code: nil,
            message: HTTPURLResponse.localizedString(forStatusCode: status)
        )
    }
}

// MARK: - Internal Wire Payloads

private struct ErrorEnvelope: Decodable {
    let error: String?
    let message: String?
    let code: String?
}

private struct OptionalIDsPayload: Encodable {
    let ids: [String]?
}

private struct RequiredIDsPayload: Encodable {
    let ids: [String]
}

private struct CreateCommentPayload: Encodable {
    let text: String
    let imageIds: [String]?
}

private struct CreateUploadPayload: Encodable {
    let fileName: String
    let fileType: String
    let fileSize: Int
    let emailProof: String?
}

private struct VerifyConfirmPayload: Encodable {
    let challengeId: String
    let code: String
}

private struct DesktopAuthStartPayload: Encodable {
    let email: String
    let deviceName: String
}

private struct DesktopAuthConfirmPayload: Encodable {
    let challengeId: String
    let email: String
    let code: String
    let deviceName: String
}

private struct ClaimPreviewPayload: Encodable {
    let handoffToken: String
}

private struct ClaimConfirmPayload: Encodable {
    let handoffToken: String
    let requestIds: [String]
    let dismissIds: [String]
}

private struct DesktopOAuthStartPayload: Encodable {
    let deepLinkScheme: String?
}
