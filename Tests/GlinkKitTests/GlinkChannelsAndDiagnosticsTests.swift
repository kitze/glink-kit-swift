import Foundation
import GlinkCore
import GlinkKit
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
}
