import Foundation
import Observation

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Reactive `@Observable` state container for Glink changelogs, requests, threads, desktop OTP auth,
/// RFC 8252 system-browser OAuth, and 2-way claim handshakes.
@MainActor
@Observable
public final class GlinkStore {
    public let client: GlinkClient
    public let configuration: GlinkConfiguration

    public private(set) var digest: GlinkDigest?
    public private(set) var nextReportsCursor: String?
    public private(set) var submittedClaim: GlinkClaimLink?
    private var newsCheckedAt: String?
    private var repliesCheckedAt: String?
    // Row indicators use the checkpoint from before the tab opened, including pagination.
    private var newsSince: Date?
    private var repliesSince: Date?
    private var reportsFilter: GlinkRequestStatusFilter = .all

    public private(set) var status: GlinkStatus?
    public private(set) var changelogs: [GlinkChangelog] = []
    public private(set) var requests: [GlinkRequestListItem] = []
    public private(set) var activeThread: GlinkThread?

    public private(set) var needsDesktopAuth: Bool = false
    public private(set) var hasDesktopSession: Bool = false

    public private(set) var isLoadingStatus: Bool = false
    public private(set) var isLoadingChangelogs: Bool = false
    public private(set) var isLoadingRequests: Bool = false
    public private(set) var isLoadingThread: Bool = false
    public private(set) var isSubmitting: Bool = false
    public private(set) var oauthInProgress: Bool = false

    public var errorMessage: String?

    private var oauthTask: Task<GlinkAccountProfile, Error>?
    private var oauthGeneration: UInt64 = 0

    public init(configuration: GlinkConfiguration) {
        self.configuration = configuration
        self.client = GlinkClient(configuration: configuration)
    }

    public init(client: GlinkClient) {
        self.client = client
        self.configuration = client.configuration
    }

    // MARK: - Unread Counts

    public var unreadChangelogs: Int {
        if let status {
            return max(0, status.unreadChangelogs)
        }
        return changelogs.reduce(0) { $0 + ($1.read ? 0 : 1) }
    }

    public var unseenChangelogs: Int {
        if let status {
            return max(0, status.unseenChangelogs)
        }
        return changelogs.reduce(0) { $0 + ($1.seen ? 0 : 1) }
    }

    public var unreadRequests: Int {
        if let status {
            return max(0, status.unreadRequests)
        }
        return requests.reduce(0) { $0 + ($1.unread ? 1 : 0) }
    }

    public var totalUnread: Int {
        unreadChangelogs + unreadRequests
    }

    // MARK: - Loading

