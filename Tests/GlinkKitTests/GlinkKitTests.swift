import Foundation
import GlinkCore
import GlinkKit
import Security
import XCTest

final class GlinkKitTests: XCTestCase {
    private var registeredHosts: [String] = []

    override func tearDown() {
        MockHTTPStore.shared.unregister(hosts: registeredHosts)
        registeredHosts.removeAll()
        super.tearDown()
    }

    private func makeHost(_ label: String) -> String {
        let host = "\(label)-\(UUID().uuidString.lowercased()).test.glink.local"
        registeredHosts.append(host)
        return host
    }

    private func makeClient(
        host: String,
        pathPrefix: String = "/api/glink",
        authHeaders: [String: String] = [:],
        tokenStore: GlinkMemoryTokenStore = GlinkMemoryTokenStore(),
        deepLinkScheme: String? = "supermac",
        openExternalURL: (@Sendable (URL) async -> Void)? = nil
    ) -> GlinkClient {
        let baseURL = URL(string: "https://\(host)\(pathPrefix)")!
        let provider: (@Sendable () async -> [String: String])? = authHeaders.isEmpty ? nil : { @Sendable in authHeaders }
        let config = try! GlinkConfiguration(
            baseURL: baseURL,
            authHeadersProvider: provider,
            tokenStore: tokenStore,
            deepLinkScheme: deepLinkScheme,
            deviceName: "Mac Studio Test",
            openExternalURL: openExternalURL,
            urlSession: makeMockURLSession()
        )
        return GlinkClient(configuration: config)
    }

    // MARK: - 1. ReleaseFlow Config Helper & Required Headers

