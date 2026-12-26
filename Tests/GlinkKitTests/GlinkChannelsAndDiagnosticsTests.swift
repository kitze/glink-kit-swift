import Foundation
import GlinkCore
@testable import GlinkKit
import Testing

private nonisolated func currentThreadIsMain() -> Bool {
    Thread.isMainThread
}

private final class AtomicBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func set(_ next: Value) {
        lock.lock()
        defer { lock.unlock() }
        storage = next
    }

    @discardableResult
    func mutate<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}

@Suite("GlinkKit 0.2.0 Release Channels & Diagnostics")
struct GlinkChannelsAndDiagnosticsTests {
    private func makeHost(_ label: String) -> String {
        "\(label)-\(UUID().uuidString.lowercased()).test.glink.local"
    }

    private func createdRequestJSON(title: String, content: String) -> (Int, [String: String], Data) {
        let payload: [String: Any] = [
            "id": "req_diag_1",
            "title": title,
            "content": content,
            "createdAt": "2026-12-10T08:00:00Z",
            "updatedAt": "2026-12-10T08:00:00Z",
            "public": false,
            "approved": false,
            "closed": false,
            "locked": false,
            "projectId": "proj_1",
            "statusLabel": "Open",
            "claimed": false,
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload, options: [])
        return (201, ["Content-Type": "application/json"], data)
    }

    // MARK: - Release Channel & App Scoping

    @Test("Valid channel and app slugs are accepted")
    func validScopeSlugsAccepted() throws {
        let validSlugs = [
            "stable",
            "beta",
            "nightly-2026.12",
            "sotto_mac.app-1",
            String(repeating: "a", count: 64),
        ]
        for slug in validSlugs {
            let validated = try GlinkValidator.validateScopeSlug(slug)
            #expect(validated == slug)
        }

        let config = try GlinkConfiguration.releaseFlow(
            username: "kitze",
            slug: "sotto",
            channelSlug: "beta.1",
            appSlug: "sotto-macos",
            tokenStore: GlinkMemoryTokenStore()
        )
        #expect(config.channelSlug == "beta.1")
        #expect(config.appSlug == "sotto-macos")
    }