    @discardableResult
    public func refreshStatus() async -> GlinkStatus? {
        isLoadingStatus = true
        defer { isLoadingStatus = false }

        hasDesktopSession = await client.hasDesktopToken()

        do {
            let next: GlinkStatus
            if let settings = configuration.intakeSettings {
                next = try await refreshIntakeStatus(scope: settings.scope)
                if UserDefaults.standard.string(forKey: settings.scope + "/version") == nil {
                    UserDefaults.standard.set(configuration.appVersion, forKey: settings.scope + "/version")
                }
            } else {
                next = try await client.getStatus()
            }
            self.status = next
            self.needsDesktopAuth = false
            self.errorMessage = nil
            return next
        } catch let apiError as GlinkAPIError where apiError.isUnauthorized && !configuration.isIntake {
            self.needsDesktopAuth = true
            self.errorMessage = nil
            return nil
        } catch {
            self.errorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func loadChangelogs(
        limit: Int? = nil,
        channelSlug: String? = nil,
        appSlug: String? = nil
    ) async -> [GlinkChangelog] {
        isLoadingChangelogs = true
        defer { isLoadingChangelogs = false }

        do {
            let response = try await client.getChangelogs(
                limit: limit,
                channelSlug: channelSlug,
                appSlug: appSlug
            )
            if let settings = configuration.intakeSettings {
                newsSince = UserDefaults.standard.string(forKey: settings.scope + "/newsSince")
                    .flatMap(GlinkJSONCoding.parseISO8601)
            }
            self.changelogs = response.changelogs
            self.needsDesktopAuth = false
            self.errorMessage = nil
            if !configuration.isIntake, var currentStatus = self.status {
                currentStatus.unreadChangelogs = response.unreadCount
                currentStatus.unseenChangelogs = response.unseenCount
                currentStatus.totalUnread = currentStatus.unreadChangelogs + currentStatus.unreadRequests
                self.status = currentStatus
            }
            return response.changelogs
        } catch let apiError as GlinkAPIError where apiError.isUnauthorized && !configuration.isIntake {
            self.needsDesktopAuth = true
            self.errorMessage = nil
            return self.changelogs
        } catch {
            self.errorMessage = error.localizedDescription
            return self.changelogs
        }
    }

    @discardableResult
    public func loadRequests(status filter: GlinkRequestStatusFilter = .all) async -> [GlinkRequestListItem] {
        await loadRequests(status: filter, startingVisit: true)
    }

    @discardableResult
    package func loadRequests(
        status filter: GlinkRequestStatusFilter, startingVisit: Bool
    ) async -> [GlinkRequestListItem] {
        isLoadingRequests = true
        defer { isLoadingRequests = false }

        do {
            if let settings = configuration.intakeSettings {
                if startingVisit {
                    if repliesCheckedAt == nil { _ = await refreshStatus() }
                    repliesSince = UserDefaults.standard.string(forKey: settings.scope + "/repliesSince")
                        .flatMap(GlinkJSONCoding.parseISO8601)
                }
                reportsFilter = filter
                try await fetchReports(cursor: nil)
                if startingVisit && reportsFilter == filter && !Task.isCancelled {
                    markRepliesSeen()
                }
                return requests
            }
            let response = try await client.getRequests(status: filter)
            self.requests = response.requests
            self.needsDesktopAuth = false
            self.errorMessage = nil
            if var currentStatus = self.status {
                currentStatus.unreadRequests = response.unreadCount
                currentStatus.totalUnread = currentStatus.unreadChangelogs + currentStatus.unreadRequests
                self.status = currentStatus
            }
            return response.requests
        } catch let apiError as GlinkAPIError where apiError.isUnauthorized && !configuration.isIntake {
            self.needsDesktopAuth = true
            self.errorMessage = nil
            return self.requests
        } catch {
            self.errorMessage = error.localizedDescription
            return self.requests
        }
    }

    @discardableResult
    public func openThread(id: String) async -> GlinkThread? {
        isLoadingThread = true
        defer { isLoadingThread = false }

        do {
            let thread: GlinkThread
            if configuration.isIntake {
                if repliesCheckedAt == nil { _ = await refreshStatus() }
                thread = try await client.getReport(id: id).thread
                if !Task.isCancelled { markRepliesSeen() }
            } else {
                thread = try await client.getRequest(id: id)
            }
            self.activeThread = thread
            self.errorMessage = nil

            if let idx = self.requests.firstIndex(where: { $0.id == id }) {
                self.requests[idx].seen = thread.seen
                self.requests[idx].seenAt = thread.seenAt
                self.requests[idx].closed = thread.closed
                self.requests[idx].statusLabel = thread.statusLabel
                self.requests[idx].statusColor = thread.statusColor
                self.requests[idx].commentCount = thread.comments.count
                // Opening a thread records seen state only; read/unread state stays explicit.
            }
            return thread
        } catch let apiError as GlinkAPIError where apiError.isUnauthorized && !configuration.isIntake {
            self.needsDesktopAuth = true
            self.errorMessage = nil
            return nil
        } catch {
            self.errorMessage = error.localizedDescription
            return nil
        }
    }

    public func closeActiveThread() {
        activeThread = nil
    }

    // MARK: - Seen vs. Manual Read Semantics (Optimistic + Targeted Per-Item Rollback)

    private struct ChangelogStateSnapshot {
        let seen: Bool
        let seenAt: Date?
        let read: Bool
        let readAt: Date?
    }

    private struct RequestStateSnapshot {
        let seen: Bool
        let seenAt: Date?
        let read: Bool
        let readAt: Date?
        let unread: Bool
        let unreadReason: String?
    }

    /// Intake uses the checkpoint from before the news opened for this presentation.
    public func isNew(_ item: GlinkChangelog) -> Bool {
        guard configuration.isIntake else { return !item.read }
        return newsSince.map { item.publishedAt > $0 } ?? false
    }

    /// Advance the Intake checkpoint or mark BFF items seen. Manual read state is separate.
    public func markChangelogsSeen(ids: [String]? = nil) async {
        if let settings = configuration.intakeSettings {
            guard let newsCheckedAt else { return }
            UserDefaults.standard.set(newsCheckedAt, forKey: settings.scope + "/newsSince")
            for index in changelogs.indices { changelogs[index].seen = true }
            status?.unseenChangelogs = 0
            status?.unreadChangelogs = 0
            let remaining = unreadRequests
            status?.totalUnread = remaining
            return
        }
        let targetIDs: Set<String>
        if let ids {
            targetIDs = Set(ids)
        } else {
            targetIDs = Set(changelogs.filter { !$0.seen }.map(\.id))
        }
        guard !targetIDs.isEmpty || ids == nil else { return }

        let now = Date()
        var snapshots: [String: ChangelogStateSnapshot] = [:]
        var newlySeenCount = 0

        for idx in changelogs.indices where targetIDs.contains(changelogs[idx].id) {
            let item = changelogs[idx]
            snapshots[item.id] = ChangelogStateSnapshot(
                seen: item.seen,
                seenAt: item.seenAt,
                read: item.read,
                readAt: item.readAt
            )
            if !item.seen {
                newlySeenCount += 1
                changelogs[idx].seen = true
                changelogs[idx].seenAt = now
            }
        }

        if newlySeenCount > 0, var currentStatus = status {
            currentStatus.unseenChangelogs = max(0, currentStatus.unseenChangelogs - newlySeenCount)
            // Intentionally DO NOT touch currentStatus.unreadChangelogs or currentStatus.totalUnread!
            status = currentStatus
        }

        do {
            _ = try await client.markChangelogsSeen(ids: ids)
        } catch {
            // Targeted rollback ONLY for items modified by this call.
            for idx in changelogs.indices {
                if let snap = snapshots[changelogs[idx].id] {
                    changelogs[idx].seen = snap.seen
                    changelogs[idx].seenAt = snap.seenAt
                }
            }
            if newlySeenCount > 0, var currentStatus = status {
                currentStatus.unseenChangelogs += newlySeenCount
                status = currentStatus
            }
            errorMessage = error.localizedDescription
        }
    }

    /// Explicitly marks changelogs read (clears red badge) with optimistic UI update and targeted per-item rollback.
    public func markChangelogsRead(ids: [String]? = nil) async {
        let targetIDs: Set<String>
        if let ids {
            targetIDs = Set(ids)
        } else {
            targetIDs = Set(changelogs.filter { !$0.read }.map(\.id))
        }

        let now = Date()
        var snapshots: [String: ChangelogStateSnapshot] = [:]
        var newlyReadCount = 0
        var newlySeenCount = 0

        for idx in changelogs.indices where targetIDs.contains(changelogs[idx].id) {
            let item = changelogs[idx]
            snapshots[item.id] = ChangelogStateSnapshot(
                seen: item.seen,
                seenAt: item.seenAt,
                read: item.read,
                readAt: item.readAt
            )
            if !item.read {
                newlyReadCount += 1
                changelogs[idx].read = true
                changelogs[idx].readAt = now
            }
            if !item.seen {
                newlySeenCount += 1
                changelogs[idx].seen = true
                changelogs[idx].seenAt = item.seenAt ?? now
            }
        }

        let prevUnreadStatus = status?.unreadChangelogs
        let prevUnseenStatus = status?.unseenChangelogs
        if var currentStatus = status {
            if ids == nil {
                currentStatus.unreadChangelogs = 0
                currentStatus.unseenChangelogs = 0
            } else {
                currentStatus.unreadChangelogs = max(0, currentStatus.unreadChangelogs - newlyReadCount)
                currentStatus.unseenChangelogs = max(0, currentStatus.unseenChangelogs - newlySeenCount)
            }
            currentStatus.totalUnread = currentStatus.unreadChangelogs + currentStatus.unreadRequests
            status = currentStatus
        }

        do {
            _ = try await client.markChangelogsRead(ids: ids)
        } catch {
            // Targeted rollback ONLY for items modified by this call.
            for idx in changelogs.indices {
                if let snap = snapshots[changelogs[idx].id] {
                    changelogs[idx].seen = snap.seen
                    changelogs[idx].seenAt = snap.seenAt
                    changelogs[idx].read = snap.read
                    changelogs[idx].readAt = snap.readAt
                }
            }
            if var currentStatus = status {
                if ids == nil, let prevUnreadStatus, let prevUnseenStatus {
                    currentStatus.unreadChangelogs = prevUnreadStatus
                    currentStatus.unseenChangelogs = prevUnseenStatus
                } else {
                    currentStatus.unreadChangelogs += newlyReadCount
                    currentStatus.unseenChangelogs += newlySeenCount
                }
                currentStatus.totalUnread = currentStatus.unreadChangelogs + currentStatus.unreadRequests
                status = currentStatus
            }
            errorMessage = error.localizedDescription
        }
    }

    /// Explicitly marks changelogs unread (restores red badge) with optimistic UI update and targeted per-item rollback.
    public func markChangelogsUnread(ids: [String]) async {
        let targetIDs = Set(ids)
        guard !targetIDs.isEmpty else { return }

        var snapshots: [String: ChangelogStateSnapshot] = [:]
        var newlyUnreadCount = 0

        for idx in changelogs.indices where targetIDs.contains(changelogs[idx].id) {
            let item = changelogs[idx]
            snapshots[item.id] = ChangelogStateSnapshot(
                seen: item.seen,
                seenAt: item.seenAt,
                read: item.read,
                readAt: item.readAt
            )
            if item.read {
                newlyUnreadCount += 1
                changelogs[idx].read = false
                changelogs[idx].readAt = nil
            }
        }

        if newlyUnreadCount > 0, var currentStatus = status {
            currentStatus.unreadChangelogs += newlyUnreadCount
            currentStatus.totalUnread = currentStatus.unreadChangelogs + currentStatus.unreadRequests
            status = currentStatus
        }

        do {
            _ = try await client.markChangelogsUnread(ids: ids)
        } catch {
            for idx in changelogs.indices {
                if let snap = snapshots[changelogs[idx].id] {
                    changelogs[idx].read = snap.read
                    changelogs[idx].readAt = snap.readAt
                }
            }
            if newlyUnreadCount > 0, var currentStatus = status {
                currentStatus.unreadChangelogs = max(0, currentStatus.unreadChangelogs - newlyUnreadCount)
                currentStatus.totalUnread = currentStatus.unreadChangelogs + currentStatus.unreadRequests
                status = currentStatus
            }
            errorMessage = error.localizedDescription
        }
    }

    /// Explicitly marks a single request thread read with optimistic update and targeted rollback.
    public func markRequestRead(id: String) async {
        let now = Date()
        var listSnapshot: RequestStateSnapshot?
        var threadSnapshot: RequestStateSnapshot?
        var wasUnread = false

        if let idx = requests.firstIndex(where: { $0.id == id }) {
            let item = requests[idx]
            listSnapshot = RequestStateSnapshot(
                seen: item.seen,
                seenAt: item.seenAt,
                read: item.read,
                readAt: item.readAt,
                unread: item.unread,
                unreadReason: item.unreadReason
            )
            wasUnread = item.unread
            requests[idx].seen = true
            requests[idx].seenAt = item.seenAt ?? now
            requests[idx].read = true
            requests[idx].readAt = now
            requests[idx].unread = false
            requests[idx].unreadReason = nil
        }

        if var thread = activeThread, thread.id == id {
            threadSnapshot = RequestStateSnapshot(
                seen: thread.seen,
                seenAt: thread.seenAt,
                read: thread.read,
                readAt: thread.readAt,
                unread: thread.unread,
                unreadReason: thread.unreadReason
            )
            if listSnapshot == nil {
                wasUnread = thread.unread
            }
            thread.seen = true
            thread.seenAt = thread.seenAt ?? now
            thread.read = true
            thread.readAt = now
            thread.unread = false
            thread.unreadReason = nil
            activeThread = thread
        }

        if wasUnread, var currentStatus = status {
            currentStatus.unreadRequests = max(0, currentStatus.unreadRequests - 1)
            currentStatus.totalUnread = currentStatus.unreadChangelogs + currentStatus.unreadRequests
            status = currentStatus
        }

        do {
            _ = try await client.markRequestRead(id: id)
        } catch {
            if let snap = listSnapshot, let idx = requests.firstIndex(where: { $0.id == id }) {
                requests[idx].seen = snap.seen
                requests[idx].seenAt = snap.seenAt
                requests[idx].read = snap.read
                requests[idx].readAt = snap.readAt
                requests[idx].unread = snap.unread
                requests[idx].unreadReason = snap.unreadReason
            }
            if let snap = threadSnapshot, var thread = activeThread, thread.id == id {
                thread.seen = snap.seen
                thread.seenAt = snap.seenAt
                thread.read = snap.read
                thread.readAt = snap.readAt
                thread.unread = snap.unread
                thread.unreadReason = snap.unreadReason
                activeThread = thread
            }
            if wasUnread, var currentStatus = status {
                currentStatus.unreadRequests += 1
                currentStatus.totalUnread = currentStatus.unreadChangelogs + currentStatus.unreadRequests
                status = currentStatus
            }
            errorMessage = error.localizedDescription
        }
    }

    /// Explicitly marks a single request thread unread with optimistic update and targeted rollback.
    public func markRequestUnread(id: String) async {
        var listSnapshot: RequestStateSnapshot?
        var threadSnapshot: RequestStateSnapshot?
        var becameUnread = false

        if let idx = requests.firstIndex(where: { $0.id == id }) {
            let item = requests[idx]
            listSnapshot = RequestStateSnapshot(
                seen: item.seen,
                seenAt: item.seenAt,
                read: item.read,
                readAt: item.readAt,
                unread: item.unread,
                unreadReason: item.unreadReason
            )
            becameUnread = !item.unread
            requests[idx].read = false
            requests[idx].readAt = nil
            requests[idx].unread = true
        }

        if var thread = activeThread, thread.id == id {
            threadSnapshot = RequestStateSnapshot(
                seen: thread.seen,
                seenAt: thread.seenAt,
                read: thread.read,
                readAt: thread.readAt,
                unread: thread.unread,
                unreadReason: thread.unreadReason
            )
            if listSnapshot == nil {
                becameUnread = !thread.unread
            }
            thread.read = false
            thread.readAt = nil
            thread.unread = true
            activeThread = thread
        }

        if becameUnread, var currentStatus = status {
            currentStatus.unreadRequests += 1
            currentStatus.totalUnread = currentStatus.unreadChangelogs + currentStatus.unreadRequests
            status = currentStatus
        }

        do {
            _ = try await client.markRequestUnread(id: id)
        } catch {
            if let snap = listSnapshot, let idx = requests.firstIndex(where: { $0.id == id }) {
                requests[idx].read = snap.read
                requests[idx].readAt = snap.readAt
                requests[idx].unread = snap.unread
            }
            if let snap = threadSnapshot, var thread = activeThread, thread.id == id {
                thread.read = snap.read
                thread.readAt = snap.readAt
                thread.unread = snap.unread
                activeThread = thread
            }
            if becameUnread, var currentStatus = status {
                currentStatus.unreadRequests = max(0, currentStatus.unreadRequests - 1)
                currentStatus.totalUnread = currentStatus.unreadChangelogs + currentStatus.unreadRequests
                status = currentStatus
            }
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Reporting, Replies & State Transitions

    @discardableResult
    public func uploadAttachment(
        data: Data,
        fileName: String,
        mimeType: String,
        emailProof: String? = nil
    ) async throws -> GlinkUploadedAttachment {
        try await client.uploadFile(
            data: data,
            fileName: fileName,
            mimeType: mimeType,
            emailProof: emailProof
        )
    }

    /// Maximum UTF-8 byte size for sanitized diagnostics attached to a report (32 KB).
    public nonisolated static let maxDiagnosticsBytes: Int = 32 * 1024

    /// Suffix appended when diagnostics are truncated to `maxDiagnosticsBytes`.
    public nonisolated static let diagnosticsTruncationMarker: String = "\n... [truncated]"

    /// Whether the configured client supplies an opt-in diagnostics provider.
    public var hasDiagnosticsProvider: Bool {
        configuration.diagnosticsProvider != nil
    }

    /// Sanitizes raw diagnostics text by redacting home directory usernames (`/Users/<name>/`, `/home/<name>/`),
    /// email addresses, and common secret/token prefixes (`glk_`, `sk-`, `ghp_`, `gho_`, `Bearer <token>`),
    /// then capping the UTF-8 byte length at `maxBytes` (default 32 KB) with a truncation marker.
    ///
    /// Idempotent: running this again on already-sanitized output returns the same string.
    public nonisolated static func sanitizeDiagnostics(
        _ raw: String,
        maxBytes: Int = maxDiagnosticsBytes
    ) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxBytes > 0 else {
            return nil
        }

        var sanitized = trimmed.replacing(
            #/(?i)X-Glink-(Reporter-Token|Intake-Key)[:= \t]+[^\r\n]+/#,
            with: "[REDACTED]"
        )

        // 1. Redact macOS/Linux home directory usernames: /Users/<name> and /home/<name>
        sanitized = sanitized.replacing(
            #/(^|[^A-Za-z0-9._-])(/Users/|/home/)(?!\[REDACTED\](?=[/\s"'`<>|;,)\]]|$))[^/\s"'`<>|;,)\]]+/#
        ) { match in
            "\(match.output.1)\(match.output.2)[REDACTED]"
        }

        // 2. Redact Authorization Bearer tokens (case-insensitive, single-line)
        sanitized = sanitized.replacing(
            #/(?i)\b(Bearer)([ \t]+)(?!\[REDACTED\](?=[\s"'`,;)}\]]|$))[^\s"'`,;)}\]]+/#
        ) { match in
            "\(match.output.1)\(match.output.2)[REDACTED]"
        }

        // 3. Redact common secret token prefixes (glk_, sk-, ghp_, gho_)
        sanitized = sanitized.replacing(
            #/(^|[^A-Za-z0-9_-])(?:gl_intake_|glc_|glk_|sk-|ghp_|gho_)[A-Za-z0-9._-]{2,}[A-Za-z0-9_-]/#
        ) { match in
            "\(match.output.1)[REDACTED_TOKEN]"
        }

        // 4. Redact email addresses
        sanitized = sanitized.replacing(
            #/(^|[^A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}\b/#
        ) { match in
            "\(match.output.1)[REDACTED_EMAIL]"
        }

        let capped = truncateToUTF8Bytes(sanitized, maxBytes: maxBytes)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return capped.isEmpty ? nil : capped
    }

    private nonisolated static func truncateToUTF8Bytes(_ string: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        guard string.utf8.count > maxBytes else { return string }

        let marker = diagnosticsTruncationMarker
        let markerBytes = marker.utf8.count
        guard maxBytes > markerBytes else {
            return prefixFittingUTF8Bytes(string, maxBytes: maxBytes)
        }

        let prefixBudget = maxBytes - markerBytes
        var truncated = prefixFittingUTF8Bytes(string, maxBytes: prefixBudget)
        while let last = truncated.last, last.isWhitespace || last.isNewline {
            truncated.removeLast()
        }
        return truncated + marker
    }

    private nonisolated static func prefixFittingUTF8Bytes(_ string: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        guard string.utf8.count > maxBytes else { return string }

        var byteCount = 0
        var endIndex = string.startIndex
        for index in string.indices {
            let charBytes = string[index].utf8.count
            if byteCount + charBytes > maxBytes {
                break
            }
            byteCount += charBytes
            endIndex = string.index(after: index)
        }
        return String(string[..<endIndex])
    }

    private nonisolated static func longestBacktickRun(in text: String) -> Int {
        var longest = 0
        var current = 0
        for scalar in text.unicodeScalars {
            if scalar == "`" {
                current += 1
                if current > longest {
                    longest = current
                }
            } else {
                current = 0
            }
        }
        return longest
    }

    private var diagnosticsLimit: Int {
        configuration.isIntake ? 8_000 : Self.maxDiagnosticsBytes
    }

    /// Runs `configuration.diagnosticsProvider` off the main thread on a utility background task,
    /// applying built-in redaction and the Intake (8 KB) or BFF (32 KiB) cap.
    /// Returns a sanitized non-empty string, or `nil` when unconfigured, empty, or cancelled.
    public func collectDiagnostics() async -> String? {
        guard let provider = configuration.diagnosticsProvider else {
            return nil
        }
        let limit = diagnosticsLimit
        let detached = Task.detached(priority: .utility) { () -> String? in
            guard !Task.isCancelled else { return nil }
            guard let raw = await provider() else { return nil }
            guard !Task.isCancelled else { return nil }
            return Self.sanitizeDiagnostics(raw, maxBytes: limit)
        }
        return await withTaskCancellationHandler {
            await detached.value
        } onCancel: {
            detached.cancel()
        }
    }

    /// Appends an optional sanitized diagnostics block to a report body cleanly without breaking markdown fences.
    public nonisolated static func composeReportContent(_ content: String, diagnostics: String?) -> String {
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawDiagnostics = diagnostics?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawDiagnostics.isEmpty else {
            return trimmedContent
        }
        let fenceLength = max(3, Self.longestBacktickRun(in: rawDiagnostics) + 1)
        let fence = String(repeating: "`", count: fenceLength)
        return "\(trimmedContent)\n\n---\n### Diagnostics\n\(fence)\n\(rawDiagnostics)\n\(fence)"
    }

    /// Prepare exactly the text that will be sent before starting single-use uploads.
    package func prepareReportContent(
        title: String, content: String, includeDiagnostics: Bool, precollectedDiagnostics: String?
    ) async throws -> String {
        let resolvedDiagnostics: String?
        if includeDiagnostics {
            if let precollected = precollectedDiagnostics {
                // Always honor the exact previewed/approved snapshot without re-collecting un-previewed data.
                resolvedDiagnostics = Self.sanitizeDiagnostics(precollected, maxBytes: diagnosticsLimit)
            } else {
                resolvedDiagnostics = await collectDiagnostics()
            }
        } else {
            resolvedDiagnostics = nil
        }

        let finalContent = Self.composeReportContent(content, diagnostics: resolvedDiagnostics)

        if configuration.isIntake {
            guard title.count <= 200 else {
                throw GlinkAPIError(status: 400, message: "Shorten the title to 200 characters.")
            }
            guard finalContent.count <= 10_000 else {
                throw GlinkAPIError(status: 400, message: "Details and diagnostics must fit within 10,000 characters.")
            }
        }
        return finalContent
    }

    @discardableResult
    public func submitReport(
        title: String,
        content: String,
        categoryId: String? = nil,
        imageIds: [String] = [],
        meta: [String: GlinkJSONValue]? = nil,
        emailProof: String? = nil,
        includeDiagnostics: Bool = false,
        precollectedDiagnostics: String? = nil,
        reporterEmail: String? = nil
    ) async throws -> GlinkCreatedRequest {
        isSubmitting = true
        defer { isSubmitting = false }

        let finalContent = try await prepareReportContent(
            title: title, content: content, includeDiagnostics: includeDiagnostics,
            precollectedDiagnostics: precollectedDiagnostics
        )

        do {
            let created: GlinkCreatedRequest
            if let settings = configuration.intakeSettings {
                let submission = try await client.submitReport(
                    title: title, content: finalContent, reporterEmail: reporterEmail,
                    categoryId: categoryId, attachmentIds: imageIds, meta: meta
                )
                submittedClaim = submission.link
                let report = submission.report
                created = GlinkCreatedRequest(
                    id: report.id, title: report.title, content: report.content ?? finalContent,
                    createdAt: report.createdAt, updatedAt: report.updatedAt ?? report.createdAt,
                    isPublic: report.public ?? false, closed: report.closed, locked: report.locked,
                    projectId: settings.project, requestCategoryId: categoryId, category: report.category,
                    statusLabel: report.status, claimed: report.claimed ?? false
                )
            } else {
                created = try await client.createRequest(
                    GlinkCreateRequestInput(
                        title: title,
                        content: finalContent,
                        categoryId: categoryId,
                        imageIds: imageIds.isEmpty ? nil : imageIds,
                        meta: meta,
                        emailProof: emailProof
                    )
                )
            }
            errorMessage = nil

            let listItem = GlinkRequestListItem(
                id: created.id,
                title: created.title,
                contentPreview: String(created.content.prefix(280)),
                createdAt: created.createdAt,
                updatedAt: created.updatedAt,
                closed: created.closed,
                isPublic: created.isPublic,
                statusLabel: created.statusLabel,
                statusColor: nil,
                category: created.category,
                commentCount: 0,
                claimed: created.claimed,
                seen: true,
                seenAt: created.createdAt,
                read: true,
                readAt: created.createdAt,
                unread: false,
                unreadReason: nil
            )
            requests.removeAll { $0.id == created.id }
            requests.insert(listItem, at: 0)
            return created
        } catch let apiError as GlinkAPIError where apiError.isUnauthorized && !configuration.isIntake {
            needsDesktopAuth = true
            throw apiError
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    public func replyToThread(
        requestId: String,
        text: String,
        imageIds: [String] = []
    ) async throws -> GlinkComment {
        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let comment: GlinkComment
            if configuration.isIntake {
                comment = try await client.reply(to: requestId, text: text, attachmentIds: imageIds).comment
            } else {
                comment = try await client.addComment(
                    requestId: requestId,
                    text: text,
                    imageIds: imageIds.isEmpty ? nil : imageIds
                )
            }
            errorMessage = nil
            let now = comment.createdAt

            var clearedUnread = false
            if let idx = requests.firstIndex(where: { $0.id == requestId }) {
                if requests[idx].unread {
                    clearedUnread = true
                }
                requests[idx].commentCount += 1
                requests[idx].updatedAt = now
                requests[idx].lastCommentAt = now
                requests[idx].lastCommentByOwner = false
                requests[idx].seen = true
                requests[idx].seenAt = now
                requests[idx].read = true
                requests[idx].readAt = now
                requests[idx].unread = false
                requests[idx].unreadReason = nil
            }

            if var thread = activeThread, thread.id == requestId {
                if !clearedUnread && thread.unread {
                    clearedUnread = true
                }
                thread.comments.append(comment)
                thread.updatedAt = now
                thread.seen = true
                thread.seenAt = now
                thread.read = true
                thread.readAt = now
                thread.unread = false
                thread.unreadReason = nil
                activeThread = thread
            }

            if clearedUnread, var currentStatus = status {
                currentStatus.unreadRequests = max(0, currentStatus.unreadRequests - 1)
                currentStatus.totalUnread = currentStatus.unreadChangelogs + currentStatus.unreadRequests
                status = currentStatus
            }

            return comment
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    public func toggleClosed(requestId: String) async throws -> GlinkCloseReopenResponse {
        let isCurrentlyClosed: Bool
        if let thread = activeThread, thread.id == requestId {
            isCurrentlyClosed = thread.closed
        } else if let item = requests.first(where: { $0.id == requestId }) {
            isCurrentlyClosed = item.closed
        } else {
            isCurrentlyClosed = false
        }

        do {
            let result = isCurrentlyClosed
                ? try await client.reopenRequest(id: requestId)
                : try await client.closeRequest(id: requestId)
            errorMessage = nil

            let nextStatusLabel = result.closed ? "Closed" : "Open"
            if let idx = requests.firstIndex(where: { $0.id == requestId }) {
                requests[idx].closed = result.closed
                requests[idx].statusLabel = nextStatusLabel
            }
            if var thread = activeThread, thread.id == requestId {
                thread.closed = result.closed
                thread.statusLabel = nextStatusLabel
                activeThread = thread
            }
            return result
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Reporting Email Verification

    public func startEmailVerification() async throws -> GlinkVerifyStart {
        do {
            let challenge = try await client.startVerify()
            errorMessage = nil
            return challenge
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    public nonisolated static func isValidVerificationCode(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    @discardableResult
    public func confirmEmailVerification(challengeId: String, code: String) async throws -> GlinkVerifyConfirm {
        do {
            guard Self.isValidVerificationCode(code) else {
                throw GlinkAPIError(status: 400, message: "Enter the six-digit code.")
            }
            let result = try await client.confirmVerify(challengeId: challengeId, code: code)
            guard result.verified else {
                throw GlinkAPIError(status: 400, message: "Code not accepted. Try again.")
            }
            await refreshStatus()
            return result
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Desktop Self-Service OTP Auth

    @discardableResult
    public func startDesktopAuth(email: String) async throws -> GlinkVerifyStart {
        do {
            let start = try await client.startDesktopAuth(email: email)
            errorMessage = nil
            return start
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    public func confirmDesktopAuth(
        challengeId: String,
        email: String,
        code: String
    ) async throws -> GlinkDesktopAuthSession {
        do {
            let session = try await client.confirmDesktopAuth(
                challengeId: challengeId,
                email: email,
                code: code
            )
            self.needsDesktopAuth = false
            self.hasDesktopSession = true
            self.errorMessage = nil
            _ = await refreshStatus()
            return session
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    public func signOutDesktop() async throws {
        cancelConnectGlinkAccount()
        do {
            _ = try await client.signOutDesktop()
            self.hasDesktopSession = false
            self.status = nil
            self.changelogs = []
            self.requests = []
            self.activeThread = nil
            self.needsDesktopAuth = true
            self.errorMessage = nil
        } catch let apiError as GlinkAPIError where apiError.isUnauthorized && !configuration.isIntake {
            self.hasDesktopSession = false
            self.status = nil
            self.changelogs = []
            self.requests = []
            self.activeThread = nil
            self.needsDesktopAuth = true
            self.errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - Glink Account OAuth (RFC 8252 System Browser) & Disconnect

    @discardableResult
    public func connectGlinkAccount(
        pollInterval: Duration = .milliseconds(1500),
        timeout: Duration = .seconds(300)
    ) async throws -> GlinkAccountProfile {
        cancelConnectGlinkAccount()
        oauthGeneration &+= 1
        let generation = oauthGeneration
        oauthInProgress = true
        errorMessage = nil

        let task = Task<GlinkAccountProfile, Error> { @MainActor in
            let start = try await self.client.startDesktopOAuth(
                deepLinkScheme: self.configuration.deepLinkScheme
            )
            let authorizeURL = try GlinkValidator.validateSafeRemoteURL(
                start.authorizeUrl,
                errorCode: "INVALID_AUTHORIZE_URL"
            )
            await self.openExternalURL(authorizeURL)

            let clock = ContinuousClock()
            let timeoutDeadline = clock.now.advanced(by: timeout)

            while !Task.isCancelled {
                if clock.now >= timeoutDeadline || Date() >= start.expiresAt {
                    throw GlinkAPIError(
                        status: 408,
                        code: "OAUTH_TIMEOUT",
                        message: "Glink sign-in timed out."
                    )
                }

                try await Task.sleep(for: pollInterval)
                try Task.checkCancellation()

                let poll = try await self.client.pollDesktopOAuth(pollToken: start.pollToken)
                switch poll.status {
                case .pending, .unknown:
                    continue
                case .completed:
                    let refreshed = await self.refreshStatus()
                    if let account = poll.account ?? refreshed?.glinkAccount {
                        return account
                    }
                    throw GlinkAPIError(
                        status: 500,
                        code: "OAUTH_MISSING_ACCOUNT",
                        message: "Glink sign-in completed without account details."
                    )
                case .failed:
                    throw GlinkAPIError(
                        status: 400,
                        code: "OAUTH_FAILED",
                        message: poll.error ?? "Glink sign-in failed."
                    )
                }
            }

            throw CancellationError()
        }

        self.oauthTask = task
        defer {
            if self.oauthGeneration == generation {
                self.oauthInProgress = false
                self.oauthTask = nil
            }
        }

        do {
            return try await task.value
        } catch {
            if error is CancellationError || Task.isCancelled || task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            if self.oauthGeneration == generation {
                self.errorMessage = error.localizedDescription
            }
            throw error
        }
    }

    public func cancelConnectGlinkAccount() {
        oauthGeneration &+= 1
        oauthTask?.cancel()
        oauthTask = nil
        oauthInProgress = false
    }

    public func disconnectAccount() async throws {
        do {
            _ = try await client.disconnectAccount()
            errorMessage = nil
            if var currentStatus = status {
                currentStatus.glinkAccount = nil
                status = currentStatus
            }
            _ = await refreshStatus()
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - 2-Way Claim Handshake

    @discardableResult
    public func startClaimHandoff() async throws -> GlinkClaimHandoff {
        do {
            let handoff = try await client.startClaimHandoff()
            errorMessage = nil
            return handoff
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    public func previewClaim(handoffToken: String) async throws -> GlinkClaimPreview {
        do {
            let preview = try await client.previewClaim(handoffToken: handoffToken)
            errorMessage = nil
            return preview
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    @discardableResult
    public func confirmClaim(
        handoffToken: String,
        requestIds: [String],
        dismissIds: [String] = []
    ) async throws -> GlinkClaimConfirmResult {
        do {
            let result = try await client.confirmClaim(
                handoffToken: handoffToken,
                requestIds: requestIds,
                dismissIds: dismissIds
            )
            errorMessage = nil
            if !result.claimedIds.isEmpty {
                let claimedSet = Set(result.claimedIds)
                for idx in requests.indices where claimedSet.contains(requests[idx].id) {
                    requests[idx].claimed = true
                }
                if var thread = activeThread, claimedSet.contains(thread.id) {
                    thread.claimed = true
                    activeThread = thread
                }
            }
            if !result.dismissedIds.isEmpty {
                let dismissedSet = Set(result.dismissedIds)
                requests.removeAll { dismissedSet.contains($0.id) }
                if let thread = activeThread, dismissedSet.contains(thread.id) {
                    activeThread = nil
                }
            }
            return result
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    // MARK: - External URL Helper

    public func openClaimLink(_ link: GlinkClaimLink) async throws {
        try configuration.validateClaimURL(link.claimUrl)
        await openValidatedURL(link.claimUrl)
    }

    public func openExternalURL(_ url: URL) async {
        if configuration.isIntake, url.path().hasPrefix("/claim/") {
            do { try configuration.validateClaimURL(url) }
            catch { return }
        }
        guard let safeURL = try? GlinkValidator.validateSafeRemoteURL(url.absoluteString) else {
            return
        }
        await openValidatedURL(safeURL)
    }

    private func openValidatedURL(_ safeURL: URL) async {
        if let customOpener = configuration.openExternalURL {
            await customOpener(safeURL)
            return
        }
        #if canImport(AppKit)
        NSWorkspace.shared.open(safeURL)
        #elseif canImport(UIKit)
        await UIApplication.shared.open(safeURL)
        #endif
    }
}

extension GlinkStore {
    // Intake accepts one "since" per request. Share a poll until the checkpoints diverge.
    private func refreshIntakeStatus(scope: String) async throws -> GlinkStatus {
        let defaults = UserDefaults.standard
        let legacy = defaults.string(forKey: scope + "/since")
        let newsKey = scope + "/newsSince"
        let repliesKey = scope + "/repliesSince"
        let newsStart = defaults.string(forKey: newsKey) ?? legacy
        let repliesStart = defaults.string(forKey: repliesKey) ?? legacy
        let news = try await client.getIntakeStatus(since: newsStart)
        let replies = newsStart == repliesStart ? news : try await client.getIntakeStatus(since: repliesStart)
        try Task.checkCancellation()

        newsCheckedAt = news.checkedAt
        repliesCheckedAt = replies.checkedAt
        if defaults.string(forKey: newsKey) == nil { defaults.set(newsStart ?? news.checkedAt, forKey: newsKey) }
        if defaults.string(forKey: repliesKey) == nil { defaults.set(repliesStart ?? replies.checkedAt, forKey: repliesKey) }
        var result = news.status
        result.unreadRequests = replies.unreadReplies ?? 0
        result.totalUnread = result.unreadChangelogs + result.unreadRequests
        return result
    }

    private func markRepliesSeen() {
        guard let settings = configuration.intakeSettings, let repliesCheckedAt else { return }
        UserDefaults.standard.set(repliesCheckedAt, forKey: settings.scope + "/repliesSince")
        status?.unreadRequests = 0
        let remaining = unreadChangelogs
        status?.totalUnread = remaining
    }

    private func fetchReports(cursor: String?) async throws {
        guard configuration.isIntake else { return }
        let filter = reportsFilter
        let page = try await client.getReports(cursor: cursor)
        guard filter == reportsFilter else { return }
        let items = page.reports.filter { filter == .all || $0.closed == (filter == .closed) }
        if cursor == nil { requests = [] }
        requests += items.map { $0.listItem(since: repliesSince) }
        nextReportsCursor = page.nextCursor
        errorMessage = nil
    }

    public func loadMoreReports() async {
        guard let cursor = nextReportsCursor, !isLoadingRequests else { return }
        isLoadingRequests = true
        defer { isLoadingRequests = false }
        do { try await fetchReports(cursor: cursor) }
        catch { errorMessage = error.localizedDescription }
    }

    /// The server owns version ordering, prerelease rules and channel membership.
    public func loadUpdateDigest() async {
        digest = nil
        guard let settings = configuration.intakeSettings, let current = configuration.appVersion else { return }
        let key = settings.scope + "/version"
        let previous = UserDefaults.standard.string(forKey: key)
        guard let previous, previous != current else {
            UserDefaults.standard.set(current, forKey: key)
            return
        }
        do {
            let result = try await client.getDigest(fromVersion: previous, toVersion: current)
            try Task.checkCancellation()
            errorMessage = nil
            if result.shouldPresent {
                digest = result
            } else {
                UserDefaults.standard.set(current, forKey: key)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    public func digestPresented() {
        guard digest != nil, let settings = configuration.intakeSettings else { return }
        UserDefaults.standard.set(configuration.appVersion, forKey: settings.scope + "/version")
    }
}
