import CryptoKit
import Foundation
import Security
import XCTest
@testable import GlinkCore
@testable import GlinkKit

private struct IntakeFixture {
    let host = "\(UUID().uuidString.lowercased()).test.glink.local"
    let storage = GlinkMemoryTokenStore()

    func config(version: String = "15.0.0", channel: String = "stable") throws -> GlinkConfiguration {
        try .intake(
            username: "test", slug: "demo", intakeKey: "fixture",
            baseOrigin: URL(string: "https://\(host)")!, channel: channel,
            appSlug: "mac", appVersion: version, tokenStore: storage, urlSession: makeMockURLSession()
        )
    }

    var calls: [RecordedRequest] { MockHTTPStore.shared.requests(forHost: host) }
    func close() {
        MockHTTPStore.shared.unregister(hosts: [host])
        if let scope = try? config().intakeSettings?.scope {
            for suffix in ["/since", "/newsSince", "/repliesSince", "/version"] { UserDefaults.standard.removeObject(forKey: scope + suffix) }
        }
    }
}

private actor LockedStore: GlinkTokenStorage {
    private(set) var wrote = false
    func loadToken() throws -> String? { throw GlinkKeychainError(status: errSecInteractionNotAllowed) }
    func saveToken(_ token: String) { wrote = true }
    func deleteToken() { wrote = true }
}

private let attachment = #"{"id":"a","url":"https://untrusted.invalid/a","mimeType":"image/png","requiresAuth":true,"fileSize":3}"#
private let comment = #"{"id":"c","text":"Reply","mine":true,"createdAt":"2026-01-02T00:00:00Z","author":{"kind":"reporter"},"attachments":[\#(attachment)]}"#
private let report = #"{"id":"r","title":"Crash","content":"Details","status":"Open","locked":false,"closed":false,"commentCount":1,"createdAt":"2026-01-01T00:00:00Z","attachments":[\#(attachment)],"comments":[\#(comment)]}"#
private let releaseFixture = #"{"id":"rel","slug":"update","title":"Update","version":"15.0.0","channel":"stable","publishedAt":"2026-01-01T00:00:00Z","url":"https://example.org","changes":[],"entries":[{"id":"e","content":"Notes","media":[]}]}"#

private func challengeResponse(_ id: String) -> String {
    #"{"challengeId":"\#(id)","nonce":"fixture","difficultyBits":9,"algorithm":"sha256-leading-zero-bits","inputFormat":"<nonce>:<solution>","expiresAt":"2099-01-01T00:00:00.000Z"}"#
}

private func validProof(_ value: String?) -> Bool {
    guard let value, Int(value) != nil else { return false }
    let bytes = Array(SHA256.hash(data: Data("fixture:\(value)".utf8)))
    return bytes[0] == 0 && bytes[1] < 128
}

@MainActor
final class GlinkIntakeTests: XCTestCase {
    func testProofCountsPartialBytesDespiteDeviceClockSkew() async throws {
        let challenge = try GlinkJSONCoding.makeDecoder().decode(GlinkChallenge.self, from: Data(challengeResponse("a").utf8))
        let solution = try await challenge.solve()
        XCTAssertTrue(validProof(solution))
        let counter = try XCTUnwrap(Int(solution))
        XCTAssertFalse((0..<counter).contains { validProof(String($0)) })
        let skewed = GlinkChallenge(
            challengeId: "b", nonce: "fixture", difficultyBits: 17, algorithm: challenge.algorithm,
            inputFormat: challenge.inputFormat, expiresAt: .distantPast
        )
        let skewedSolution = try await skewed.solve()
        XCTAssertTrue(validProof(skewedSolution))
    }

    func testKeychainReporterSurvivesRecreationAndKeyRotation() async throws {
        let project = UUID().uuidString
        func configuration(_ key: String) throws -> GlinkConfiguration {
            try .intake(username: "test", slug: project, intakeKey: key)
        }
        let config = try configuration("first")
        let first = try XCTUnwrap(config.intakeSettings)
        let second = try XCTUnwrap(configuration("second").intakeSettings)
        let storage = try XCTUnwrap(config.tokenStore as? GlinkKeychainTokenStore)
        XCTAssertEqual(storage.account, "reporter-token")
        do {
            async let one = first.reporter.token()
            async let two = second.reporter.token()
            let (a, b) = try await (one, two)
            let saved = try await storage.loadToken()
            XCTAssertTrue(a.count == 64 && a.allSatisfy(\.isHexDigit))
            XCTAssertTrue(a == b && saved == a)
            try await storage.deleteToken()
        } catch let error as GlinkKeychainError where [errSecInteractionNotAllowed, errSecAuthFailed].contains(error.status) {
            throw XCTSkip("Headless Keychain is locked")
        } catch {
            try? await storage.deleteToken()
            throw error
        }
    }

