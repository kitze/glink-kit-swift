import Foundation

extension GlinkConfiguration {
    func validateClaimURL(_ url: URL) throws {
        guard isIntake,
              let safe = try? GlinkValidator.validateSafeRemoteURL(url.absoluteString),
              safe.scheme?.lowercased() == baseURL.scheme?.lowercased(),
              safe.host()?.lowercased() == baseURL.host()?.lowercased(),
              safe.port == baseURL.port,
              safe.path().hasPrefix("/claim/"),
              safe.standardized.path().hasPrefix("/claim/"),
              !safe.path().dropFirst("/claim/".count).isEmpty,
              !safe.path(percentEncoded: false).split(separator: "/").contains("..") else {
            throw GlinkAPIError(status: 400, code: "INVALID_CLAIM_URL", message: "Invalid claim link.")
        }
    }
}

extension GlinkValidator {
    /// Omit malformed optional addresses so a typo never blocks a report.
    public static func reporterEmail(_ raw: String?) -> String? {
        guard let email = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              email.utf8.count <= 254,
              email.wholeMatch(of: #/[^@\s]+@[^@\s.]+(?:\.[^@\s.]+)+/#) != nil else { return nil }
        return email
    }
}

extension GlinkClient {
    private func intakeData(
        _ path: String, method: String = "GET", query: [URLQueryItem] = [],
        reporter: Bool = true, body: Data? = nil, uploadProof: (id: String, solution: String)? = nil
    ) async throws -> Data {
        guard let settings = configuration.intakeSettings else {
            throw GlinkAPIError(status: 400, message: "Intake configuration required.")
        }
        var request = URLRequest(url: try buildURL(path: path, queryItems: query))
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue(settings.key, forHTTPHeaderField: "X-Glink-Intake-Key")
        if reporter {
            request.setValue(try await settings.reporter.token(), forHTTPHeaderField: "X-Glink-Reporter-Token")
        }
        if let uploadProof {
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue(uploadProof.id, forHTTPHeaderField: "X-Glink-Pow-Challenge")
            request.setValue(uploadProof.solution, forHTTPHeaderField: "X-Glink-Pow-Nonce")
        } else if let body {
            guard body.count <= 64 * 1024 else {
                throw GlinkAPIError(status: 413, message: "Request exceeds 64 KiB.")
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.httpBody = body
        return try await perform(request).data
    }

    private func intakeJSON<T: Decodable>(
        _ path: String, method: String = "GET", query: [URLQueryItem] = [],
        reporter: Bool = true, body: Data? = nil, uploadProof: (id: String, solution: String)? = nil
    ) async throws -> T {
        let data = try await intakeData(
            path, method: method, query: query, reporter: reporter, body: body, uploadProof: uploadProof
        )
        return try GlinkJSONCoding.makeDecoder().decode(T.self, from: data)
    }

    func scopeQuery() -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let channel = configuration.channelSlug { items.append(.init(name: "channel", value: channel)) }
        if let app = configuration.appSlug { items.append(.init(name: "app", value: app)) }
        return items
    }

    public func getIntakeStatus(since: String? = nil) async throws -> GlinkIntakeStatus {
        var query = scopeQuery()
        if let since { query.append(.init(name: "since", value: since)) }
        return try await intakeJSON("status", query: query)
    }

    func intakeChangelogs(query: [URLQueryItem]) async throws -> GlinkChangelogsResponse {
        try await intakeJSON("changelogs", query: query, reporter: false)
    }

    public func getDigest(fromVersion: String?, toVersion: String? = nil) async throws -> GlinkDigest {
        var query = scopeQuery()
        if let fromVersion, !fromVersion.isEmpty { query.append(.init(name: "fromVersion", value: fromVersion)) }
        if let toVersion { query.append(.init(name: "toVersion", value: toVersion)) }
        return try await intakeJSON("changelogs/digest", query: query, reporter: false)
    }

    public func getCategories() async throws -> [GlinkCategory] {
        struct Response: Decodable { let categories: [GlinkCategory] }
        let response: Response = try await intakeJSON("categories", reporter: false)
        return response.categories
    }

    private func proof() async throws -> (id: String, solution: String) {
        let challenge: GlinkChallenge = try await intakeJSON("challenge", method: "POST", reporter: false)
        return (challenge.challengeId, try await challenge.solve())
    }

    public func uploadIntakeAttachment(_ data: Data) async throws -> GlinkAttachment {
        guard !data.isEmpty, data.count <= GlinkUploadConstraints.maxIntakeBytes else {
            throw GlinkAPIError(status: 413, message: "Choose a nonempty file up to 10 MiB or specify a video MIME type.")
        }
        return try await sendIntakeAttachment(data)
    }

    public func uploadIntakeAttachment(_ data: Data, mimeType: String) async throws -> GlinkAttachment {
        _ = try GlinkUploadConstraints.validateIntake(mimeType: mimeType, byteCount: data.count)
        return try await sendIntakeAttachment(data)
    }

    private func sendIntakeAttachment(_ data: Data) async throws -> GlinkAttachment {
        struct Response: Decodable { let attachment: GlinkAttachment }
        let response: Response = try await intakeJSON(
            "attachments", method: "POST", body: data, uploadProof: proof()
        )
        return response.attachment
    }

    /// Construct the authenticated URL locally. Never attach credentials to a supplied URL.
    public func attachmentData(id: String) async throws -> Data {
        try await intakeData("attachments/\(GlinkValidator.validateRequestID(id))")
    }

    public func submitReport(
        title: String, content: String, reporterEmail: String? = nil, reporterName: String? = nil,
        categoryId: String? = nil, attachmentIds: [String] = [], meta: [String: GlinkJSONValue]? = nil,
        isPublic: Bool = false
    ) async throws -> GlinkSubmission {
        struct Payload: Encodable {
            let title, content, challengeId, solution: String
            let reporterEmail, reporterName, categoryId: String?
            let attachmentIds: [String]
            let meta: [String: GlinkJSONValue]
            let `public`: Bool
        }
        guard title.count <= 200, content.count <= 10_000, attachmentIds.count <= 5 else {
            throw GlinkAPIError(status: 400, message: "Use up to 200 title characters, 10,000 details and 5 files.")
        }
        var metadata = meta ?? [:]
        if let version = configuration.appVersion { metadata["appVersion"] = .string(version) }
        guard metadata.count <= 32, try JSONEncoder().encode(metadata).count <= 4096,
              metadata.values.allSatisfy({ value in
                  switch value {
                  case .array, .object: false
                  default: true
                  }
              }) else {
            throw GlinkAPIError(status: 400, message: "Report metadata must be flat, up to 32 fields and 4 KiB.")
        }
        let proof = try await proof()
        let payload = Payload(
            title: title, content: content, challengeId: proof.id, solution: proof.solution,
            reporterEmail: GlinkValidator.reporterEmail(reporterEmail), reporterName: reporterName,
            categoryId: categoryId, attachmentIds: attachmentIds, meta: metadata, public: isPublic
        )
        let submission: GlinkSubmission = try await intakeJSON(
            "reports", method: "POST", body: JSONEncoder().encode(payload)
        )
        try configuration.validateClaimURL(submission.claimUrl)
        return submission
    }

    public func getReports(cursor: String? = nil, limit: Int? = nil) async throws -> GlinkReports {
        var query: [URLQueryItem] = []
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        if let limit { query.append(.init(name: "limit", value: String(limit))) }
        return try await intakeJSON("reports", query: query)
    }

    public func getReport(id: String) async throws -> GlinkReport {
        struct Response: Decodable { let report: GlinkReport }
        let response: Response = try await intakeJSON("reports/\(GlinkValidator.validateRequestID(id))")
        return response.report
    }

    public func reply(to id: String, text: String, attachmentIds: [String] = []) async throws -> GlinkReportComment {
        struct Payload: Encodable {
            let text: String
            let attachmentIds: [String]
        }
        struct Response: Decodable { let comment: GlinkReportComment }
        guard text.count <= 4_000, attachmentIds.count <= 5 else {
            throw GlinkAPIError(status: 400, message: "Use up to 4,000 characters and 5 files.")
        }
        let response: Response = try await intakeJSON(
            "reports/\(GlinkValidator.validateRequestID(id))/comments", method: "POST",
            body: JSONEncoder().encode(Payload(text: text, attachmentIds: attachmentIds))
        )
        return response.comment
    }

    public func claimLink(for id: String) async throws -> GlinkClaimLink {
        let link: GlinkClaimLink = try await intakeJSON(
            "reports/\(GlinkValidator.validateRequestID(id))/claim-link", method: "POST"
        )
        try configuration.validateClaimURL(link.claimUrl)
        return link
    }
}
