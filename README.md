# GlinkKit

Native Swift 6 / SwiftUI package for integrating Glink changelogs, bug/feature reporting, request threads, self-service desktop OTP auth, RFC 8252 system-browser Glink OAuth, and 2-way claim handshakes into macOS 14+ and iOS 17+ apps.

Zero third-party dependencies (`Foundation`, `Security`, `SwiftUI`, `UniformTypeIdentifiers` only).

## Products

- **`GlinkCore`** — Headless `Foundation` + `Security` client (`GlinkClient`), models, Keychain token storage (`GlinkKeychainTokenStore`), configuration helpers (`GlinkConfiguration`), and `@Observable` state store (`GlinkStore`).
- **`GlinkKit`** — Re-exports `GlinkCore` and provides native SwiftUI views:
  - `GlinkBellButton`
  - `GlinkNotificationsPopover` & `GlinkThreadView`
  - `GlinkReportSheet`
  - `GlinkClaimSheet`

## Quick Start (ReleaseFlow Desktop Apps)

```swift
import GlinkKit
import SwiftUI

let glinkConfig = try GlinkConfiguration.releaseFlow(
    username: "kitze",
    slug: "supermac",
    licenseKeyProvider: { await LicenseStore.shared.licenseKey },
    activationIDProvider: { await LicenseStore.shared.activationID },
    deepLinkScheme: "supermac"
)

@MainActor
let glinkStore = GlinkStore(configuration: glinkConfig)

struct ToolbarView: View {
    var body: some View {
        HStack {
            GlinkBellButton(store: glinkStore)
        }
    }
}
```

## Opening Report Sheet Directly (Spotlight / Menu Bar)

```swift
.sheet(isPresented: $showReportSheet) {
    GlinkReportSheet(store: glinkStore)
}
```

## Security & Protocol Guarantees

- **Zero API keys in client binaries**: communicates exclusively with your host BFF (`/api/glink/*`).
- **Ephemeral, cookie-free `URLSession`** with automatic 3xx redirect refusal (`REDIRECT_REJECTED`) so auth/license headers never leak across hosts.
- **Direct presigned R2/S3 uploads**: validates MIME type + 10 MiB image / 100 MiB video limits, validates `uploadUrl` scheme/host, and `PUT`s raw bytes with zero auth headers or cookies.
- **Path & URL validation**: validates `requestID` against `^[A-Za-z0-9_-]{1,128}$` before path construction and validates `uploadUrl`, `authorizeUrl`, `claimUrl`, and `embedUrl` against `https://` (or loopback `http://localhost` / `127.0.0.1`).
- **RFC 8252 Desktop OAuth**: sends `X-Glink-Poll-Token` in a request header (never in the URL query string).
- **Seen vs. Manual Read**: opening `What's New` or a thread marks items `seen` only; red unread badges clear only on explicit `Mark read` / `Mark all read` or replying to a thread.
- **Keychain persistence**: desktop OTP device session tokens default to a per-app Keychain service (`"\(Bundle.main.bundleIdentifier ?? "so.glink.kit").glink"`). Pass `useDataProtectionKeychain: true` on signed macOS apps with a Keychain Access Groups entitlement to store with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (always enabled on iOS).
- **Device label**: `deviceName` defaults to `Host.current().localizedName` on macOS (or `ProcessInfo.processInfo.hostName` on iOS) and is sent to your host BFF during desktop OTP sign-in; pass a custom `deviceName` to override.

## Building & Testing

Requires macOS 14+ with Swift 6.0+:

```bash
swift build
swift test
```
