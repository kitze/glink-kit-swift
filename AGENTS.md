# GlinkKit (`glink-kit-swift`)

Reusable native Apple Swift 6 / SwiftUI package (`macOS 14+`, `iOS 17+`, `swift-tools-version: 6.0`) implementing the Glink Host BFF (Section 2) and Desktop Protocol (Section 3) wire contract.

## Architecture

- `Sources/GlinkCore/` — Headless Foundation + Security target (`GlinkTypes.swift`, `GlinkTokenStore.swift`, `GlinkConfig.swift`, `GlinkClient.swift`, `GlinkStore.swift`).
- `Sources/GlinkKit/` — SwiftUI UI target (`GlinkKit.swift`, `UI/GlinkBellButton.swift`, `UI/GlinkNotificationsPopover.swift`, `UI/GlinkReportSheet.swift`, `UI/GlinkClaimSheet.swift`).
- `Tests/GlinkKitTests/` — `URLProtocol`-mocked unit tests covering all wire endpoints, security invariants, optimistic updates + targeted rollback, desktop OTP auth, RFC 8252 OAuth polling, and 2-way claim handshakes.

## Invariants

1. **Zero external Swift dependencies** — Apple system frameworks only (`Foundation`, `Security`, `SwiftUI`, `UniformTypeIdentifiers`).
2. **Swift 6 strict concurrency** — keep `.swiftLanguageMode(.v6)` clean with zero warnings or errors.
3. **Never embed private Glink API keys.** Host BFF mode uses `/api/glink/*`. Intake v1 uses `/api/intake/v1/*` with a public Intake key and a Keychain reporter token for private access.
4. **Never follow 3xx redirects** — `GlinkNoRedirectDelegate` blocks automatic redirects on both BFF and upload sessions.
5. **Presigned PUT isolation** — never send `Authorization`, `X-ReleaseFlow-*`, `X-Requested-With`, or cookies to presigned `uploadUrl` targets.
6. **Seen vs. Manual Read** — viewing changelogs or opening threads marks `seen` only; never auto-mark `read`.
7. **Build & Test on macOS** — requires Apple Silicon / macOS 14+ with Swift 6.0+; run `swift build && swift test`.