    func testReleaseFlowConfigurationInjectsHeadersAndBaseURL() async throws {
        let host = makeHost("releaseflow")
        MockHTTPStore.shared.register(hosts: [host]) { req in
            XCTAssertEqual(req.url.path, "/api/glink/kitze/supermac/status")
            XCTAssertEqual(req.header("X-Requested-With"), "glink")
            XCTAssertEqual(req.header("Accept"), "application/json")
            XCTAssertEqual(req.header("X-ReleaseFlow-License-Key"), "RF-LIC-123")
            XCTAssertEqual(req.header("X-ReleaseFlow-Activation-Id"), "act-456")
            return jsonResponse(#"""
            {
              "enabled": true,
              "emailVerified": true,
              "canReport": true,
              "reportingEmail": "user@example.com",
              "glinkAccount": null,
              "unreadChangelogs": 2,
              "unseenChangelogs": 1,
              "unreadRequests": 1,
              "totalUnread": 3,
              "categories": [
                { "id": "cat_1", "name": "Bug" },
                { "id": "cat_2", "name": "Feature" }
              ]
            }
            """#)
        }

        let config = try GlinkConfiguration.releaseFlow(
            username: "kitze",
            slug: "supermac",
            baseOrigin: URL(string: "https://\(host)")!,
            licenseKeyProvider: { "RF-LIC-123" },
            activationIDProvider: { "act-456" },
            tokenStore: GlinkMemoryTokenStore(),
            deepLinkScheme: "supermac",
            urlSession: makeMockURLSession()
        )
        let client = GlinkClient(configuration: config)
        let status = try await client.getStatus()

        XCTAssertTrue(status.enabled)
        XCTAssertEqual(status.reportingEmail, "user@example.com")
        XCTAssertEqual(status.totalUnread, 3)
        XCTAssertEqual(status.categories.count, 2)
    }

    // MARK: - 2. All Core BFF Endpoints & Wire Shapes

    func testChangelogsRequestsThreadsCommentsCloseReopenVerifyEmbed() async throws {
        let host = makeHost("endpoints")
        MockHTTPStore.shared.register(hosts: [host]) { req in
            XCTAssertEqual(req.header("X-Requested-With"), "glink")
            XCTAssertEqual(req.header("Accept"), "application/json")

            switch (req.method, req.url.path) {
            case ("GET", "/api/glink/changelogs"):
                XCTAssertEqual(URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "limit" })?.value, "10")
                return jsonResponse(#"""
                {
                  "changelogs": [
                    {
                      "id": "chg_1",
                      "title": "v2.4 — Instant Sync",
                      "slug": "v2-4",
                      "version": "2.4.0",
                      "publishedAt": "2026-12-07T18:00:00.123456789Z",
                      "url": "https://glink.so/kitze/supermac/changelog/v2-4",
                      "changes": [{ "id": "ch_1", "title": "Faster canvas", "tag": "Improvement" }],
                      "entries": [
                        {
                          "id": "ent_1",
                          "emoji": "🚀",
                          "content": "Markdown body...",
                          "media": [{ "url": "https://glink.so/api/images/img_1", "mimeType": "image/png" }]
                        }
                      ],
                      "seen": false,
                      "seenAt": null,
                      "read": false,
                      "readAt": null
                    }
                  ],
                  "unseenCount": 1,
                  "unreadCount": 1
                }
                """#)

            case ("POST", "/api/glink/changelogs/seen"):
                let body = try req.jsonObject()
                XCTAssertEqual(body["ids"] as? [String], ["chg_1"])
                return jsonResponse(#"{"ok":true,"count":1}"#)

            case ("POST", "/api/glink/changelogs/read"):
                let body = try req.jsonObject()
                XCTAssertEqual(body["ids"] as? [String], ["chg_1"])
                return jsonResponse(#"{"ok":true,"count":1}"#)

            case ("POST", "/api/glink/changelogs/unread"):
                let body = try req.jsonObject()
                XCTAssertEqual(body["ids"] as? [String], ["chg_1"])
                return jsonResponse(#"{"ok":true,"count":1}"#)

            case ("GET", "/api/glink/requests"):
                XCTAssertEqual(URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "status" })?.value, "open")
                return jsonResponse(#"""
                {
                  "requests": [
                    {
                      "id": "req_1",
                      "title": "Canvas flickers on zoom",
                      "contentPreview": "Steps to reproduce...",
                      "createdAt": "2026-12-07T18:00:00Z",
                      "updatedAt": "2026-12-07T19:00:00Z",
                      "closed": false,
                      "public": false,
                      "statusLabel": "In Progress",
                      "statusColor": "#3b82f6",
                      "category": { "id": "cat_1", "name": "Bug" },
                      "commentCount": 2,
                      "lastCommentAt": "2026-12-07T19:00:00Z",
                      "lastCommentByOwner": true,
                      "lastStatusChangeAt": "2026-12-07T18:30:00Z",
                      "lastOwnerActivityAt": "2026-12-07T19:00:00Z",
                      "lastOwnerActivityKind": "owner_reply",
                      "claimed": false,
                      "seen": true,
                      "seenAt": "2026-12-07T18:05:00Z",
                      "read": false,
                      "readAt": null,
                      "unread": true,
                      "unreadReason": "owner_reply"
                    }
                  ],
                  "unreadCount": 1
                }
                """#)

            case ("POST", "/api/glink/requests"):
                let body = try req.jsonObject()
                XCTAssertEqual(body["title"] as? String, "Crash on export")
                XCTAssertEqual(body["categoryId"] as? String, "cat_1")
                XCTAssertEqual(body["imageIds"] as? [String], ["img_1"])
                return jsonResponse(#"""
                {
                  "id": "req_2",
                  "title": "Crash on export",
                  "content": "Details",
                  "createdAt": "2026-12-07T20:00:00Z",
                  "updatedAt": "2026-12-07T20:00:00Z",
                  "public": false,
                  "approved": false,
                  "closed": false,
                  "locked": false,
                  "deletedAt": null,
                  "projectId": "proj_1",
                  "requestCategoryId": "cat_1",
                  "roadmapEntryId": null,
                  "category": { "id": "cat_1", "name": "Bug" },
                  "statusLabel": "Open",
                  "claimed": false
                }
                """#, status: 201)

            case ("GET", "/api/glink/requests/req_1"):
                return jsonResponse(#"""
                {
                  "id": "req_1",
                  "title": "Canvas flickers on zoom",
                  "content": "Full repro steps",
                  "createdAt": "2026-12-07T18:00:00Z",
                  "updatedAt": "2026-12-07T19:00:00Z",
                  "closed": false,
                  "public": false,
                  "statusLabel": "In Progress",
                  "statusColor": "#3b82f6",
                  "claimed": false,
                  "category": { "id": "cat_1", "name": "Bug" },
                  "images": [{ "id": "img_1", "url": "https://glink.so/api/images/img_1", "mimeType": "image/png" }],
                  "events": [{ "id": "ev_1", "event": "StatusChanged", "createdAt": "2026-12-07T18:30:00Z", "byOwner": true }],
                  "comments": [
                    {
                      "id": "cmt_1",
                      "text": "Looking into it",
                      "createdAt": "2026-12-07T19:00:00Z",
                      "author": { "kind": "owner", "name": "Kitze", "avatarUrl": "https://glink.so/av.png" },
                      "images": []
                    }
                  ],
                  "seen": true,
                  "seenAt": "2026-12-07T19:05:00Z",
                  "read": false,
                  "readAt": null,
                  "unread": true,
                  "unreadReason": "owner_reply"
                }
                """#)

            case ("POST", "/api/glink/requests/req_1/read"),
                 ("POST", "/api/glink/requests/req_1/unread"),
                 ("DELETE", "/api/glink/account"):
                return jsonResponse(#"{"ok":true}"#)

            case ("POST", "/api/glink/requests/req_1/comments"):
                let body = try req.jsonObject()
                XCTAssertEqual(body["text"] as? String, "Thanks!")
                return jsonResponse(#"""
                {
                  "id": "cmt_2",
                  "text": "Thanks!",
                  "createdAt": "2026-12-07T19:10:00Z",
                  "author": { "kind": "guest" },
                  "images": []
                }
                """#, status: 201)

            case ("POST", "/api/glink/requests/req_1/close"):
                return jsonResponse(#"{"id":"req_1","closed":true}"#)

            case ("POST", "/api/glink/requests/req_1/reopen"):
                return jsonResponse(#"{"id":"req_1","closed":false}"#)

            case ("POST", "/api/glink/verify/start"):
                return jsonResponse(#"{"challengeId":"chl_1","expiresAt":"2026-12-07T20:10:00Z","resendAfterSeconds":60}"#)

            case ("POST", "/api/glink/verify/confirm"):
                let body = try req.jsonObject()
                XCTAssertEqual(body["challengeId"] as? String, "chl_1")
                XCTAssertEqual(body["code"] as? String, "123456")
                return jsonResponse(#"{"verified":true,"email":"user@example.com","emailProof":"prf_abc","expiresAt":"2026-12-08T20:10:00Z"}"#)

            case ("GET", "/api/glink/embed-url"):
                let query = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(query.first(where: { $0.name == "kind" })?.value, "create-request")
                XCTAssertEqual(query.first(where: { $0.name == "theme" })?.value, "dark")
                XCTAssertEqual(query.first(where: { $0.name == "authenticated" })?.value, "1")
                return jsonResponse(#"{"url":"https://glink.so/kitze/supermac/create-request?theme=dark","expiresAt":"2026-12-07T20:20:00Z"}"#)

            default:
                XCTFail("Unexpected request: \(req.method) \(req.url.path)")
                return jsonResponse(#"{"error":"unexpected"}"#, status: 500)
            }
        }

        let client = makeClient(host: host)

        let changelogs = try await client.getChangelogs(limit: 10)
        XCTAssertEqual(changelogs.changelogs.count, 1)
        XCTAssertEqual(changelogs.changelogs[0].version, "2.4.0")
        XCTAssertEqual(changelogs.changelogs[0].entries.first?.emoji, "🚀")

        let seenRes = try await client.markChangelogsSeen(ids: ["chg_1"])
        XCTAssertEqual(seenRes.count, 1)
        let readRes = try await client.markChangelogsRead(ids: ["chg_1"])
        XCTAssertEqual(readRes.count, 1)
        let unreadRes = try await client.markChangelogsUnread(ids: ["chg_1"])
        XCTAssertEqual(unreadRes.count, 1)

        let reqs = try await client.getRequests(status: .open)
        XCTAssertEqual(reqs.requests.first?.lastOwnerActivityKind, .ownerReply)
        XCTAssertEqual(reqs.requests.first?.unreadReason, "owner_reply")

        let created = try await client.createRequest(
            GlinkCreateRequestInput(
                title: "Crash on export",
                content: "Details",
                categoryId: "cat_1",
                imageIds: ["img_1"],
                meta: ["appVersion": .string("1.2.0")]
            )
        )
        XCTAssertEqual(created.id, "req_2")

        let thread = try await client.getRequest(id: "req_1")
        XCTAssertEqual(thread.comments.count, 1)
        XCTAssertEqual(thread.comments[0].author.kind, .owner)
        XCTAssertEqual(thread.events.count, 1)

        let markReadRes = try await client.markRequestRead(id: "req_1")
        XCTAssertTrue(markReadRes.ok)
        let markUnreadRes = try await client.markRequestUnread(id: "req_1")
        XCTAssertTrue(markUnreadRes.ok)

        let comment = try await client.addComment(requestId: "req_1", text: "Thanks!")
        XCTAssertEqual(comment.id, "cmt_2")
        XCTAssertEqual(comment.author.kind, .guest)

        let closeRes = try await client.closeRequest(id: "req_1")
        XCTAssertTrue(closeRes.closed)
        let reopenRes = try await client.reopenRequest(id: "req_1")
        XCTAssertFalse(reopenRes.closed)

        let verifyStart = try await client.startVerify()
        XCTAssertEqual(verifyStart.challengeId, "chl_1")
        let verifyConfirm = try await client.confirmVerify(challengeId: "chl_1", code: "123456")
        XCTAssertEqual(verifyConfirm.emailProof, "prf_abc")

        let embed = try await client.buildEmbedURL(
            GlinkEmbedURLOptions(kind: .createRequest, theme: .dark, authenticated: true)
        )
        XCTAssertEqual(embed.url, "https://glink.so/kitze/supermac/create-request?theme=dark")

        let disconnectRes = try await client.disconnectAccount()
        XCTAssertTrue(disconnectRes.ok)
    }

    // MARK: - 3. Security Invariants: Redirect Refusal, RequestID Validation, URL Validation

    func testRefusesAutomatic3xxRedirectsSoAuthHeadersNeverLeak() async {
        let bffHost = makeHost("bff-redirect")
        let evilHost = makeHost("evil-redirect-target")

        MockHTTPStore.shared.register(hosts: [bffHost]) { _ in
            return (
                302,
                ["Location": "https://\(evilHost)/steal-token"],
                Data()
            )
        }
        MockHTTPStore.shared.register(hosts: [evilHost]) { _ in
            XCTFail("Redirect target host MUST NEVER be contacted")
            return jsonResponse(#"{"ok":true}"#)
        }

        let client = makeClient(
            host: bffHost,
            authHeaders: ["X-ReleaseFlow-License-Key": "SUPER-SECRET-KEY"]
        )

        do {
            _ = try await client.getStatus()
            XCTFail("Expected REDIRECT_REJECTED error")
        } catch let err as GlinkAPIError {
            XCTAssertEqual(err.status, 302)
            XCTAssertEqual(err.code, "REDIRECT_REJECTED")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertTrue(MockHTTPStore.shared.requests(forHost: evilHost).isEmpty)
    }

    func testRequestIDValidationBlocksPathTraversalBeforeNetwork() async {
        let host = makeHost("reqid-validate")
        MockHTTPStore.shared.register(hosts: [host]) { _ in
            XCTFail("Invalid requestID should fail before any HTTP request is made")
            return jsonResponse(#"{"ok":true}"#)
        }

        let client = makeClient(host: host)
        let badIDs = [
            "",
            "../admin",
            "req/123",
            "req?x=1",
            "req#frag",
            "req 1",
            String(repeating: "a", count: 129),
        ]

        for badID in badIDs {
            do {
                _ = try await client.getRequest(id: badID)
                XCTFail("Expected INVALID_REQUEST_ID for \(badID)")
            } catch let err as GlinkAPIError {
                XCTAssertEqual(err.code, "INVALID_REQUEST_ID")
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }

        XCTAssertTrue(MockHTTPStore.shared.requests(forHost: host).isEmpty)
    }

    func testPresignedUploadZeroAuthIsolationAndValidation() async throws {
        let bffHost = makeHost("upload-bff")
        let r2Host = makeHost("r2-storage")

        MockHTTPStore.shared.register(hosts: [bffHost]) { req in
            XCTAssertEqual(req.method, "POST")
            XCTAssertEqual(req.url.path, "/api/glink/uploads")
            XCTAssertEqual(req.header("X-Requested-With"), "glink")
            XCTAssertEqual(req.header("X-ReleaseFlow-License-Key"), "RF-SECRET")
            XCTAssertEqual(req.header("Authorization"), "Bearer glk_desk_secret")

            let body = try req.jsonObject()
            XCTAssertEqual(body["fileName"] as? String, "bug.png")
            XCTAssertEqual(body["fileType"] as? String, "image/png")
            XCTAssertEqual(body["fileSize"] as? Int, 4)

            return jsonResponse("""
            {
              "imageId": "img_99",
              "uploadUrl": "https://\(r2Host)/bucket/opaque-key?sig=123",
              "publicUrl": "https://glink.so/api/images/img_99"
            }
            """)
        }

        MockHTTPStore.shared.register(hosts: [r2Host]) { req in
            XCTAssertEqual(req.method, "PUT")
            XCTAssertEqual(req.header("Content-Type"), "image/png")
            // ZERO auth/session/CSRF headers allowed on presigned PUT!
            XCTAssertNil(req.header("Authorization"))
            XCTAssertNil(req.header("X-ReleaseFlow-License-Key"))
            XCTAssertNil(req.header("X-ReleaseFlow-Activation-Id"))
            XCTAssertNil(req.header("X-Requested-With"))
            XCTAssertNil(req.header("Cookie"))
            XCTAssertEqual(req.body, Data([0x89, 0x50, 0x4E, 0x47]))
            return (200, [:], Data())
        }

        let tokenStore = GlinkMemoryTokenStore(initialToken: "glk_desk_secret")
        let client = makeClient(
            host: bffHost,
            authHeaders: ["X-ReleaseFlow-License-Key": "RF-SECRET"],
            tokenStore: tokenStore
        )

        let uploaded = try await client.uploadFile(
            data: Data([0x89, 0x50, 0x4E, 0x47]),
            fileName: "bug.png",
            mimeType: "image/png"
        )
        XCTAssertEqual(uploaded.imageId, "img_99")
        XCTAssertEqual(uploaded.publicUrl, "https://glink.so/api/images/img_99")
        XCTAssertEqual(MockHTTPStore.shared.requests(forHost: r2Host).count, 1)

        // Reject unsupported MIME
        do {
            _ = try await client.uploadFile(data: Data("hi".utf8), fileName: "doc.pdf", mimeType: "application/pdf")
            XCTFail("Expected INVALID_FILE_TYPE")
        } catch let err as GlinkAPIError {
            XCTAssertEqual(err.code, "INVALID_FILE_TYPE")
        }

        // Reject oversized image (> 10 MiB)
        do {
            let tooBig = Data(count: GlinkUploadConstraints.maxImageBytes + 1)
            _ = try await client.uploadFile(data: tooBig, fileName: "huge.png", mimeType: "image/png")
            XCTFail("Expected FILE_TOO_LARGE")
        } catch let err as GlinkAPIError {
            XCTAssertEqual(err.code, "FILE_TOO_LARGE")
        }
    }

    func testUnsafeUploadAndAuthorizeURLsAreRejected() async {
        let host = makeHost("unsafe-urls")
        MockHTTPStore.shared.register(hosts: [host]) { req in
            switch req.url.path {
            case "/api/glink/uploads":
                return jsonResponse(#"{"imageId":"img_1","uploadUrl":"http://evil.example/upload","publicUrl":"https://glink.so/api/images/img_1"}"#)
            case "/api/glink/desktop/oauth/start":
                return jsonResponse(#"{"authorizeUrl":"javascript:alert(1)","pollToken":"pt_1","expiresAt":"2026-12-08T10:00:00Z"}"#)
            default:
                return jsonResponse(#"{"error":"not found"}"#, status: 404)
            }
        }

        let client = makeClient(host: host)

        do {
            _ = try await client.uploadFile(data: Data([1, 2, 3]), fileName: "a.png", mimeType: "image/png")
            XCTFail("Expected INVALID_UPLOAD_URL")
        } catch let err as GlinkAPIError {
            XCTAssertEqual(err.code, "INVALID_UPLOAD_URL")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await client.startDesktopOAuth()
            XCTFail("Expected INVALID_AUTHORIZE_URL")
        } catch let err as GlinkAPIError {
            XCTAssertEqual(err.code, "INVALID_AUTHORIZE_URL")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // Verify localhost HTTP is permitted
        XCTAssertNoThrow(try GlinkValidator.validateSafeRemoteURL("http://localhost:8080/api/glink"))
        XCTAssertNoThrow(try GlinkValidator.validateSafeRemoteURL("http://127.0.0.1:3000/callback"))
        XCTAssertThrowsError(try GlinkValidator.validateSafeRemoteURL("https://user:pass@glink.so/"))
    }

    // MARK: - 4. GlinkStore: Seen vs. Manual Read & Targeted Per-Item Rollback

    @MainActor
    func testSeenVsManualReadAndTargetedRollback() async throws {
        let host = makeHost("seen-vs-read")
        let failReadFlag = ManagedFlag(false)

        MockHTTPStore.shared.register(hosts: [host]) { req in
            switch (req.method, req.url.path) {
            case ("GET", "/api/glink/status"):
                return jsonResponse(#"""
                {
                  "enabled": true,
                  "emailVerified": true,
                  "canReport": true,
                  "reportingEmail": "user@example.com",
                  "glinkAccount": null,
                  "unreadChangelogs": 2,
                  "unseenChangelogs": 2,
                  "unreadRequests": 1,
                  "totalUnread": 3,
                  "categories": []
                }
                """#)

            case ("GET", "/api/glink/changelogs"):
                return jsonResponse(#"""
                {
                  "changelogs": [
                    {
                      "id": "chg_1",
                      "title": "v2.0",
                      "slug": "v2-0",
                      "version": "2.0.0",
                      "publishedAt": "2026-12-07T18:00:00Z",
                      "url": "https://glink.so/kitze/app/changelog/v2-0",
                      "changes": [],
                      "entries": [],
                      "seen": false,
                      "seenAt": null,
                      "read": false,
                      "readAt": null
                    },
                    {
                      "id": "chg_2",
                      "title": "v1.9",
                      "slug": "v1-9",
                      "version": "1.9.0",
                      "publishedAt": "2026-12-06T18:00:00Z",
                      "url": "https://glink.so/kitze/app/changelog/v1-9",
                      "changes": [],
                      "entries": [],
                      "seen": false,
                      "seenAt": null,
                      "read": false,
                      "readAt": null
                    }
                  ],
                  "unseenCount": 2,
                  "unreadCount": 2
                }
                """#)

            case ("GET", "/api/glink/requests"):
                return jsonResponse(#"""
                {
                  "requests": [
                    {
                      "id": "req_1",
                      "title": "Bug A",
                      "contentPreview": "...",
                      "createdAt": "2026-12-07T18:00:00Z",
                      "updatedAt": "2026-12-07T19:00:00Z",
                      "closed": false,
                      "public": false,
                      "statusLabel": "Open",
                      "statusColor": null,
                      "category": null,
                      "commentCount": 1,
                      "lastCommentAt": "2026-12-07T19:00:00Z",
                      "lastCommentByOwner": true,
                      "lastStatusChangeAt": null,
                      "lastOwnerActivityAt": "2026-12-07T19:00:00Z",
                      "lastOwnerActivityKind": "owner_reply",
                      "claimed": false,
                      "seen": false,
                      "seenAt": null,
                      "read": false,
                      "readAt": null,
                      "unread": true,
                      "unreadReason": "owner_reply"
                    }
                  ],
                  "unreadCount": 1
                }
                """#)

            case ("POST", "/api/glink/changelogs/seen"):
                return jsonResponse(#"{"ok":true,"count":2}"#)

            case ("POST", "/api/glink/changelogs/read"):
                if failReadFlag.get() {
                    return jsonResponse(#"{"error":"Server busy","code":"TEMP_FAIL"}"#, status: 500)
                }
                return jsonResponse(#"{"ok":true,"count":1}"#)

            case ("POST", "/api/glink/changelogs/unread"):
                return jsonResponse(#"{"ok":true,"count":1}"#)

            case ("POST", "/api/glink/requests/req_1/read"):
                if failReadFlag.get() {
                    return jsonResponse(#"{"error":"Failed","code":"FAIL"}"#, status: 500)
                }
                return jsonResponse(#"{"ok":true}"#)

            case ("POST", "/api/glink/requests/req_1/unread"):
                return jsonResponse(#"{"ok":true}"#)

            default:
                return jsonResponse(#"{"error":"not found"}"#, status: 404)
            }
        }

        let store = GlinkStore(client: makeClient(host: host))
        _ = await store.refreshStatus()
        _ = await store.loadChangelogs()
        _ = await store.loadRequests()

        XCTAssertEqual(store.totalUnread, 3)
        XCTAssertEqual(store.unreadChangelogs, 2)
        XCTAssertEqual(store.unseenChangelogs, 2)

        // 1) Mark changelogs SEEN only -> red badge MUST NOT drop!
        await store.markChangelogsSeen()
        XCTAssertTrue(store.changelogs.allSatisfy(\.seen))
        XCTAssertTrue(store.changelogs.allSatisfy { !$0.read })
        XCTAssertEqual(store.unseenChangelogs, 0)
        XCTAssertEqual(store.unreadChangelogs, 2)
        XCTAssertEqual(store.totalUnread, 3)

        // 2) Explicitly mark chg_1 read -> drops unread by 1
        await store.markChangelogsRead(ids: ["chg_1"])
        XCTAssertTrue(store.changelogs[0].read)
        XCTAssertFalse(store.changelogs[1].read)
        XCTAssertEqual(store.unreadChangelogs, 1)
        XCTAssertEqual(store.totalUnread, 2)

        // 3) Targeted rollback when marking chg_2 read fails -> chg_1 MUST STAY read!
        failReadFlag.set(true)
        await store.markChangelogsRead(ids: ["chg_2"])
        XCTAssertTrue(store.changelogs[0].read, "Targeted rollback must not clobber chg_1")
        XCTAssertFalse(store.changelogs[1].read, "chg_2 must roll back to unread")
        XCTAssertEqual(store.unreadChangelogs, 1)
        XCTAssertEqual(store.totalUnread, 2)

        // 4) Request markRead failure rolls back cleanly
        await store.markRequestRead(id: "req_1")
        XCTAssertTrue(store.requests[0].unread)
        XCTAssertEqual(store.unreadRequests, 1)
        XCTAssertEqual(store.totalUnread, 2)

        // 5) Succeed marking request read & then unread
        failReadFlag.set(false)
        await store.markRequestRead(id: "req_1")
        XCTAssertFalse(store.requests[0].unread)
        XCTAssertEqual(store.unreadRequests, 0)
        XCTAssertEqual(store.totalUnread, 1)

        await store.markRequestUnread(id: "req_1")
        XCTAssertTrue(store.requests[0].unread)
        XCTAssertEqual(store.unreadRequests, 1)
        XCTAssertEqual(store.totalUnread, 2)

        await store.markChangelogsUnread(ids: ["chg_1"])
        XCTAssertFalse(store.changelogs[0].read)
        XCTAssertEqual(store.unreadChangelogs, 2)
        XCTAssertEqual(store.totalUnread, 3)
    }

    // MARK: - 5. Desktop OTP Sign-In & Revocation

    @MainActor
    func testDesktopOTPSignInPersistsTokenAndRevokesOnSignOut() async throws {
        let host = makeHost("desktop-otp")
        MockHTTPStore.shared.register(hosts: [host]) { req in
            switch (req.method, req.url.path) {
            case ("GET", "/api/glink/status"):
                if req.header("Authorization") == "Bearer glk_desk_token_123" {
                    return jsonResponse(#"""
                    {
                      "enabled": true,
                      "emailVerified": true,
                      "canReport": true,
                      "reportingEmail": "free@example.com",
                      "glinkAccount": null,
                      "unreadChangelogs": 0,
                      "unseenChangelogs": 0,
                      "unreadRequests": 0,
                      "totalUnread": 0,
                      "categories": []
                    }
                    """#)
                }
                return jsonResponse(#"{"error":"Authentication required","code":"UNAUTHORIZED"}"#, status: 401)

            case ("POST", "/api/glink/desktop/auth/start"):
                let body = try req.jsonObject()
                XCTAssertEqual(body["email"] as? String, "free@example.com")
                XCTAssertEqual(body["deviceName"] as? String, "Mac Studio Test")
                XCTAssertNil(req.header("Authorization"))
                return jsonResponse(#"{"challengeId":"desk_chl_1","expiresAt":"2026-12-08T10:00:00Z","resendAfterSeconds":60}"#)

            case ("POST", "/api/glink/desktop/auth/confirm"):
                let body = try req.jsonObject()
                XCTAssertEqual(body["challengeId"] as? String, "desk_chl_1")
                XCTAssertEqual(body["code"] as? String, "654321")
                return jsonResponse(#"{"token":"glk_desk_token_123","expiresAt":"2027-01-07T10:00:00Z","email":"free@example.com","ownerId":"desk:abc123"}"#)

            case ("DELETE", "/api/glink/desktop/auth"):
                XCTAssertEqual(req.header("Authorization"), "Bearer glk_desk_token_123")
                return jsonResponse(#"{"ok":true}"#)

            default:
                return jsonResponse(#"{"error":"unexpected"}"#, status: 404)
            }
        }

        let tokenStore = GlinkMemoryTokenStore()
        let store = GlinkStore(client: makeClient(host: host, tokenStore: tokenStore))

        // Initial unauthenticated status triggers needsDesktopAuth
        _ = await store.refreshStatus()
        XCTAssertTrue(store.needsDesktopAuth)
        XCTAssertFalse(store.hasDesktopSession)

        // Start & confirm OTP
        let start = try await store.startDesktopAuth(email: "free@example.com")
        XCTAssertEqual(start.challengeId, "desk_chl_1")

        let session = try await store.confirmDesktopAuth(
            challengeId: start.challengeId,
            email: "free@example.com",
            code: "654321"
        )
        XCTAssertEqual(session.token, "glk_desk_token_123")
        let savedToken = try await tokenStore.loadToken()
        XCTAssertEqual(savedToken, "glk_desk_token_123")
        XCTAssertFalse(store.needsDesktopAuth)
        XCTAssertTrue(store.hasDesktopSession)
        XCTAssertEqual(store.status?.reportingEmail, "free@example.com")

        // Sign out revokes & deletes token
        try await store.signOutDesktop()
        let afterSignOutToken = try await tokenStore.loadToken()
        XCTAssertNil(afterSignOutToken)
        XCTAssertFalse(store.hasDesktopSession)
        XCTAssertTrue(store.needsDesktopAuth)
    }

    // MARK: - 6. System-Browser Desktop OAuth Start + Poll with X-Glink-Poll-Token

    @MainActor
    func testSystemBrowserOAuthStartAndPollUsesPollTokenHeader() async throws {
        let host = makeHost("desktop-oauth")
        let pollCounter = ManagedCounter()
        let openedURLs = ManagedURLRecorder()

        MockHTTPStore.shared.register(hosts: [host]) { req in
            switch (req.method, req.url.path) {
            case ("POST", "/api/glink/desktop/oauth/start"):
                let body = try req.jsonObject()
                XCTAssertEqual(body["deepLinkScheme"] as? String, "supermac")
                return jsonResponse(#"""
                {
                  "authorizeUrl": "https://glink.so/api/external/oauth/authorize?state=xyz",
                  "pollToken": "poll_secret_tok",
                  "expiresAt": "2099-01-01T00:00:00Z"
                }
                """#)

            case ("GET", "/api/glink/desktop/oauth/poll"):
                // Poll token MUST be in X-Glink-Poll-Token header, NEVER in URL query string!
                XCTAssertEqual(req.header("X-Glink-Poll-Token"), "poll_secret_tok")
                XCTAssertNil(URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems)
                let attempt = pollCounter.increment()
                if attempt == 1 {
                    return jsonResponse(#"{"status":"pending"}"#)
                }
                return jsonResponse(#"""
                {
                  "status": "completed",
                  "account": {
                    "id": "usr_glink_1",
                    "name": "Kitze",
                    "username": "kitze",
                    "email": "kitze@example.com",
                    "avatarUrl": "https://glink.so/kitze.png",
                    "linkedAt": "2026-12-08T07:00:00Z"
                  }
                }
                """#)

            case ("GET", "/api/glink/status"):
                return jsonResponse(#"""
                {
                  "enabled": true,
                  "emailVerified": true,
                  "canReport": true,
                  "reportingEmail": "kitze@example.com",
                  "glinkAccount": {
                    "id": "usr_glink_1",
                    "name": "Kitze",
                    "username": "kitze",
                    "email": "kitze@example.com",
                    "avatarUrl": "https://glink.so/kitze.png",
                    "linkedAt": "2026-12-08T07:00:00Z"
                  },
                  "unreadChangelogs": 0,
                  "unseenChangelogs": 0,
                  "unreadRequests": 0,
                  "totalUnread": 0,
                  "categories": []
                }
                """#)

            default:
                return jsonResponse(#"{"error":"unexpected"}"#, status: 404)
            }
        }

        let client = makeClient(
            host: host,
            openExternalURL: { url in
                openedURLs.append(url)
            }
        )
        let store = GlinkStore(client: client)

        let account = try await store.connectGlinkAccount(
            pollInterval: .milliseconds(10),
            timeout: .seconds(5)
        )

        XCTAssertEqual(account.username, "kitze")
        XCTAssertEqual(store.status?.glinkAccount?.username, "kitze")
        XCTAssertFalse(store.oauthInProgress)
        XCTAssertEqual(
            openedURLs.all().map(\.absoluteString),
            ["https://glink.so/api/external/oauth/authorize?state=xyz"]
        )
        XCTAssertEqual(pollCounter.value(), 2)
    }

    // MARK: - 7. 2-Way Claim Handshake Preview, Confirm & Email Mismatch

    @MainActor
    func testTwoWayClaimPreviewConfirmAndEmailMismatch() async throws {
        let host = makeHost("claim-handshake")
        MockHTTPStore.shared.register(hosts: [host]) { req in
            switch (req.method, req.url.path) {
            case ("GET", "/api/glink/requests"):
                return jsonResponse(#"""
                {
                  "requests": [
                    {
                      "id": "req_1",
                      "title": "Mine",
                      "contentPreview": "...",
                      "createdAt": "2026-12-07T18:00:00Z",
                      "updatedAt": "2026-12-07T18:00:00Z",
                      "closed": false,
                      "public": false,
                      "statusLabel": "Open",
                      "claimed": false,
                      "seen": true,
                      "read": true,
                      "unread": false
                    },
                    {
                      "id": "req_2",
                      "title": "Not mine",
                      "contentPreview": "...",
                      "createdAt": "2026-12-07T18:00:00Z",
                      "updatedAt": "2026-12-07T18:00:00Z",
                      "closed": false,
                      "public": false,
                      "statusLabel": "Open",
                      "claimed": false,
                      "seen": true,
                      "read": true,
                      "unread": false
                    }
                  ],
                  "unreadCount": 0
                }
                """#)

            case ("POST", "/api/glink/account/claim-handoff"):
                return jsonResponse(#"""
                {
                  "handoffToken": "hnd_123",
                  "claimUrl": "https://glink.so/claim?token=hnd_123",
                  "expiresAt": "2026-12-08T10:00:00Z",
                  "email": "user@example.com",
                  "claimableCount": 2,
                  "requests": [
                    { "id": "req_1", "title": "Mine", "createdAt": "2026-12-07T18:00:00Z", "category": { "id": "cat_1", "name": "Bug" }, "sourceApp": "supermac" },
                    { "id": "req_2", "title": "Not mine", "createdAt": "2026-12-07T18:00:00Z", "category": null, "sourceApp": "supermac" }
                  ]
                }
                """#)

            case ("POST", "/api/glink/account/claim/preview"):
                let body = try req.jsonObject()
                if body["handoffToken"] as? String == "hnd_mismatch" {
                    return jsonResponse(#"{"error":"Linked Glink account email does not match.","code":"EMAIL_MISMATCH"}"#, status: 409)
                }
                XCTAssertEqual(body["handoffToken"] as? String, "hnd_123")
                return jsonResponse(#"""
                {
                  "email": "user@example.com",
                  "sourceApp": "supermac",
                  "projectName": "Supermac",
                  "expiresAt": "2026-12-08T10:00:00Z",
                  "requests": [
                    { "id": "req_1", "title": "Mine", "createdAt": "2026-12-07T18:00:00Z", "category": { "id": "cat_1", "name": "Bug" }, "sourceApp": "supermac" },
                    { "id": "req_2", "title": "Not mine", "createdAt": "2026-12-07T18:00:00Z", "category": null, "sourceApp": "supermac" }
                  ]
                }
                """#)

            case ("POST", "/api/glink/account/claim/confirm"):
                let body = try req.jsonObject()
                XCTAssertEqual(body["handoffToken"] as? String, "hnd_123")
                XCTAssertEqual(body["requestIds"] as? [String], ["req_1"])
                XCTAssertEqual(body["dismissIds"] as? [String], ["req_2"])
                return jsonResponse(#"""
                {
                  "claimedCount": 1,
                  "dismissedCount": 1,
                  "claimedIds": ["req_1"],
                  "dismissedIds": ["req_2"]
                }
                """#)

            default:
                return jsonResponse(#"{"error":"unexpected"}"#, status: 404)
            }
        }

        let store = GlinkStore(client: makeClient(host: host))
        _ = await store.loadRequests()

        // EMAIL_MISMATCH (409)
        do {
            _ = try await store.previewClaim(handoffToken: "hnd_mismatch")
            XCTFail("Expected EMAIL_MISMATCH")
        } catch let err as GlinkAPIError {
            XCTAssertTrue(err.isEmailMismatch)
        }

        // Handoff -> Preview -> Confirm
        let handoff = try await store.startClaimHandoff()
        XCTAssertEqual(handoff.claimableCount, 2)

        let preview = try await store.previewClaim(handoffToken: handoff.handoffToken)
        XCTAssertEqual(preview.projectName, "Supermac")
        XCTAssertEqual(preview.requests.count, 2)

        let confirmed = try await store.confirmClaim(
            handoffToken: handoff.handoffToken,
            requestIds: ["req_1"],
            dismissIds: ["req_2"]
        )
        XCTAssertEqual(confirmed.claimedCount, 1)
        XCTAssertEqual(confirmed.dismissedCount, 1)
        XCTAssertEqual(store.requests.map(\.id), ["req_1"])
        XCTAssertTrue(store.requests[0].claimed)
    }

    // MARK: - 8. Store Thread Lifecycle, OAuth Failure & SwiftUI View Smoke Test

    @MainActor
    func testStoreOpenThreadDoesNotAutoMarkReadAndReplyClearsUnread() async throws {
        let host = makeHost("store-thread")
        MockHTTPStore.shared.register(hosts: [host]) { req in
            switch (req.method, req.url.path) {
            case ("GET", "/api/glink/status"):
                return jsonResponse(#"""
                {
                  "enabled": true,
                  "emailVerified": true,
                  "canReport": true,
                  "reportingEmail": "user@example.com",
                  "glinkAccount": null,
                  "unreadChangelogs": 0,
                  "unseenChangelogs": 0,
                  "unreadRequests": 1,
                  "totalUnread": 1,
                  "categories": [{ "id": "cat_1", "name": "Bug" }]
                }
                """#)

            case ("GET", "/api/glink/requests"):
                return jsonResponse(#"""
                {
                  "requests": [
                    {
                      "id": "req_1",
                      "title": "Slow launch",
                      "contentPreview": "Takes 5s",
                      "createdAt": "2026-12-07T18:00:00Z",
                      "updatedAt": "2026-12-07T19:00:00Z",
                      "closed": false,
                      "public": false,
                      "statusLabel": "Open",
                      "commentCount": 1,
                      "claimed": false,
                      "seen": false,
                      "read": false,
                      "unread": true,
                      "unreadReason": "owner_reply"
                    }
                  ],
                  "unreadCount": 1
                }
                """#)

            case ("GET", "/api/glink/requests/req_1"):
                return jsonResponse(#"""
                {
                  "id": "req_1",
                  "title": "Slow launch",
                  "content": "Takes 5s on cold start",
                  "createdAt": "2026-12-07T18:00:00Z",
                  "updatedAt": "2026-12-07T19:00:00Z",
                  "closed": false,
                  "public": false,
                  "statusLabel": "Open",
                  "claimed": false,
                  "images": [],
                  "events": [],
                  "comments": [
                    {
                      "id": "cmt_1",
                      "text": "Can you share logs?",
                      "createdAt": "2026-12-07T19:00:00Z",
                      "author": { "kind": "owner", "name": "Kitze" },
                      "images": []
                    }
                  ],
                  "seen": true,
                  "seenAt": "2026-12-07T19:05:00Z",
                  "read": false,
                  "readAt": null,
                  "unread": true,
                  "unreadReason": "owner_reply"
                }
                """#)

            case ("POST", "/api/glink/requests/req_1/comments"):
                return jsonResponse(#"""
                {
                  "id": "cmt_2",
                  "text": "Attached logs",
                  "createdAt": "2026-12-07T19:15:00Z",
                  "author": { "kind": "guest" },
                  "images": []
                }
                """#, status: 201)

            case ("POST", "/api/glink/requests/req_1/close"):
                return jsonResponse(#"{"id":"req_1","closed":true}"#)

            case ("POST", "/api/glink/requests"):
                return jsonResponse(#"""
                {
                  "id": "req_new",
                  "title": "New report",
                  "content": "Details here",
                  "createdAt": "2026-12-07T20:00:00Z",
                  "updatedAt": "2026-12-07T20:00:00Z",
                  "public": false,
                  "approved": false,
                  "closed": false,
                  "locked": false,
                  "deletedAt": null,
                  "projectId": "proj_1",
                  "requestCategoryId": "cat_1",
                  "roadmapEntryId": null,
                  "category": { "id": "cat_1", "name": "Bug" },
                  "statusLabel": "Open",
                  "claimed": false
                }
                """#, status: 201)

            default:
                return jsonResponse(#"{"error":"unexpected"}"#, status: 404)
            }
        }

        let store = GlinkStore(client: makeClient(host: host))
        _ = await store.refreshStatus()
        _ = await store.loadRequests()

        // Opening thread marks seen ONLY, NOT read!
        let thread = await store.openThread(id: "req_1")
        XCTAssertNotNil(thread)
        XCTAssertTrue(store.requests[0].seen)
        XCTAssertTrue(store.requests[0].unread)
        XCTAssertEqual(store.unreadRequests, 1)

        // Replying marks request read and appends comment
        _ = try await store.replyToThread(requestId: "req_1", text: "Attached logs")
        XCTAssertFalse(store.requests[0].unread)
        XCTAssertEqual(store.unreadRequests, 0)
        XCTAssertEqual(store.activeThread?.comments.count, 2)

        // Toggle closed updates list and activeThread
        _ = try await store.toggleClosed(requestId: "req_1")
        XCTAssertTrue(store.requests[0].closed)
        XCTAssertTrue(store.activeThread?.closed == true)

        // Submit report prepends new request as read
        let created = try await store.submitReport(title: "New report", content: "Details here", categoryId: "cat_1")
        XCTAssertEqual(created.id, "req_new")
        XCTAssertEqual(store.requests.first?.id, "req_new")
        XCTAssertFalse(store.requests.first?.unread ?? true)

        // Verify all public SwiftUI views initialize cleanly on MainActor
        _ = GlinkBellButton(store: store)
        _ = GlinkNotificationsPopover(store: store)
        _ = GlinkReportSheet(store: store)
        _ = GlinkClaimSheet(store: store)
        if let active = store.activeThread {
            _ = GlinkThreadView(store: store, thread: active)
        }
    }

    @MainActor
    func testSystemBrowserOAuthFailureSurfacesError() async {
        let host = makeHost("oauth-fail")
        MockHTTPStore.shared.register(hosts: [host]) { req in
            switch (req.method, req.url.path) {
            case ("POST", "/api/glink/desktop/oauth/start"):
                return jsonResponse(#"{"authorizeUrl":"https://glink.so/api/external/oauth/authorize?state=abc","pollToken":"pt_fail","expiresAt":"2099-01-01T00:00:00Z"}"#)
            case ("GET", "/api/glink/desktop/oauth/poll"):
                return jsonResponse(#"{"status":"failed","error":"User denied access"}"#)
            default:
                return jsonResponse(#"{"error":"not found"}"#, status: 404)
            }
        }

        let store = GlinkStore(client: makeClient(host: host, openExternalURL: { _ in }))

        do {
            _ = try await store.connectGlinkAccount(pollInterval: .milliseconds(5), timeout: .seconds(2))
            XCTFail("Expected OAUTH_FAILED")
        } catch let err as GlinkAPIError {
            XCTAssertEqual(err.code, "OAUTH_FAILED")
            XCTAssertEqual(err.message, "User denied access")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertFalse(store.oauthInProgress)
    }

    // MARK: - 9. Security & Reliability Polish Tests (H2, H3, H4, M1, M2, M3, M4, M8, M9)

    func testDefaultKeychainServiceAndDataProtectionDefaults() {
        let defaultService = GlinkConfiguration.defaultKeychainService()
        XCTAssertTrue(defaultService.hasSuffix(".glink"))
        XCTAssertNotEqual(defaultService, "so.glink.kit")

        let defaultStore = GlinkKeychainTokenStore()
        XCTAssertEqual(defaultStore.service, defaultService)
        XCTAssertFalse(defaultStore.useDataProtectionKeychain)

        let dpStore = GlinkKeychainTokenStore(service: "com.example.app.glink", useDataProtectionKeychain: true)
        XCTAssertTrue(dpStore.useDataProtectionKeychain)
    }

    func testMacOSKeychainRoundTripNeverFailsWithErrSecParam() async throws {
        let uniqueService = "so.glink.kit.test.\(UUID().uuidString.lowercased())"
        let keychainStore = GlinkKeychainTokenStore(service: uniqueService, account: "test-session")

        do {
            try await keychainStore.deleteToken()
            let initial = try await keychainStore.loadToken()
            XCTAssertNil(initial)

            try await keychainStore.saveToken("  glk_desk_kc_1  ")
            let loaded1 = try await keychainStore.loadToken()
            XCTAssertEqual(loaded1, "glk_desk_kc_1")

            // Update existing item (SecItemUpdate path)
            try await keychainStore.saveToken("glk_desk_kc_2")
            let loaded2 = try await keychainStore.loadToken()
            XCTAssertEqual(loaded2, "glk_desk_kc_2")

            try await keychainStore.deleteToken()
            let afterDelete = try await keychainStore.loadToken()
            XCTAssertNil(afterDelete)
        } catch let kcError as GlinkKeychainError {
            // H2: Must NEVER fail with errSecParam (-50) on unsigned/ad-hoc macOS builds!
            XCTAssertNotEqual(kcError.status, errSecParam, "Keychain failed with errSecParam (-50)")
            if kcError.status == errSecInteractionNotAllowed || kcError.status == errSecAuthFailed {
                throw XCTSkip("Headless macOS Keychain is locked (\(kcError.status))")
            }
            throw kcError
        }
    }

    @MainActor
    func testOverlappingConnectGlinkAccountGenerationPreventsStateClobber() async throws {
        let host = makeHost("oauth-gen")
        let startCount = ManagedCounter()
        let secondPollCount = ManagedCounter()

        MockHTTPStore.shared.register(hosts: [host]) { req in
            switch (req.method, req.url.path) {
            case ("POST", "/api/glink/desktop/oauth/start"):
                let n = startCount.increment()
                return jsonResponse("""
                {
                  "authorizeUrl": "https://glink.so/api/external/oauth/authorize?attempt=\(n)",
                  "pollToken": "pt_attempt_\(n)",
                  "expiresAt": "2099-01-01T00:00:00Z"
                }
                """)

            case ("GET", "/api/glink/desktop/oauth/poll"):
                let token = req.header("X-Glink-Poll-Token") ?? ""
                if token == "pt_attempt_1" {
                    return jsonResponse(#"{"status":"pending"}"#)
                }
                let attempt = secondPollCount.increment()
                if attempt < 3 {
                    return jsonResponse(#"{"status":"pending"}"#)
                }
                return jsonResponse(#"""
                {
                  "status": "completed",
                  "account": {
                    "id": "u_gen_2",
                    "name": "Second Attempt",
                    "username": "second",
                    "email": "second@example.com",
                    "avatarUrl": null,
                    "linkedAt": "2026-12-08T08:00:00Z"
                  }
                }
                """#)

            case ("GET", "/api/glink/status"):
                return jsonResponse(#"""
                {
                  "enabled": true,
                  "emailVerified": true,
                  "canReport": true,
                  "reportingEmail": "second@example.com",
                  "glinkAccount": {
                    "id": "u_gen_2",
                    "name": "Second Attempt",
                    "username": "second",
                    "email": "second@example.com"
                  },
                  "unreadChangelogs": 0,
                  "unseenChangelogs": 0,
                  "unreadRequests": 0,
                  "totalUnread": 0,
                  "categories": []
                }
                """#)

            default:
                return jsonResponse(#"{"error":"unexpected"}"#, status: 404)
            }
        }

        let store = GlinkStore(client: makeClient(host: host, openExternalURL: { _ in }))

        // Start overlapping attempt A
        let taskA = Task<GlinkAccountProfile, Error> { @MainActor in
            try await store.connectGlinkAccount(pollInterval: .milliseconds(40), timeout: .seconds(5))
        }

        // Wait until attempt A is active
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertTrue(store.oauthInProgress)

        // Start attempt B while A is still awaiting
        let taskB = Task<GlinkAccountProfile, Error> { @MainActor in
            try await store.connectGlinkAccount(pollInterval: .milliseconds(40), timeout: .seconds(5))
        }

        // Wait for A to finish cancelling and run its defer block
        do {
            _ = try await taskA.value
            XCTFail("Expected taskA to be cancelled")
        } catch is CancellationError {
            // Expected
        }

        // Attempt B MUST still show oauthInProgress == true (A's defer MUST NOT clobber B!)
        XCTAssertTrue(store.oauthInProgress)
        XCTAssertNil(store.errorMessage)

        let account = try await taskB.value
        XCTAssertEqual(account.username, "second")
        XCTAssertFalse(store.oauthInProgress)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testConnectGlinkAccountURLErrorCancelledDoesNotSetErrorMessage() async {
        let host = makeHost("oauth-url-cancel")
        MockHTTPStore.shared.register(hosts: [host]) { req in
            switch (req.method, req.url.path) {
            case ("POST", "/api/glink/desktop/oauth/start"):
                return jsonResponse(#"{"authorizeUrl":"https://glink.so/api/external/oauth/authorize?state=c","pollToken":"pt_cancel","expiresAt":"2099-01-01T00:00:00Z"}"#)
            case ("GET", "/api/glink/desktop/oauth/poll"):
                throw URLError(.cancelled)
            default:
                return jsonResponse(#"{"error":"not found"}"#, status: 404)
            }
        }

        let store = GlinkStore(client: makeClient(host: host, openExternalURL: { _ in }))

        do {
            _ = try await store.connectGlinkAccount(pollInterval: .milliseconds(5), timeout: .seconds(2))
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Expected CancellationError, got: \(error)")
        }

        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.oauthInProgress)
    }

    func testSignOutDesktopForcesStoredTokenOverProviderAuthAndRetainsTokenOnServerError() async throws {
        let host = makeHost("signout-forced")
        let responseStatus = ManagedCounter()

        MockHTTPStore.shared.register(hosts: [host]) { req in
            if req.method == "DELETE" && req.url.path == "/api/glink/desktop/auth" {
                // M1: Must send stored glk_desk_ token (trimmed), NEVER provider's Sizzy JWT!
                XCTAssertEqual(req.header("Authorization"), "Bearer glk_desk_forced_1")
                let step = responseStatus.increment()
                if step == 1 {
                    return jsonResponse(#"{"error":"Transient failure"}"#, status: 500)
                }
                if step == 2 {
                    return jsonResponse(#"{"error":"Token expired"}"#, status: 401)
                }
                return (204, [:], Data())
            }
            if req.method == "GET" && req.url.path == "/api/glink/status" {
                XCTAssertEqual(req.header("Authorization"), "Bearer glk_desk_trimmed")
                return jsonResponse(#"""
                {
                  "enabled": true,
                  "emailVerified": true,
                  "canReport": true,
                  "reportingEmail": "trim@example.com",
                  "unreadChangelogs": 0,
                  "unseenChangelogs": 0,
                  "unreadRequests": 0,
                  "totalUnread": 0,
                  "categories": []
                }
                """#)
            }
            return jsonResponse(#"{"error":"unexpected"}"#, status: 404)
        }

        // 1. Custom token store returning untrimmed token + Sizzy-style Authorization header provider
        let rawTokenStore = RawUntrimmedTokenStore(token: "  glk_desk_forced_1 \n")
        let config = try GlinkConfiguration(
            baseURL: URL(string: "https://\(host)/api/glink")!,
            authHeadersProvider: { ["Authorization": "Bearer sizzy_jwt_should_not_be_sent_on_signout"] },
            tokenStore: rawTokenStore,
            urlSession: makeMockURLSession()
        )
        let client = GlinkClient(configuration: config)

        // 500 -> rethrow and KEEP local token so user can retry
        do {
            _ = try await client.signOutDesktop()
            XCTFail("Expected 500 error")
        } catch let err as GlinkAPIError {
            XCTAssertEqual(err.status, 500)
        }
        let retained = try await rawTokenStore.loadToken()
        XCTAssertNotNil(retained)

        // 401 -> clear local token and succeed with ok: true
        let res401 = try await client.signOutDesktop()
        XCTAssertTrue(res401.ok)
        let clearedAfter401 = try await rawTokenStore.loadToken()
        XCTAssertNil(clearedAfter401)

        // 204 -> clear local token and succeed with ok: true (M2)
        try await rawTokenStore.saveToken("glk_desk_forced_1")
        let res204 = try await client.signOutDesktop()
        XCTAssertTrue(res204.ok)
        let clearedAfter204 = try await rawTokenStore.loadToken()
        XCTAssertNil(clearedAfter204)

        // Trimmed token on regular BFF reads when authHeadersProvider is nil
        let trimStore = RawUntrimmedTokenStore(token: "  glk_desk_trimmed\t")
        let trimConfig = try GlinkConfiguration(
            baseURL: URL(string: "https://\(host)/api/glink")!,
            tokenStore: trimStore,
            urlSession: makeMockURLSession()
        )
        let trimClient = GlinkClient(configuration: trimConfig)
        let status = try await trimClient.getStatus()
        XCTAssertEqual(status.reportingEmail, "trim@example.com")
    }

    func test204AndEmptyBodyDecodeAsGlinkOkResponse() async throws {
        let host = makeHost("empty-204")
        MockHTTPStore.shared.register(hosts: [host]) { req in
            switch (req.method, req.url.path) {
            case ("DELETE", "/api/glink/account"):
                return (204, [:], Data())
            case ("POST", "/api/glink/requests/req_1/read"):
                return (200, [:], Data())
            default:
                return jsonResponse(#"{"error":"unexpected"}"#, status: 404)
            }
        }

        let client = makeClient(host: host)
        let disconnect = try await client.disconnectAccount()
        XCTAssertTrue(disconnect.ok)

        let markRead = try await client.markRequestRead(id: "req_1")
        XCTAssertTrue(markRead.ok)
    }

    @MainActor
    func testUnknownOAuthPollStatusTreatedAsPendingUntilCompleted() async throws {
        let decoded = try GlinkJSONCoding.makeDecoder().decode(
            GlinkDesktopOAuthPoll.self,
            from: Data(#"{"status":"rate_limited"}"#.utf8)
        )
        XCTAssertEqual(decoded.status, .unknown("rate_limited"))
        XCTAssertEqual(decoded.status.rawValue, "rate_limited")

        let host = makeHost("oauth-unknown-status")
        let polls = ManagedCounter()
        MockHTTPStore.shared.register(hosts: [host]) { req in
            switch (req.method, req.url.path) {
            case ("POST", "/api/glink/desktop/oauth/start"):
                return jsonResponse(#"{"authorizeUrl":"https://glink.so/api/external/oauth/authorize?s=u","pollToken":"pt_u","expiresAt":"2099-01-01T00:00:00Z"}"#)
            case ("GET", "/api/glink/desktop/oauth/poll"):
                let n = polls.increment()
                if n == 1 {
                    return jsonResponse(#"{"status":"slow_down"}"#)
                }
                return jsonResponse(#"""
                {
                  "status": "completed",
                  "account": {
                    "id": "u_unk_1",
                    "name": "Pat",
                    "username": "pat",
                    "email": "pat@example.com"
                  }
                }
                """#)
            case ("GET", "/api/glink/status"):
                return jsonResponse(#"""
                {
                  "enabled": true,
                  "emailVerified": true,
                  "canReport": true,
                  "reportingEmail": "pat@example.com",
                  "glinkAccount": {
                    "id": "u_unk_1",
                    "name": "Pat",
                    "username": "pat",
                    "email": "pat@example.com"
                  },
                  "unreadChangelogs": 0,
                  "unseenChangelogs": 0,
                  "unreadRequests": 0,
                  "totalUnread": 0,
                  "categories": []
                }
                """#)
            default:
                return jsonResponse(#"{"error":"unexpected"}"#, status: 404)
            }
        }

        let store = GlinkStore(client: makeClient(host: host, openExternalURL: { _ in }))
        let account = try await store.connectGlinkAccount(pollInterval: .milliseconds(5), timeout: .seconds(2))
        XCTAssertEqual(account.username, "pat")
        XCTAssertEqual(polls.value(), 2)
    }

    func testBaseURLRejectsQueryOrFragmentAndReleaseFlowRejectsPathTraversal() {
        // M8: query or fragment in baseURL
        XCTAssertThrowsError(
            try GlinkConfiguration(baseURL: URL(string: "https://releaseflow.net/api/glink/kitze/app?x=1")!)
        ) { error in
            XCTAssertEqual((error as? GlinkAPIError)?.code, "INVALID_BASE_URL")
        }

        XCTAssertThrowsError(
            try GlinkConfiguration(baseURL: URL(string: "https://releaseflow.net/api/glink/kitze/app#frag")!)
        ) { error in
            XCTAssertEqual((error as? GlinkAPIError)?.code, "INVALID_BASE_URL")
        }

        XCTAssertThrowsError(
            try GlinkConfiguration(baseURL: URL(string: "http://insecure.example.com/api/glink")!)
        ) { error in
            XCTAssertEqual((error as? GlinkAPIError)?.code, "INVALID_BASE_URL")
        }

        // M9: path traversal or invalid chars in releaseFlow(username:slug:)
        let badSegments = ["", "../admin", "a/b", "foo?bar", "foo#bar", "with space", String(repeating: "a", count: 65)]
        for bad in badSegments {
            XCTAssertThrowsError(
                try GlinkConfiguration.releaseFlow(
                    username: bad,
                    slug: "valid-app_1",
                    licenseKeyProvider: { nil },
                    activationIDProvider: { nil }
                ),
                "Expected invalid username '\(bad)' to throw"
            ) { error in
                XCTAssertEqual((error as? GlinkAPIError)?.code, "INVALID_PATH_SEGMENT")
            }

            XCTAssertThrowsError(
                try GlinkConfiguration.releaseFlow(
                    username: "valid_user-1",
                    slug: bad,
                    licenseKeyProvider: { nil },
                    activationIDProvider: { nil }
                ),
                "Expected invalid slug '\(bad)' to throw"
            ) { error in
                XCTAssertEqual((error as? GlinkAPIError)?.code, "INVALID_PATH_SEGMENT")
            }
        }
    }
}

private actor RawUntrimmedTokenStore: GlinkTokenStorage {
    private var token: String?

    init(token: String?) {
        self.token = token
    }

    func loadToken() async throws -> String? {
        token
    }

    func saveToken(_ token: String) async throws {
        self.token = token
    }

    func deleteToken() async throws {
        self.token = nil
    }
}

// MARK: - Test Thread-Safe Helpers

private final class ManagedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ initial: Bool) {
        self.value = initial
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ next: Bool) {
        lock.lock()
        defer { lock.unlock() }
        value = next
    }
}

private final class ManagedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int = 0

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    func value() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private final class ManagedURLRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        urls.append(url)
    }

    func all() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}