    func testLockedStoreNeverReplacesIdentity() async throws {
        let storage = LockedStore()
        let identity = GlinkReporterIdentity(storage: storage)
        do {
            _ = try await identity.token()
            XCTFail("Ignored Keychain failure")
        } catch let error as GlinkKeychainError {
            XCTAssertEqual(error.status, errSecInteractionNotAllowed)
        }
        let wrote = await storage.wrote
        XCTAssertFalse(wrote)
    }

    func testSendTimeProofAttachmentsAndOneHourClaim() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let store = try GlinkStore(configuration: fixture.config())
        let host = fixture.host
        let now = Date()
        let expiry = GlinkJSONCoding.formatISO8601(now.addingTimeInterval(3600))
        let link = #""claimUrl":"https://\#(host)/claim/test","claimExpiresAt":"\#(expiry)""#
        MockHTTPStore.shared.register(hosts: [host]) { request in
            XCTAssertEqual(request.method, "POST")
            XCTAssertTrue(request.header("X-Glink-Intake-Key") == "fixture")
            XCTAssertNil(request.header("Authorization"))
            XCTAssertNil(request.header("Cookie"))
            XCTAssertNil(request.header("X-Requested-With"))
            if request.url.path == "/api/intake/v1/challenge" {
                XCTAssertTrue(request.header("X-Glink-Reporter-Token") == nil)
                let count = MockHTTPStore.shared.requests(forHost: host).count
                return jsonResponse(challengeResponse("proof-\(count)"))
            }
            XCTAssertTrue(request.header("X-Glink-Reporter-Token")?.count == 64)
            switch request.url.path {
            case "/api/intake/v1/attachments":
                XCTAssertEqual(request.header("X-Glink-Pow-Challenge"), "proof-1")
                XCTAssertTrue(validProof(request.header("X-Glink-Pow-Nonce")))
                XCTAssertEqual(request.body?.count, GlinkUploadConstraints.maxIntakeImageBytes)
                return jsonResponse(#"{"attachment":\#(attachment)}"#, status: 201)
            case "/api/intake/v1/reports":
                let json = try request.jsonObject()
                XCTAssertEqual(json["challengeId"] as? String, "proof-3")
                XCTAssertTrue(validProof(json["solution"] as? String))
                XCTAssertEqual(json["attachmentIds"] as? [String], ["a"])
                XCTAssertEqual(json["reporterEmail"] as? String, "optional@example.org")
                XCTAssertEqual((json["meta"] as? [String: String])?["appVersion"], "15.0.0")
                XCTAssertNil(json["emailProof"])
                XCTAssertEqual(json["public"] as? Bool, false)
                return jsonResponse(#"{"report":\#(report),\#(link)}"#, status: 201)
            case "/api/intake/v1/reports/r/claim-link":
                return jsonResponse("{\(link)}", status: 201)
            default: throw URLError(.badURL)
            }
        }
        let draft = GlinkDraftFiles()
        let limit = GlinkUploadConstraints.maxIntakeImageBytes
        do {
            _ = try await store.client.uploadIntakeAttachment(Data(count: limit + 1))
            XCTFail("Oversized upload")
        } catch let error as GlinkAPIError { XCTAssertEqual(error.status, 413) }
        try await draft.add(store: store, data: Data(count: limit), fileName: "test.png", mimeType: "image/png")
        XCTAssertTrue(fixture.calls.isEmpty)
        let ids = try await draft.send(store: store)
        let created = try await store.submitReport(
            title: "Crash", content: "Details", imageIds: ids, reporterEmail: " optional@example.org "
        )
        let submitted = try XCTUnwrap(store.submittedClaim)
        XCTAssertEqual(submitted.claimExpiresAt.timeIntervalSince(now), 3600, accuracy: 1)
        let refreshed = try await store.client.claimLink(for: created.id)
        XCTAssertTrue(refreshed.claimUrl == submitted.claimUrl)
        XCTAssertEqual(refreshed.claimExpiresAt, submitted.claimExpiresAt)
        XCTAssertFalse(store.needsDesktopAuth)
        XCTAssertEqual(fixture.calls.count, 5)
    }

    func testOwnReportsRepliesAndPrivateFiles() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let store = try GlinkStore(configuration: fixture.config())
        MockHTTPStore.shared.register(hosts: [fixture.host]) { request in
            XCTAssertTrue(request.header("X-Glink-Intake-Key") == "fixture")
            XCTAssertTrue(request.header("X-Glink-Reporter-Token")?.count == 64)
            switch (request.method, request.url.path) {
            case ("GET", "/api/intake/v1/status"):
                return jsonResponse(#"{"checkedAt":"2026-01-01T00:00:00Z","unreadCount":0,"unreadChangelogs":0,"unreadReplies":0}"#)
            case ("GET", "/api/intake/v1/reports"):
                return jsonResponse(#"{"reports":[\#(report)],"nextCursor":"page2"}"#)
            case ("GET", "/api/intake/v1/reports/r"):
                return jsonResponse(#"{"report":\#(report)}"#)
            case ("GET", "/api/intake/v1/attachments/a"):
                return (200, [:], Data([1, 2, 3]))
            case ("POST", "/api/intake/v1/reports/r/comments"):
                let json = try request.jsonObject()
                XCTAssertEqual(json["attachmentIds"] as? [String], ["a"])
                XCTAssertNil(json["solution"])
                return jsonResponse(#"{"comment":\#(comment)}"#, status: 201)
            default: throw URLError(.badURL)
            }
        }
        await store.loadRequests()
        XCTAssertEqual(store.requests.first?.id, "r")
        XCTAssertEqual(store.nextReportsCursor, "page2")
        await store.openThread(id: "r")
        let file = try XCTUnwrap(store.activeThread?.images.first)
        XCTAssertTrue(file.requiresAuth == true)
        let bytes = try await store.client.attachmentData(id: file.id)
        XCTAssertEqual(bytes, Data([1, 2, 3]))
        let reply = try await store.replyToThread(requestId: "r", text: "Reply", imageIds: ["a"])
        XCTAssertEqual(reply.images.first?.id, file.id)
        XCTAssertEqual(store.activeThread?.comments.count, 2)
        XCTAssertTrue(Set(fixture.calls.compactMap { $0.header("X-Glink-Reporter-Token") }).count == 1)
    }
}

extension GlinkIntakeTests {
    func testChannelAndAppOnEveryNewsEndpointAndSeenCheckpoint() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let host = fixture.host
        let store = try GlinkStore(configuration: fixture.config(version: "5.0.0"))
        MockHTTPStore.shared.register(hosts: [host]) { request in
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(query["app"], "mac")
            XCTAssertEqual(query["channel"], "stable")
            XCTAssertTrue(request.header("X-Glink-Intake-Key") == "fixture")
            XCTAssertEqual(request.method, "GET")
            if request.url.path == "/api/intake/v1/status" {
                XCTAssertTrue(request.header("X-Glink-Reporter-Token") != nil)
                let count = MockHTTPStore.shared.requests(forHost: host).filter { $0.url.lastPathComponent == "status" }.count
                let expected = [nil, "2026-01-01T12:00:01.123Z", "2026-01-01T12:00:01.123Z", "2026-01-01T12:00:03.123Z", "2026-01-01T12:00:01.123Z"]
                guard expected.indices.contains(count - 1) else { throw URLError(.badURL) }
                XCTAssertEqual(query["since"], expected[count - 1])
                return jsonResponse("""
                {"checkedAt":"2026-01-01T12:00:0\(count).123Z","unreadCount":3,"unreadChangelogs":2,"unreadReplies":1}
                """)
            }
            XCTAssertTrue(request.header("X-Glink-Reporter-Token") == nil)
            switch request.url.path {
            case "/api/intake/v1/changelogs":
                return jsonResponse(#"{"changelogs":[\#(releaseFixture)]}"#)
            case "/api/intake/v1/changelogs/digest":
                XCTAssertEqual(query["fromVersion"], "5.0.0")
                XCTAssertEqual(query["toVersion"], "15.0.0")
                return jsonResponse("""
                {"direction":"upgrade","title":"Updates","channel":"stable","fromVersion":"5.0.0",
                 "toVersion":"15.0.0","releaseCount":12,"releases":[\(releaseFixture)],"groups":{
                 "features":[{"id":"f","title":"Feature","tag":"Feature","changelogId":"rel","version":"15.0.0",
                 "publishedAt":"2026-01-01T00:00:00Z","url":"https://example.org"}],
                 "improvements":[],"bugFixes":[],"other":[]}}
                """)
            default: throw URLError(.badURL)
            }
        }
        await store.refreshStatus()
        await store.refreshStatus()
        await store.refreshStatus()
        await store.loadChangelogs()
        XCTAssertEqual(store.changelogs.first?.channel, "stable")
        XCTAssertEqual(store.totalUnread, 3)
        await store.markChangelogsSeen()
        XCTAssertEqual(store.unreadChangelogs, 0)
        XCTAssertEqual(store.unreadRequests, 1)
        XCTAssertEqual(store.totalUnread, 1)
        XCTAssertEqual(store.status?.totalUnread, 1)
        XCTAssertEqual(store.changelogs.first?.read, false)
        await store.refreshStatus()
        let updated = try GlinkStore(configuration: fixture.config())
        await updated.loadUpdateDigest()
        let digest = try XCTUnwrap(updated.digest)
        XCTAssertTrue(digest.shouldPresent)
        XCTAssertEqual(digest.releaseCount, 12)
        XCTAssertEqual(digest.groups.features.first?.title, "Feature")
        XCTAssertEqual(digest.releases.first?.entries.first?.content, "Notes")
        updated.digestPresented()
        await updated.loadUpdateDigest()
        XCTAssertNil(updated.digest)
        XCTAssertEqual(fixture.calls.count, 7)
    }

    func testDigestInitialCurrentDowngradeAndOpenEndedUpgrade() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let client = try GlinkClient(configuration: fixture.config(channel: "beta"))
        MockHTTPStore.shared.register(hosts: [fixture.host]) { request in
            let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(query["channel"], "beta")
            XCTAssertEqual(query["app"], "mac")
            let from = query["fromVersion"]
            let to = query["toVersion"]
            let direction = from == nil ? "initial" : to == nil ? "upgrade" : from == to ? "current" : "downgrade"
            return jsonResponse("""
            {"direction":"\(direction)","fromVersion":"\(from ?? "")","toVersion":\(to.map { "\"\($0)\"" } ?? "null"),
             "channel":"beta","releaseCount":0,"title":"Empty","releases":[],
             "groups":{"features":[],"improvements":[],"bugFixes":[],"other":[]}}
            """)
        }
        let cases: [(String?, String?, GlinkDigest.Direction)] = [
            (nil, "5.0.0", .initial), ("", "5.0.0", .initial), ("5.0.0", "5.0.0", .current),
            ("15.0.0", "5.0.0", .downgrade), ("5.0.0", nil, .upgrade)
        ]
        for (from, to, expected) in cases {
            let digest = try await client.getDigest(fromVersion: from, toVersion: to)
            XCTAssertEqual(digest.direction, expected)
            XCTAssertEqual(digest.toVersion, to)
            XCTAssertFalse(digest.shouldPresent)
        }
    }

    func testRedirectRejectedAndUnauthorizedNeverStartsOTP() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let store = try GlinkStore(configuration: fixture.config())
        MockHTTPStore.shared.register(hosts: [fixture.host]) { request in
            if request.url.path.hasSuffix("/status") {
                return jsonResponse(#"{"error":"Access denied","code":"INVALID_INTAKE_KEY"}"#, status: 401)
            }
            return (307, ["Location": "https://untrusted.invalid/file"], Data())
        }
        await store.refreshStatus()
        XCTAssertFalse(store.needsDesktopAuth)
        XCTAssertNotNil(store.errorMessage)
        do {
            _ = try await store.client.attachmentData(id: "a")
            XCTFail("Accepted redirect")
        } catch let error as GlinkAPIError { XCTAssertEqual(error.code, "REDIRECT_REJECTED") }
        XCTAssertEqual(fixture.calls.count, 2)
        XCTAssertTrue(MockHTTPStore.shared.requests(forHost: "untrusted.invalid").isEmpty)
    }
}

extension GlinkIntakeTests {
    func testAnonymousSubmissionWithoutStatusOrVerification() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let store = try GlinkStore(configuration: fixture.config())
        MockHTTPStore.shared.register(hosts: [fixture.host]) { request in
            switch request.url.path {
            case "/api/intake/v1/challenge":
                return jsonResponse(challengeResponse("anon"))
            case "/api/intake/v1/reports":
                let json = try request.jsonObject()
                XCTAssertNil(json["reporterEmail"])
                XCTAssertNil(json["emailProof"])
                XCTAssertTrue(validProof(json["solution"] as? String))
                return jsonResponse("""
                {"report":\(report),"claimUrl":"https://\(fixture.host)/claim/test","claimExpiresAt":"2099-01-01T01:00:00Z"}
                """, status: 201)
            default: throw URLError(.badURL)
            }
        }
        let created = try await store.submitReport(title: "Crash", content: "Details")
        XCTAssertEqual(created.id, "r")
        XCTAssertEqual(fixture.calls.map(\.url.lastPathComponent), ["challenge", "reports"])
        XCTAssertNotNil(store.submittedClaim)
        XCTAssertFalse(store.needsDesktopAuth)
    }
}

extension GlinkIntakeTests {
    func testClaimURLsPinnedForSubmissionRenewalAndOpening() async throws {
        let host = "glink.so"
        let config = try GlinkConfiguration.intake(
            username: "test", slug: "demo", intakeKey: "fixture", tokenStore: GlinkMemoryTokenStore(),
            openExternalURL: { _ in XCTFail("External opener received an unsafe claim link") },
            urlSession: makeMockURLSession()
        )
        let store = GlinkStore(configuration: config)
        defer { MockHTTPStore.shared.unregister(hosts: [host]) }
        for raw in ["https://evil.invalid/claim/abc", "http://localhost/claim/abc",
                    "https://glink.so:8443/claim/abc", "https://glink.so/other/abc",
                    "https://glink.so/claim/../other", "https://glink.so/claim/%2e%2e/other"] {
            let json = #"{"report":\#(report),"claimUrl":"\#(raw)","claimExpiresAt":"2020-01-01T01:00:00Z"}"#
            MockHTTPStore.shared.register(hosts: [host]) { request in
                if request.url.lastPathComponent == "challenge" { return jsonResponse(challengeResponse("claim")) }
                return jsonResponse(json, status: 201)
            }
            do {
                _ = try await store.client.submitReport(title: "Crash", content: "Details")
                XCTFail("Accepted an unsafe claim link on submission")
            } catch let error as GlinkAPIError { XCTAssertEqual(error.code, "INVALID_CLAIM_URL") }
            do {
                _ = try await store.client.claimLink(for: "r")
                XCTFail("Accepted an unsafe renewed claim link")
            } catch let error as GlinkAPIError { XCTAssertEqual(error.code, "INVALID_CLAIM_URL") }
            let untrusted = try GlinkJSONCoding.makeDecoder().decode(GlinkClaimLink.self, from: Data(json.utf8))
            do {
                try await store.openClaimLink(untrusted)
                XCTFail("Opened an unsafe claim link")
            } catch let error as GlinkAPIError { XCTAssertEqual(error.code, "INVALID_CLAIM_URL") }
        }
        let local = try GlinkConfiguration.intake(
            username: "test", slug: "demo", intakeKey: "fixture", baseOrigin: URL(string: "http://localhost:3000")!
        )
        XCTAssertNoThrow(try local.validateClaimURL(URL(string: "http://localhost:3000/claim/abc")!))
        XCTAssertThrowsError(try local.validateClaimURL(URL(string: "http://localhost/claim/abc")!))
        XCTAssertThrowsError(try local.validateClaimURL(URL(string: "https://localhost:3000/claim/abc")!))
    }

    func testFreshClaimIgnoresWallClockSkewAndInvalidEmailIsOmitted() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let client = try GlinkClient(configuration: fixture.config())
        MockHTTPStore.shared.register(hosts: [fixture.host]) { request in
            if request.url.lastPathComponent == "challenge" { return jsonResponse(challengeResponse("mail")) }
            XCTAssertNil(try request.jsonObject()["reporterEmail"])
            return jsonResponse("""
            {"report":\(report),"claimUrl":"https://\(fixture.host)/claim/abc","claimExpiresAt":"2020-01-01T01:00:00Z"}
            """, status: 201)
        }
        let sent = try await client.submitReport(title: "Crash", content: "Details", reporterEmail: "bad@")
        XCTAssertFalse(sent.link.needsRefresh)
        let renewed = try await client.claimLink(for: sent.report.id)
        XCTAssertFalse(renewed.needsRefresh)
    }

    func testIndependentTabCheckpointsAndVisitDots() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let config = try fixture.config()
        let store = GlinkStore(configuration: config)
        let baseline = "2025-12-01T00:00:00Z"
        let opened = "2026-02-01T00:00:00Z"
        let scope = try XCTUnwrap(config.intakeSettings?.scope)
        UserDefaults.standard.set(baseline, forKey: scope + "/since")
        let withReply = report.replacingOccurrences(
            of: #""commentCount":1"#, with: #""commentCount":1,"lastOwnerReplyAt":"2026-01-10T00:00:00Z""#
        )
        MockHTTPStore.shared.register(hosts: [fixture.host]) { request in
            switch request.url.lastPathComponent {
            case "status":
                let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems
                let since = query?.first { $0.name == "since" }?.value
                let count = since == baseline ? 1 : 0
                return jsonResponse("""
                {"checkedAt":"\(opened)","unreadCount":\(count * 2),"unreadChangelogs":\(count),"unreadReplies":\(count)}
                """)
            case "changelogs": return jsonResponse(#"{"changelogs":[\#(releaseFixture)]}"#)
            case "reports": return jsonResponse(#"{"reports":[\#(withReply)]}"#)
            case "r": return jsonResponse(#"{"report":\#(withReply)}"#)
            default: throw URLError(.badURL)
            }
        }
        await store.refreshStatus()
        XCTAssertEqual(store.totalUnread, 2)
        await store.loadChangelogs()
        await store.markChangelogsSeen()
        XCTAssertTrue(store.isNew(try XCTUnwrap(store.changelogs.first)))
        await store.refreshStatus()
        XCTAssertEqual(store.unreadChangelogs, 0)
        XCTAssertEqual(store.unreadRequests, 1)
        XCTAssertEqual(store.status?.totalUnread, 1)
        await store.loadRequests()
        XCTAssertEqual(store.totalUnread, 0)
        XCTAssertEqual(store.requests.first?.unread, true)
        await store.loadRequests(status: .open, startingVisit: false)
        await store.openThread(id: "r")
        XCTAssertEqual(store.requests.first?.unread, true)
        await store.refreshStatus()
        await store.loadRequests()
        XCTAssertEqual(store.requests.first?.unread, false)
        XCTAssertEqual(store.totalUnread, 0)
        XCTAssertEqual(UserDefaults.standard.string(forKey: scope + "/repliesSince"), opened)
    }

    func testReportsFirstAndDirectThreadWithPrivateChangelog() async throws {
        for directThread in [false, true] {
            let fixture = IntakeFixture()
            defer { fixture.close() }
            let config = try fixture.config()
            let store = GlinkStore(configuration: config)
            let scope = try XCTUnwrap(config.intakeSettings?.scope)
            let since = "2025-12-01T00:00:00Z"
            let checked = "2026-01-20T00:00:00Z"
            UserDefaults.standard.set(since, forKey: scope + "/newsSince")
            UserDefaults.standard.set(since, forKey: scope + "/repliesSince")
            MockHTTPStore.shared.register(hosts: [fixture.host]) { request in
                switch request.url.lastPathComponent {
                case "status":
                    return jsonResponse("""
                    {"checkedAt":"\(checked)","unreadCount":1,"unreadChangelogs":0,"unreadReplies":1}
                    """)
                case "reports": return jsonResponse(#"{"reports":[\#(report)]}"#)
                case "r": return jsonResponse(#"{"report":\#(report)}"#)
                case "changelogs": return jsonResponse(#"{"error":"Private","code":"CHANGELOG_NOT_PUBLIC"}"#, status: 404)
                default: throw URLError(.badURL)
                }
            }
            if directThread {
                await store.refreshStatus()
                await store.loadChangelogs()
                XCTAssertNotNil(store.errorMessage)
                await store.openThread(id: "r")
            } else {
                await store.loadRequests()
                XCTAssertFalse(fixture.calls.contains { $0.url.lastPathComponent == "changelogs" })
            }
            XCTAssertNil(store.errorMessage)
            XCTAssertEqual(store.unreadRequests, 0)
            XCTAssertEqual(UserDefaults.standard.string(forKey: scope + "/repliesSince"), checked)
            XCTAssertEqual(UserDefaults.standard.string(forKey: scope + "/newsSince"), since)
        }
    }

    func testAttachmentRoutingAndGuestAttribution() throws {
        let config = try IntakeFixture().config()
        let bff = try GlinkConfiguration(baseURL: URL(string: "https://example.org/api/glink")!)
        let url = URL(string: "https://example.org/image.png")!
        let privateFile = GlinkAttachment(id: "a", url: url.absoluteString, mimeType: "image/png", requiresAuth: true)
        let publicFile = GlinkAttachment(id: "b", url: url.absoluteString, mimeType: "image/png", requiresAuth: false)
        let unsafe = GlinkAttachment(id: "c", url: "file:///tmp/test", mimeType: "image/png", requiresAuth: false)
        XCTAssertEqual(GlinkAttachmentSource(privateFile, configuration: config), .privateFile)
        XCTAssertEqual(GlinkAttachmentSource(publicFile, configuration: config), .remote(url))
        XCTAssertEqual(GlinkAttachmentSource(privateFile, configuration: bff), .remote(url))
        XCTAssertEqual(GlinkAttachmentSource(unsafe, configuration: config), .unavailable)
        let json = comment.replacingOccurrences(of: "reporter", with: "guest")
        for mine in [true, false] {
            let data = Data(json.replacingOccurrences(of: #""mine":true"#, with: "\"mine\":\(mine)").utf8)
            let decoded = try GlinkJSONCoding.makeDecoder().decode(GlinkReportComment.self, from: data)
            XCTAssertEqual(GlinkThreadView.authorDisplayName(decoded.comment), mine ? "You" : "Guest")
        }
    }
}

extension GlinkIntakeTests {
    func testRetryReusesOnlyFreshPendingFiles() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let store = try GlinkStore(configuration: fixture.config())
        MockHTTPStore.shared.register(hosts: [fixture.host]) { request in
            if request.url.lastPathComponent == "challenge" { return jsonResponse(challengeResponse("file")) }
            let count = fixture.calls.filter { $0.url.lastPathComponent == "attachments" }.count
            return jsonResponse("""
            {"attachment":{"id":"a\(count)","url":"https://example.org/a","mimeType":"image/png","requiresAuth":true}}
            """, status: 201)
        }
        let draft = GlinkDraftFiles()
        try await draft.add(store: store, data: Data([1]), fileName: "file.png", mimeType: "image/png")
        let first = try await draft.send(store: store)
        draft.invalidateMissingUploads(after: GlinkAPIError(status: 429, message: "Retry later"))
        let cached = try await draft.send(store: store)
        XCTAssertEqual(first, ["a1"])
        XCTAssertEqual(cached, first)
        draft.files[0].uploadedAt = .now.advanced(by: .seconds(-7201))
        let replaced = try await draft.send(store: store)
        XCTAssertEqual(replaced, ["a2"])
        for (index, status) in [404, 410].enumerated() {
            draft.invalidateMissingUploads(after: GlinkAPIError(status: status, message: "Gone"))
            let retry = try await draft.send(store: store)
            XCTAssertEqual(retry, ["a\(index + 3)"])
        }
    }

    func testDiagnosticsSnapshotBoundedAndCheckedBeforeUploading() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let large = String(repeating: "x", count: 15_000)
        let config = try GlinkConfiguration.intake(
            username: "test", slug: "demo", intakeKey: "fixture",
            baseOrigin: URL(string: "https://\(fixture.host)")!, tokenStore: fixture.storage,
            diagnosticsProvider: { large }, urlSession: makeMockURLSession()
        )
        let store = GlinkStore(configuration: config)
        let collected = await store.collectDiagnostics()
        let capped = try XCTUnwrap(collected)
        XCTAssertLessThanOrEqual(capped.utf8.count, 8_000)
        XCTAssertTrue(capped.hasSuffix(GlinkStore.diagnosticsTruncationMarker))
        let content = try await store.prepareReportContent(
            title: "Test", content: "Details", includeDiagnostics: true, precollectedDiagnostics: large
        )
        XCTAssertEqual(content, GlinkStore.composeReportContent("Details", diagnostics: capped))
        do {
            _ = try await store.prepareReportContent(
                title: "Test", content: String(repeating: "x", count: 9_999),
                includeDiagnostics: true, precollectedDiagnostics: large
            )
            XCTFail("Accepted an oversized report")
        } catch let error as GlinkAPIError { XCTAssertEqual(error.status, 400) }
        XCTAssertTrue(fixture.calls.isEmpty)
    }

    func testCancelledDigestDoesNotShowAnError() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let config = try fixture.config()
        let store = GlinkStore(configuration: config)
        let scope = try XCTUnwrap(config.intakeSettings?.scope)
        UserDefaults.standard.set("5.0.0", forKey: scope + "/version")
        MockHTTPStore.shared.register(hosts: [fixture.host]) { _ in throw CancellationError() }
        let task = Task { await store.loadUpdateDigest() }
        task.cancel()
        await task.value
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(UserDefaults.standard.string(forKey: scope + "/version"), "5.0.0")
    }
}

extension GlinkIntakeTests {
    func testIntakeUploadBudgets() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let store = try GlinkStore(configuration: fixture.config())
        MockHTTPStore.shared.register(hosts: [fixture.host]) { request in
            if request.url.lastPathComponent == "challenge" { return jsonResponse(challengeResponse("proof")) }
            XCTAssertEqual(request.url.lastPathComponent, "attachments")
            return jsonResponse(#"{"attachment":\#(attachment)}"#, status: 201)
        }
        let mib = 1024 * 1024
        XCTAssertEqual(GlinkUploadConstraints.maxRawVideoInputBytes, 250 * mib)
        XCTAssertEqual(GlinkUploadConstraints.maxRawImageInputBytes, 50 * mib)
        XCTAssertEqual(GlinkUploadConstraints.maxIntakeBytes, 10 * mib)
        XCTAssertEqual(GlinkUploadConstraints.maxIntakeBytes(for: " VIDEO/WebM "), 25 * mib)
        XCTAssertEqual(GlinkUploadConstraints.maxIntakeBytes(for: "unknown"), 10 * mib)
        for (type, size) in [("image/png", 10 * mib), ("video/mp4", 25 * mib)] {
            XCTAssertEqual(GlinkUploadConstraints.maxIntakeBytes(for: type), size)
            XCTAssertEqual(try GlinkUploadConstraints.validate(mimeType: type, byteCount: size), type)
            let data = Data(count: size)
            let draft = GlinkDraftFiles()
            try await draft.add(store: store, data: data, fileName: "file", mimeType: type)
            let ids = try await draft.send(store: store)
            XCTAssertEqual(ids, ["a"])
            XCTAssertEqual(fixture.calls.last?.body?.count, size)
            let uploaded = try await store.client.uploadFile(data: data, fileName: "file", mimeType: type)
            XCTAssertEqual(uploaded.fileSize, size)
            do {
                _ = try await store.client.uploadFile(data: Data(count: size + 1), fileName: "file", mimeType: type)
                XCTFail("Accepted an oversized attachment")
            } catch is GlinkAPIError {}
        }
        XCTAssertEqual(fixture.calls.count, 8)
        XCTAssertEqual(try GlinkUploadConstraints.validate(mimeType: "video/mp4", byteCount: 100 * mib), "video/mp4")
    }

    func testMyReportsStatesAndFiltering() async throws {
        let fixture = IntakeFixture()
        defer { fixture.close() }
        let store = try GlinkStore(configuration: fixture.config())
        _ = GlinkMyReportsView(store: store, initialCategoryName: "Bug", showHeader: false)
        XCTAssertEqual(GlinkMyReportsView.listState(loading: true, empty: true, hasMore: false), .loading)
        XCTAssertEqual(GlinkMyReportsView.listState(loading: false, empty: true, hasMore: false), .empty)
        XCTAssertEqual(GlinkMyReportsView.listState(loading: false, empty: true, hasMore: true), .reports)
        XCTAssertEqual(GlinkMyReportsView.listState(loading: true, empty: false, hasMore: false), .reports)
        MockHTTPStore.shared.register(hosts: [fixture.host]) { request in
            switch request.url.lastPathComponent {
            case "status":
                return jsonResponse(#"{"checkedAt":"2026-01-01T00:00:00Z","unreadCount":0,"unreadChangelogs":0,"unreadReplies":0}"#)
            case "reports":
                if request.url.query?.contains("cursor=next") == true {
                    let closed = report.replacingOccurrences(of: #""closed":false"#, with: #""closed":true"#)
                    return jsonResponse(#"{"reports":[\#(closed)]}"#)
                }
                return jsonResponse(#"{"reports":[\#(report)],"nextCursor":"next"}"#)
            case "r": return jsonResponse(#"{"report":\#(report)}"#)
            default: throw URLError(.badURL)
            }
        }
        await store.loadRequests()
        XCTAssertEqual(store.requests.count, 1)
        await store.loadRequests(status: .closed, startingVisit: false)
        XCTAssertTrue(store.requests.isEmpty)
        XCTAssertNotNil(store.nextReportsCursor)
        await store.loadMoreReports()
        XCTAssertEqual(store.requests.first?.closed, true)
        await store.loadRequests(status: .open, startingVisit: false)
        XCTAssertEqual(store.requests.first?.closed, false)
        await store.openThread(id: "r")
        XCTAssertEqual(store.activeThread?.id, "r")
        store.closeActiveThread()
        XCTAssertNil(store.activeThread)
    }
}
