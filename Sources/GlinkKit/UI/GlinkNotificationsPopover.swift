import GlinkCore
import SwiftUI

enum GlinkChangeTag {
    static func formatted(_ tag: String) -> String {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "bugfix", "bug_fix", "bug-fix", "bug fix":
            return "Bug Fix"
        default:
            return trimmed
        }
    }
}

/// Main notifications popover containing `What's New` (changelogs), `Requests` (+ `GlinkThreadView`),
/// inline desktop OTP auth, `+ Report` trigger, and account / claim footer.
public struct GlinkNotificationsPopover: View {
    public enum Tab: String, CaseIterable, Identifiable {
        case whatsNew = "What's New"
        case requests = "Requests"

        public var id: String { rawValue }
    }

    @Bindable private var store: GlinkStore
    private let includeDiagnosticsByDefault: Bool?
    @State private var selectedTab: Tab = .whatsNew
    @State private var requestFilter: GlinkRequestStatusFilter = .all
    @State private var isReportSheetPresented: Bool = false
    @State private var isClaimSheetPresented: Bool = false
    @State private var displayedDigest: GlinkDigest?
    @State private var checkingVersion = false
    @State private var didMarkChangelogsSeen: Bool = false

    public init(
        store: GlinkStore,
        initialTab: Tab = .whatsNew,
        includeDiagnosticsByDefault: Bool? = nil
    ) {
        self.store = store
        self.includeDiagnosticsByDefault = includeDiagnosticsByDefault
        self._selectedTab = State(initialValue: initialTab)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if let errorMessage = store.errorMessage, !errorMessage.isEmpty {
                errorBanner(errorMessage)
                Divider()
            }

            if store.needsDesktopAuth {
                ScrollView {
                    GlinkDesktopAuthInlineView(store: store) {
                        Task { await loadActiveTab(forceSeen: true) }
                    }
                    .padding(14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let thread = store.activeThread, selectedTab == .requests {
                GlinkThreadView(store: store, thread: thread)
            } else {
                contentBody
            }

            if !store.configuration.isIntake {
                Divider()
                footerBar
            }
        }
        #if os(macOS)
        .frame(width: 420, height: 520)
        #else
        .frame(minWidth: 320, idealWidth: 380, minHeight: 440, idealHeight: 540)
        #endif
        .background(.regularMaterial)
        .tint(.primary)
        .sheet(isPresented: $isReportSheetPresented) {
            reportSheet
        }
        .sheet(isPresented: $isClaimSheetPresented) {
            GlinkClaimSheet(store: store)
        }
        .task(id: selectedTab) {
            if store.status == nil || store.configuration.isIntake {
                _ = await store.refreshStatus()
            }
            if !Task.isCancelled && !store.needsDesktopAuth {
                await loadActiveTab(forceSeen: true)
            }
        }
    }

    var reportSheet: GlinkReportSheet {
        GlinkReportSheet(
            store: store,
            includeDiagnosticsByDefault: includeDiagnosticsByDefault,
            onSubmitted: { _ in
                store.closeActiveThread()
                selectedTab = .requests
            }
        )
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            Picker("", selection: $selectedTab) {
                ForEach(Tab.allCases) { tab in
                    Text(tabLabel(for: tab)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Button {
                isReportSheetPresented = true
            } label: {
                Label("Report", systemImage: "plus")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(GlinkActionButtonStyle())
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func tabLabel(for tab: Tab) -> String {
        switch tab {
        case .whatsNew:
            return store.unreadChangelogs > 0 ? "What's New (\(store.unreadChangelogs))" : "What's New"
        case .requests:
            if store.configuration.isIntake {
                return store.unreadRequests > 0 ? "My Reports (\(store.unreadRequests))" : "My Reports"
            }
            return store.unreadRequests > 0 ? "Requests (\(store.unreadRequests))" : "Requests"
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.caption)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button {
                store.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.08))
    }

    // MARK: - Content Tabs

    @ViewBuilder
    private var contentBody: some View {
        switch selectedTab {
        case .whatsNew:
            changelogsList
        case .requests:
            GlinkReportsList(store: store, requestFilter: $requestFilter)
        }
    }

    private var changelogsList: some View {
        VStack(spacing: 0) {
            if !store.configuration.isIntake && store.unreadChangelogs > 0 {
                HStack {
                    Text("\(store.unreadChangelogs) unread")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Mark all read") {
                        Task { await store.markChangelogsRead() }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                Divider()
            }

            if checkingVersion {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let digest = displayedDigest {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        GlinkDigestView(digest: digest)
                        Button("All releases") {
                            displayedDigest = nil
                            Task { await store.loadChangelogs() }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(16)
                }
                .task {
                    store.digestPresented()
                    await store.markChangelogsSeen()
                }
            } else if store.isLoadingChangelogs && store.changelogs.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.changelogs.isEmpty {
                ContentUnavailableView(
                    "No Updates",
                    systemImage: "sparkles"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(store.changelogs) { changelog in
                            changelogRow(changelog)
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    private func changelogRow(_ item: GlinkChangelog) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(store.isNew(item) ? Color.primary : Color.clear)
                    .frame(width: 7, height: 7)
                    .padding(.top, 5)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if let version = item.version, !version.isEmpty {
                            GlinkPill(text: version.hasPrefix("v") ? version : "v\(version)", tint: .secondary)
                        }
                        GlinkDateLabel(date: item.publishedAt)
                        Spacer()
                        if let url = URL(string: item.url) {
                            Button {
                                Task { await store.openExternalURL(url) }
                            } label: {
                                Image(systemName: "arrow.up.right.square")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Open changelog")
                        }
                    }

                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)

                    if !item.changes.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(item.changes) { change in
                                HStack(alignment: .top, spacing: 6) {
                                    let tag = GlinkChangeTag.formatted(change.tag)
                                    if !tag.isEmpty {
                                        GlinkPill(text: tag, tint: .secondary)
                                    }
                                    Text(change.title)
                                        .font(.caption)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }

                    if !item.entries.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(item.entries) { entry in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .top, spacing: 4) {
                                        if let emoji = entry.emoji, !emoji.isEmpty {
                                            Text(emoji)
                                                .font(.caption)
                                        }
                                        if !entry.content.isEmpty {
                                            Text(entry.content)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }

                                    if !entry.media.isEmpty {
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 6) {
                                                ForEach(Array(entry.media.enumerated()), id: \.offset) { _, media in
                                                    mediaThumbnail(urlString: media.url, mimeType: media.mimeType)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.top, 2)
                    }

                    if !store.configuration.isIntake {
                        HStack {
                            Spacer()
                            Button(item.read ? "Mark unread" : "Mark read") {
                                Task {
                                    if item.read {
                                        await store.markChangelogsUnread(ids: [item.id])
                                    } else {
                                        await store.markChangelogsRead(ids: [item.id])
                                    }
                                }
                            }
                            .buttonStyle(.borderless)
                            .font(.caption2.weight(.medium))
                        }
                        .padding(.top, 2)
                    }
                }
            }
        }
        .padding(10)
        .glinkCard()
    }

    // MARK: - Footer

    private var footerBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let account = store.status?.glinkAccount {
                HStack(spacing: 8) {
                    Text("Connected as @\(account.username)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Claim") {
                        isClaimSheetPresented = true
                    }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.medium))

                    Button("Disconnect") {
                        Task { try? await store.disconnectAccount() }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            } else if let email = store.status?.reportingEmail, !email.isEmpty {
                HStack(spacing: 8) {
                    Text("Reporting as \(email)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()

                    if store.oauthInProgress {
                        ProgressView()
                            .controlSize(.mini)
                        Button("Cancel") {
                            store.cancelConnectGlinkAccount()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    } else {
                        Button("Sign in with Glink") {
                            Task { _ = try? await store.connectGlinkAccount() }
                        }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))

                        Button("Claim on Glink") {
                            Task {
                                if let handoff = try? await store.startClaimHandoff(),
                                   let url = URL(string: handoff.claimUrl) {
                                    await store.openExternalURL(url)
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            if store.hasDesktopSession {
                HStack {
                    Spacer()
                    Button("Sign out") {
                        Task { try? await store.signOutDesktop() }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Helpers

    private func loadActiveTab(forceSeen: Bool) async {
        switch selectedTab {
        case .whatsNew:
            if store.configuration.isIntake {
                if displayedDigest != nil { return }
                checkingVersion = true
                await store.loadUpdateDigest()
                checkingVersion = false
                guard !Task.isCancelled, selectedTab == .whatsNew else { return }
                if let digest = store.digest {
                    displayedDigest = digest
                    return
                }
            }
            _ = await store.loadChangelogs()
            guard !Task.isCancelled, selectedTab == .whatsNew else { return }
            if forceSeen && (!didMarkChangelogsSeen || store.configuration.isIntake) && store.errorMessage == nil {
                didMarkChangelogsSeen = true
                // Seen ONLY: never auto-marks changelogs read!
                await store.markChangelogsSeen()
            }
        case .requests:
            _ = await store.loadRequests(status: requestFilter)
        }
    }

    @ViewBuilder
    private func mediaThumbnail(urlString: String, mimeType: String) -> some View {
        if let url = URL(string: urlString), GlinkUploadConstraints.isImageMIME(mimeType) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    Rectangle()
                        .fill(.quaternary)
                        .overlay {
                            Image(systemName: "photo")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 72, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        } else if let url = URL(string: urlString) {
            Button {
                Task { await store.openExternalURL(url) }
            } label: {
                Label("Media", systemImage: "film")
                    .font(.caption2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
        }
    }
}