    @Test("Invalid channel and app slugs are rejected strictly before network")
    func invalidScopeSlugsRejected() async {
        let invalidSlugs = [
            "",
            "   ",
            ".",
            "..",
            "../admin",
            "beta/1",
            "beta?x=1",
            "beta#frag",
            "has space",
            "βeta",
            String(repeating: "z", count: 65),
        ]

        for bad in invalidSlugs {
            do {
                _ = try GlinkConfiguration.releaseFlow(
                    username: "kitze",
                    slug: "sotto",
                    channelSlug: bad,
                    tokenStore: GlinkMemoryTokenStore()
                )
                Issue.record("Expected INVALID_SCOPE_SLUG for channelSlug '\(bad)'")
            } catch let error as GlinkAPIError {
                #expect(error.code == "INVALID_SCOPE_SLUG")
            } catch {
                Issue.record("Unexpected error: \(error)")
            }

            do {
                _ = try GlinkConfiguration(
                    baseURL: URL(string: "https://releaseflow.net/api/glink/kitze/sotto")!,
                    tokenStore: GlinkMemoryTokenStore(),
                    appSlug: bad
                )
                Issue.record("Expected INVALID_SCOPE_SLUG for appSlug '\(bad)'")
            } catch let error as GlinkAPIError {
                #expect(error.code == "INVALID_SCOPE_SLUG")
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }

        // Per-call override also fails before touching the network.
        let host = makeHost("bad-override")
        defer { MockHTTPStore.shared.unregister(hosts: [host]) }
        MockHTTPStore.shared.register(hosts: [host]) { _ in
            Issue.record("Network must not be called for invalid per-call channelSlug")
            return jsonResponse(#"{"error":"unexpected"}"#, status: 500)
        }
        let config = try! GlinkConfiguration(
            baseURL: URL(string: "https://\(host)/api/glink")!,
            tokenStore: GlinkMemoryTokenStore(),
            urlSession: makeMockURLSession()
        )
        let client = GlinkClient(configuration: config)
        do {
            _ = try await client.getChangelogs(channelSlug: "../escape")
            Issue.record("Expected INVALID_SCOPE_SLUG")
        } catch let error as GlinkAPIError {
            #expect(error.code == "INVALID_SCOPE_SLUG")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(MockHTTPStore.shared.requests(forHost: host).isEmpty)
    }

    @Test("getChangelogs forwards configured and overridden channel/app query params")
    @MainActor
    func changelogsForwardChannelAndAppQueryParams() async throws {
        let host = makeHost("channel-query")
        defer { MockHTTPStore.shared.unregister(hosts: [host]) }

        let seenQueries = AtomicBox<[[String: String]]>([])
        MockHTTPStore.shared.register(hosts: [host]) { req in
            #expect(req.url.path == "/api/glink/kitze/supermac/changelogs")
            let items = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            var dict: [String: String] = [:]
            for item in items {
                dict[item.name] = item.value ?? ""
            }
            seenQueries.mutate { $0.append(dict) }
            return jsonResponse(#"{"changelogs":[],"unseenCount":0,"unreadCount":0}"#)
        }

        let config = try GlinkConfiguration.releaseFlow(
            username: "kitze",
            slug: "supermac",
            baseOrigin: URL(string: "https://\(host)")!,
            channelSlug: "beta",
            appSlug: "supermac.mac",
            tokenStore: GlinkMemoryTokenStore(),
            urlSession: makeMockURLSession()
        )
        let store = GlinkStore(configuration: config)

        // 1) Configured defaults forwarded automatically
        _ = await store.loadChangelogs(limit: 15)

        // 2) Per-call overrides replace configured defaults
        _ = await store.loadChangelogs(limit: 5, channelSlug: "alpha", appSlug: "supermac-cli")

        let recorded = seenQueries.get()
        #expect(recorded.count == 2)
        #expect(recorded[0] == ["limit": "15", "channel": "beta", "app": "supermac.mac"])
        #expect(recorded[1] == ["limit": "5", "channel": "alpha", "app": "supermac-cli"])

        // 3) Nil channel/app emits no channel/app params
        let plainHost = makeHost("no-channel-query")
        defer { MockHTTPStore.shared.unregister(hosts: [plainHost]) }
        let plainQueries = AtomicBox<[URLQueryItem]>([])
        MockHTTPStore.shared.register(hosts: [plainHost]) { req in
            let items = URLComponents(url: req.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            plainQueries.set(items)
            return jsonResponse(#"{"changelogs":[],"unseenCount":0,"unreadCount":0}"#)
        }
        let plainConfig = try GlinkConfiguration.releaseFlow(
            username: "kitze",
            slug: "supermac",
            baseOrigin: URL(string: "https://\(plainHost)")!,
            tokenStore: GlinkMemoryTokenStore(),
            urlSession: makeMockURLSession()
        )
        let plainClient = GlinkClient(configuration: plainConfig)
        _ = try await plainClient.getChangelogs()
        #expect(plainQueries.get().isEmpty)
    }

    // MARK: - Opt-In Off-Main-Thread Diagnostics

    @Test("Diagnostics provider runs off main thread and attaches only when enabled")
    @MainActor
    func diagnosticsAttachedWhenEnabledAndOmittedWhenDisabled() async throws {
        let host = makeHost("diag-toggle")
        defer { MockHTTPStore.shared.unregister(hosts: [host]) }

        let submittedContents = AtomicBox<[String]>([])
        MockHTTPStore.shared.register(hosts: [host]) { req in
            #expect(req.method == "POST")
            #expect(req.url.path == "/api/glink/kitze/sotto/requests")
            let body = try req.jsonObject()
            let title = body["title"] as? String ?? ""
            let content = body["content"] as? String ?? ""
            submittedContents.mutate { $0.append(content) }
            return createdRequestJSON(title: title, content: content)
        }

        let providerCalls = AtomicBox(0)
        let ranOffMainThread = AtomicBox(false)

        let config = try GlinkConfiguration.releaseFlow(
            username: "kitze",
            slug: "sotto",
            baseOrigin: URL(string: "https://\(host)")!,
            tokenStore: GlinkMemoryTokenStore(),
            diagnosticsProvider: {
                providerCalls.mutate { $0 += 1 }
                ranOffMainThread.set(!currentThreadIsMain())
                return "App: Sotto 1.4.18\nmacOS: 27.0"
            },
            urlSession: makeMockURLSession()
        )
        let store = GlinkStore(configuration: config)

        // Constructing GlinkReportSheet must NOT eagerly invoke diagnosticsProvider.
        _ = GlinkReportSheet(store: store)
        #expect(providerCalls.get() == 0)

        // 1) Disabled: provider MUST NOT run and content MUST be unmodified
        _ = try await store.submitReport(
            title: "Bug without diagnostics",
            content: "Audio stopped recording",
            includeDiagnostics: false
        )
        #expect(providerCalls.get() == 0)
        #expect(submittedContents.get().last == "Audio stopped recording")

        // 2) Enabled: provider runs off main thread and appends sanitized block cleanly
        _ = try await store.submitReport(
            title: "Bug with diagnostics",
            content: "Audio stopped recording",
            includeDiagnostics: true
        )
        #expect(providerCalls.get() == 1)
        #expect(ranOffMainThread.get() == true)
        let attached = try #require(submittedContents.get().last)
        #expect(attached.hasPrefix("Audio stopped recording\n\n---\n### Diagnostics\n```"))
        #expect(attached.contains("App: Sotto 1.4.18\nmacOS: 27.0"))

        // 3) Precollected diagnostics avoids invoking provider a second time
        _ = try await store.submitReport(
            title: "Bug with previewed diagnostics",
            content: "Mic mute bug",
            includeDiagnostics: true,
            precollectedDiagnostics: "Precollected: ```inline```"
        )
        #expect(providerCalls.get() == 1)
        let precollectedBody = try #require(submittedContents.get().last)
        #expect(precollectedBody.contains("````\nPrecollected: ```inline```\n````"))
    }

    @Test("Diagnostics handles nil provider, nil result, and empty/whitespace result without crashing")
    @MainActor
    func diagnosticsNilAndEmptySafety() async throws {
        let host = makeHost("diag-empty")
        defer { MockHTTPStore.shared.unregister(hosts: [host]) }

        let submittedContents = AtomicBox<[String]>([])
        MockHTTPStore.shared.register(hosts: [host]) { req in
            let body = try req.jsonObject()
            let title = body["title"] as? String ?? ""
            let content = body["content"] as? String ?? ""
            submittedContents.mutate { $0.append(content) }
            return createdRequestJSON(title: title, content: content)
        }

        // Case A: diagnosticsProvider == nil
        let nilProviderConfig = try GlinkConfiguration(
            baseURL: URL(string: "https://\(host)/api/glink")!,
            tokenStore: GlinkMemoryTokenStore(),
            diagnosticsProvider: nil,
            urlSession: makeMockURLSession()
        )
        let nilProviderStore = GlinkStore(configuration: nilProviderConfig)
        #expect(!nilProviderStore.hasDiagnosticsProvider)
        #expect(await nilProviderStore.collectDiagnostics() == nil)
        _ = try await nilProviderStore.submitReport(title: "A", content: "Body A", includeDiagnostics: true)

        // Case B: diagnosticsProvider returns nil
        let nilResultConfig = try GlinkConfiguration(
            baseURL: URL(string: "https://\(host)/api/glink")!,
            tokenStore: GlinkMemoryTokenStore(),
            diagnosticsProvider: { nil },
            urlSession: makeMockURLSession()
        )
        let nilResultStore = GlinkStore(configuration: nilResultConfig)
        #expect(nilResultStore.hasDiagnosticsProvider)
        #expect(await nilResultStore.collectDiagnostics() == nil)
        _ = try await nilResultStore.submitReport(title: "B", content: "Body B", includeDiagnostics: true)

        // Case C: diagnosticsProvider returns whitespace-only string
        let emptyResultConfig = try GlinkConfiguration(
            baseURL: URL(string: "https://\(host)/api/glink")!,
            tokenStore: GlinkMemoryTokenStore(),
            diagnosticsProvider: { "   \n\t  " },
            urlSession: makeMockURLSession()
        )
        let emptyResultStore = GlinkStore(configuration: emptyResultConfig)
        #expect(await emptyResultStore.collectDiagnostics() == nil)
        _ = try await emptyResultStore.submitReport(title: "C", content: "Body C", includeDiagnostics: true)

        #expect(submittedContents.get() == ["Body A", "Body B", "Body C"])
    }

    // MARK: - 0.2.1 Opt-In Default, Redaction, 32 KB Cap, Snapshot Fidelity, Fences & Categories

    @Test("GlinkReportSheet defaults includeDiagnosticsByDefault to false (genuinely opt-in)")
    @MainActor
    func reportSheetDefaultsDiagnosticsToOptInFalse() async throws {
        let host = makeHost("diag-opt-in-default")
        defer { MockHTTPStore.shared.unregister(hosts: [host]) }

        let submittedContents = AtomicBox<[String]>([])
        MockHTTPStore.shared.register(hosts: [host]) { req in
            let body = try req.jsonObject()
            let title = body["title"] as? String ?? ""
            let content = body["content"] as? String ?? ""
            submittedContents.mutate { $0.append(content) }
            return createdRequestJSON(title: title, content: content)
        }

        let providerCalls = AtomicBox(0)
        let config = try GlinkConfiguration(
            baseURL: URL(string: "https://\(host)/api/glink")!,
            tokenStore: GlinkMemoryTokenStore(),
            diagnosticsProvider: {
                providerCalls.mutate { $0 += 1 }
                return "App: Sotto 1.5.0"
            },
            urlSession: makeMockURLSession()
        )
        let store = GlinkStore(configuration: config)

        let defaultSheet = GlinkReportSheet(store: store)
        #expect(defaultSheet.initialIncludeDiagnostics == false)
        #expect(providerCalls.get() == 0)

        let optInSheet = GlinkReportSheet(store: store, includeDiagnosticsByDefault: true)
        #expect(optInSheet.initialIncludeDiagnostics == true)
        #expect(providerCalls.get() == 0)

        // Default submitReport call also omits diagnostics unless explicitly opted in.
        _ = try await store.submitReport(title: "Default report", content: "Just text")
        #expect(providerCalls.get() == 0)
        #expect(submittedContents.get() == ["Just text"])
    }

    @Test("Diagnostics default to off for every configuration")
    func configurationDiagnosticsDefaults() throws {
        let host = try GlinkConfiguration(baseURL: URL(string: "https://example.com")!)
        let intake = try GlinkConfiguration.intake(username: "owner", slug: "app", intakeKey: "test")
        let releaseFlow = try GlinkConfiguration.releaseFlow(username: "owner", slug: "app")
        #expect(!host.includeDiagnosticsByDefault)
        #expect(!intake.includeDiagnosticsByDefault)
        #expect(!releaseFlow.includeDiagnosticsByDefault)
    }

    @Test("Bell, popover and sheet inherit diagnostics unless explicitly overridden", arguments: [false, true])
    @MainActor
    func diagnosticsForwarding(configured: Bool) throws {
        let intake = try GlinkConfiguration.intake(
            username: "owner", slug: "app", intakeKey: "test",
            tokenStore: GlinkMemoryTokenStore(), diagnosticsProvider: { "test" },
            includeDiagnosticsByDefault: configured
        )
        let releaseFlow = try GlinkConfiguration.releaseFlow(
            username: "owner", slug: "app", includeDiagnosticsByDefault: configured
        )
        #expect(intake.includeDiagnosticsByDefault == configured)
        #expect(releaseFlow.includeDiagnosticsByDefault == configured)
        let store = GlinkStore(configuration: intake)
        let bell = GlinkBellButton(store: store)
        #expect(bell.notificationsPopover.reportSheet.initialIncludeDiagnostics == configured)
        #expect(GlinkNotificationsPopover(store: store).reportSheet.initialIncludeDiagnostics == configured)
        #expect(GlinkReportSheet(store: store).initialIncludeDiagnostics == configured)

        let override = !configured
        let customBell = GlinkBellButton(store: store, autoLoadStatus: false, includeDiagnosticsByDefault: override)
        let popover = GlinkNotificationsPopover(store: store, initialTab: .requests, includeDiagnosticsByDefault: override)
        let sheet = GlinkReportSheet(store: store, initialCategoryName: "Bug", includeDiagnosticsByDefault: override)
        #expect(customBell.notificationsPopover.reportSheet.initialIncludeDiagnostics == override)
        #expect(popover.reportSheet.initialIncludeDiagnostics == override)
        #expect(sheet.initialIncludeDiagnostics == override)
    }

    @Test("collectDiagnostics redacts home dirs, emails, and common token prefixes idempotently")
    @MainActor
    func diagnosticsRedactsPIIAndSecrets() async throws {
        let raw = """
        App: Sotto 1.5.0
        macOSPath: /Users/kitze/Library/Application Support/Sotto/crash.log
        linuxPath: /home/alice_dev/.config/sotto/state.json
        homeEnv: HOME=/Users/john.doe
        fileURL: file:///Users/bob/Desktop/recording.wav
        email: reporter.name+bug@sub.example.co.uk
        authUpper: Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.secretPayload.sig123
        authLower: authorization: bearer super_secret_bearer_value
        glinkToken: glk_desk_abc123XYZ789
        openAIKey: sk-proj-secretKey987654
        ghPAT: ghp_1234567890abcdef123456
        ghOAuth: gho_abcdef1234567890abcdef
        safeText: disk-space ok, locale sk-SK, docs https://example.com/home/pricing
        """

        let config = try GlinkConfiguration(
            baseURL: URL(string: "https://example.com/api/glink")!,
            tokenStore: GlinkMemoryTokenStore(),
            diagnosticsProvider: { raw },
            urlSession: makeMockURLSession()
        )
        let store = GlinkStore(configuration: config)

        let sanitized = try #require(await store.collectDiagnostics())

        #expect(sanitized.contains("/Users/[REDACTED]/Library/Application Support/Sotto/crash.log"))
        #expect(sanitized.contains("/home/[REDACTED]/.config/sotto/state.json"))
        #expect(sanitized.contains("HOME=/Users/[REDACTED]"))
        #expect(sanitized.contains("file:///Users/[REDACTED]/Desktop/recording.wav"))
        #expect(sanitized.contains("email: [REDACTED_EMAIL]"))
        #expect(sanitized.contains("Authorization: Bearer [REDACTED]"))
        #expect(sanitized.contains("authorization: bearer [REDACTED]"))
        #expect(sanitized.contains("glinkToken: [REDACTED_TOKEN]"))
        #expect(sanitized.contains("openAIKey: [REDACTED_TOKEN]"))
        #expect(sanitized.contains("ghPAT: [REDACTED_TOKEN]"))
        #expect(sanitized.contains("ghOAuth: [REDACTED_TOKEN]"))

        // None of the sensitive values may survive.
        #expect(!sanitized.contains("kitze"))
        #expect(!sanitized.contains("alice_dev"))
        #expect(!sanitized.contains("john.doe"))
        #expect(!sanitized.contains("bob"))
        #expect(!sanitized.contains("reporter.name"))
        #expect(!sanitized.contains("example.co.uk"))
        #expect(!sanitized.contains("secretPayload"))
        #expect(!sanitized.contains("super_secret_bearer_value"))
        #expect(!sanitized.contains("glk_"))
        #expect(!sanitized.contains("sk-proj"))
        #expect(!sanitized.contains("ghp_"))
        #expect(!sanitized.contains("gho_"))

        // Non-sensitive strings remain untouched.
        #expect(sanitized.contains("disk-space ok"))
        #expect(sanitized.contains("locale sk-SK"))
        #expect(sanitized.contains("https://example.com/home/pricing"))

        // Sanitization is strictly idempotent.
        #expect(GlinkStore.sanitizeDiagnostics(sanitized) == sanitized)
    }

    @Test("collectDiagnostics caps output at 32 KB with a truncation marker on valid UTF-8 boundaries")
    @MainActor
    func diagnosticsCappedAt32KBWithTruncationMarker() async throws {
        // 1) Exactly 32 KB is NOT truncated.
        let exact32KB = String(repeating: "a", count: GlinkStore.maxDiagnosticsBytes)
        let exactResult = try #require(GlinkStore.sanitizeDiagnostics(exact32KB))
        #expect(exactResult.utf8.count == GlinkStore.maxDiagnosticsBytes)
        #expect(!exactResult.hasSuffix(GlinkStore.diagnosticsTruncationMarker))

        // 2) Oversized ASCII output is truncated to <= 32 KB with truncation marker via collectDiagnostics().
        let oversizedASCII = String(repeating: "x", count: 40_000)
        let asciiConfig = try GlinkConfiguration(
            baseURL: URL(string: "https://example.com/api/glink")!,
            tokenStore: GlinkMemoryTokenStore(),
            diagnosticsProvider: { oversizedASCII },
            urlSession: makeMockURLSession()
        )
        let asciiStore = GlinkStore(configuration: asciiConfig)
        let truncatedASCII = try #require(await asciiStore.collectDiagnostics())
        #expect(truncatedASCII.utf8.count <= GlinkStore.maxDiagnosticsBytes)
        #expect(truncatedASCII.hasSuffix(GlinkStore.diagnosticsTruncationMarker))
        #expect(GlinkStore.sanitizeDiagnostics(truncatedASCII) == truncatedASCII)

        // 3) Oversized multi-byte UTF-8 (emoji) truncates cleanly on Character boundaries.
        let oversizedEmoji = String(repeating: "🚀", count: 9_000) // 36,000 UTF-8 bytes
        let truncatedEmoji = try #require(GlinkStore.sanitizeDiagnostics(oversizedEmoji))
        #expect(truncatedEmoji.utf8.count <= GlinkStore.maxDiagnosticsBytes)
        #expect(truncatedEmoji.hasSuffix(GlinkStore.diagnosticsTruncationMarker))
        #expect(GlinkStore.sanitizeDiagnostics(truncatedEmoji) == truncatedEmoji)

        // 4) Secret spanning the 32 KB boundary is redacted before truncation so no fragment leaks.
        let prefix = String(repeating: "a", count: GlinkStore.maxDiagnosticsBytes - 20)
        let boundarySecret = prefix + " glk_desk_boundarySecretToken1234567890"
        let truncatedBoundary = try #require(GlinkStore.sanitizeDiagnostics(boundarySecret))
        #expect(truncatedBoundary.utf8.count <= GlinkStore.maxDiagnosticsBytes)
        #expect(!truncatedBoundary.contains("glk_"))
        #expect(!truncatedBoundary.contains("boundarySecret"))
    }

    @Test("submitReport attaches exact precollected snapshot without silently re-collecting")
    @MainActor
    func submitReportHonorsExactPrecollectedSnapshot() async throws {
        let host = makeHost("diag-snapshot")
        defer { MockHTTPStore.shared.unregister(hosts: [host]) }

        let submittedContents = AtomicBox<[String]>([])
        MockHTTPStore.shared.register(hosts: [host]) { req in
            let body = try req.jsonObject()
            let title = body["title"] as? String ?? ""
            let content = body["content"] as? String ?? ""
            submittedContents.mutate { $0.append(content) }
            return createdRequestJSON(title: title, content: content)
        }

        let providerOutput = AtomicBox<String?>("Snapshot 1: /Users/alice/app.log")
        let providerCalls = AtomicBox(0)

        let config = try GlinkConfiguration(
            baseURL: URL(string: "https://\(host)/api/glink")!,
            tokenStore: GlinkMemoryTokenStore(),
            diagnosticsProvider: {
                providerCalls.mutate { $0 += 1 }
                return providerOutput.get()
            },
            urlSession: makeMockURLSession()
        )
        let store = GlinkStore(configuration: config)

        // 1) User previews diagnostics -> sanitized Snapshot 1.
        let previewed = try #require(await store.collectDiagnostics())
        #expect(providerCalls.get() == 1)
        #expect(previewed == "Snapshot 1: /Users/[REDACTED]/app.log")

        // Provider changes after preview; submit MUST send exact previewed snapshot without re-collecting.
        providerOutput.set("Snapshot 2: UNPREVIEWED NEW DATA")
        _ = try await store.submitReport(
            title: "Previewed report",
            content: "Crash details",
            includeDiagnostics: true,
            precollectedDiagnostics: previewed
        )
        #expect(providerCalls.get() == 1)
        let firstBody = try #require(submittedContents.get().last)
        #expect(firstBody.contains("Snapshot 1: /Users/[REDACTED]/app.log"))
        #expect(!firstBody.contains("UNPREVIEWED NEW DATA"))

        // 2) User previewed empty diagnostics ("") -> submit MUST NOT re-collect fresh un-previewed text.
        _ = try await store.submitReport(
            title: "Previewed empty report",
            content: "No diag body",
            includeDiagnostics: true,
            precollectedDiagnostics: ""
        )
        #expect(providerCalls.get() == 1)
        #expect(submittedContents.get().last == "No diag body")
    }

    @Test("composeReportContent computes longest backtick run + 1 so 4+ backticks cannot escape the fence")
    func composeReportContentComputesDynamicBacktickFence() {
        let plain = GlinkStore.composeReportContent("Body", diagnostics: "plain text")
        #expect(plain == "Body\n\n---\n### Diagnostics\n```\nplain text\n```")

        let twoTicks = GlinkStore.composeReportContent("Body", diagnostics: "has ``two`` ticks")
        #expect(twoTicks == "Body\n\n---\n### Diagnostics\n```\nhas ``two`` ticks\n```")

        let threeTicks = GlinkStore.composeReportContent("Body", diagnostics: "has ```three``` ticks")
        #expect(threeTicks == "Body\n\n---\n### Diagnostics\n````\nhas ```three``` ticks\n````")

        let fourTicks = GlinkStore.composeReportContent("Body", diagnostics: "attempt ````\n# Injected\n```` escape")
        #expect(fourTicks == "Body\n\n---\n### Diagnostics\n`````\nattempt ````\n# Injected\n```` escape\n`````")

        let mixedRuns = GlinkStore.composeReportContent("Body", diagnostics: "a ``` b `````` c ````")
        let expectedFence = String(repeating: "`", count: 7)
        #expect(mixedRuns == "Body\n\n---\n### Diagnostics\n\(expectedFence)\na ``` b `````` c ````\n\(expectedFence)")
    }

    @Test("preferredCategoryID prefers exact case-insensitive match before substring fallback")
    func preferredCategoryIDPrefersExactMatchOverSubstring() {
        let categories = [
            GlinkCategory(id: "cat_debug", name: "Debug"),
            GlinkCategory(id: "cat_bug", name: "Bug"),
            GlinkCategory(id: "cat_feature", name: "Feature Request"),
        ]

        // "Bug" must select exact "Bug", NOT earlier substring match "Debug".
        #expect(GlinkReportSheet.preferredCategoryID(matching: "Bug", in: categories) == "cat_bug")
        #expect(GlinkReportSheet.preferredCategoryID(matching: "  bug  ", in: categories) == "cat_bug")
        #expect(GlinkReportSheet.preferredCategoryID(matching: "DEBUG", in: categories) == "cat_debug")

        // Falls back to case-insensitive substring when no exact match exists.
        #expect(GlinkReportSheet.preferredCategoryID(matching: "feature", in: categories) == "cat_feature")

        let onlyDebug = [
            GlinkCategory(id: "cat_feature", name: "Feature"),
            GlinkCategory(id: "cat_debug", name: "Debug Tools"),
        ]
        #expect(GlinkReportSheet.preferredCategoryID(matching: "Bug", in: onlyDebug) == "cat_debug")

        // Nil, empty, or unmatched returns nil.
        #expect(GlinkReportSheet.preferredCategoryID(matching: nil, in: categories) == nil)
        #expect(GlinkReportSheet.preferredCategoryID(matching: "   ", in: categories) == nil)
        #expect(GlinkReportSheet.preferredCategoryID(matching: "Billing", in: categories) == nil)
    }
}
