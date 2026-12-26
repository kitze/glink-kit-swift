import GlinkCore
import SwiftUI
import UniformTypeIdentifiers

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
            requestsList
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
                        Text(item.publishedAt, style: .date)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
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
                                    if !change.tag.isEmpty {
                                        GlinkPill(text: change.tag, tint: .secondary)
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

    private var requestsList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(GlinkRequestStatusFilter.allCases, id: \.self) { filter in
                    Button(filter.rawValue.capitalized) {
                        requestFilter = filter
                        Task { _ = await store.loadRequests(status: filter, startingVisit: false) }
                    }
                    .buttonStyle(GlinkActionButtonStyle(prominent: requestFilter == filter))
                    .accessibilityAddTraits(requestFilter == filter ? .isSelected : [])
                    .controlSize(.mini)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()

            if store.isLoadingRequests && store.requests.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.requests.isEmpty && store.nextReportsCursor == nil {
                ContentUnavailableView(
                    store.configuration.isIntake ? "No Reports" : "No Requests",
                    systemImage: "tray"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(store.requests) { item in
                            requestRow(item)
                        }
                        if store.nextReportsCursor != nil {
                            Button("Load more") { Task { await store.loadMoreReports() } }
                                .disabled(store.isLoadingRequests)
                        }
                    }
                    .padding(12)
                }
            }
        }
    }

    private func requestRow(_ item: GlinkRequestListItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(item.unread ? Color.primary : Color.clear)
                    .frame(width: 7, height: 7)
                    .padding(.top, 5)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        Spacer()
                        GlinkPill(
                            text: item.statusLabel,
                            tint: GlinkUIHelpers.statusTint(
                                statusLabel: item.statusLabel,
                                statusColor: item.statusColor,
                                closed: item.closed
                            )
                        )
                    }

                    if !item.contentPreview.isEmpty {
                        Text(item.contentPreview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    HStack(spacing: 6) {
                        if let category = item.category {
                            GlinkPill(text: category.name, tint: .secondary)
                        }
                        if item.unread, let badge = GlinkUIHelpers.unreadReasonLabel(item.unreadReason) {
                            GlinkPill(text: badge, tint: .secondary)
                        }
                        Spacer()
                        if item.commentCount > 0 {
                            Label("\(item.commentCount)", systemImage: "bubble.left")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(item.updatedAt, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                Task { _ = await store.openThread(id: item.id) }
            }

            if !store.configuration.isIntake {
                HStack {
                    Spacer()
                    Button(item.unread ? "Mark read" : "Mark unread") {
                        Task {
                            if item.unread {
                                await store.markRequestRead(id: item.id)
                            } else {
                                await store.markRequestUnread(id: item.id)
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2.weight(.medium))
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

// MARK: - Thread Detail View

public struct GlinkThreadView: View {
    @Bindable private var store: GlinkStore
    private let thread: GlinkThread

    @State private var replyText: String = ""
    @State private var draft = GlinkDraftFiles()
    @State private var isFileImporterPresented: Bool = false
    @State private var isUploading: Bool = false
    @State private var uploadError: String?

    public init(store: GlinkStore, thread: GlinkThread) {
        self.store = store
        self.thread = thread
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    store.closeActiveThread()
                } label: {
                    Label("Back", systemImage: "chevron.left")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)

                Spacer()

                if !store.configuration.isIntake {
                    Button(thread.unread ? "Mark read" : "Mark unread") {
                        Task {
                            if thread.unread {
                                await store.markRequestRead(id: thread.id)
                            } else {
                                await store.markRequestUnread(id: thread.id)
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)

                    Button(thread.closed ? "Reopen" : "Close") {
                        Task { _ = try? await store.toggleClosed(requestId: thread.id) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                } else if !thread.claimed {
                    GlinkClaimButton(store: store, reportID: thread.id, link: nil)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            GlinkPill(
                                text: thread.statusLabel,
                                tint: GlinkUIHelpers.statusTint(
                                    statusLabel: thread.statusLabel,
                                    statusColor: thread.statusColor,
                                    closed: thread.closed
                                )
                            )
                            if let category = thread.category {
                                GlinkPill(text: category.name, tint: .secondary)
                            }
                            Spacer()
                            Text(thread.createdAt, style: .date)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Text(thread.title)
                            .font(.headline)

                        if !thread.content.isEmpty {
                            Text(thread.content)
                                .font(.callout)
                                .textSelection(.enabled)
                        }

                        if !thread.images.isEmpty {
                            attachmentStrip(thread.images)
                        }
                    }
                    .padding(10)
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))

                    if !thread.events.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(thread.events) { event in
                                HStack(spacing: 6) {
                                    Image(systemName: "clock")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(event.event)
                                        .font(.caption2.weight(.medium))
                                    Spacer()
                                    Text(event.createdAt, style: .relative)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .foregroundStyle(.secondary)
                            }
                        }
                    }

                    ForEach(thread.comments) { comment in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(Self.authorDisplayName(comment))
                                    .font(.caption.weight(.semibold))
                                if comment.author.kind == .owner {
                                    GlinkPill(text: "Team", tint: .secondary)
                                }
                                Spacer()
                                Text(comment.createdAt, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Text(comment.text)
                                .font(.callout)
                                .textSelection(.enabled)

                            if !comment.images.isEmpty {
                                attachmentStrip(comment.images)
                            }
                        }
                        .padding(10)
                        .glinkCard()
                    }
                }
                .padding(12)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                if !draft.files.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(draft.files) { att in
                                HStack(spacing: 4) {
                                    Image(systemName: GlinkUploadConstraints.isVideoMIME(att.mimeType) ? "film" : "photo")
                                        .font(.caption2)
                                    Text(att.fileName)
                                        .font(.caption2)
                                        .lineLimit(1)
                                    Button {
                                        draft.files.removeAll { $0.id == att.id }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.quaternary, in: Capsule())
                            }
                        }
                    }
                }

                if let uploadError {
                    Text(uploadError)
                        .font(.caption2)
                        .foregroundStyle(.red)
                }

                HStack(alignment: .bottom, spacing: 8) {
                    Button {
                        isFileImporterPresented = true
                    } label: {
                        if isUploading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "paperclip")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isUploading || store.isSubmitting)

                    TextField("Reply...", text: $replyText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                        .disabled(store.isSubmitting)

                    Button("Send") {
                        Task { await sendReply() }
                    }
                    .buttonStyle(GlinkActionButtonStyle())
                    .controlSize(.small)
                    .disabled(
                        store.isSubmitting
                            || isUploading
                            || replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
            .padding(10)
            .disabled(thread.locked == true || isUploading || store.isSubmitting)
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: GlinkUIHelpers.allowedUploadContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { await uploadFiles(urls) }
            case .failure(let error):
                uploadError = error.localizedDescription
            }
        }
    }

    nonisolated static func authorDisplayName(_ comment: GlinkComment) -> String {
        if comment.mine == true { return "You" }
        let author = comment.author
        if let name = author.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        switch author.kind {
        case .owner: return "Owner"
        case .user: return "User"
        case .guest: return "Guest"
        }
    }

    private func attachmentStrip(_ attachments: [GlinkAttachment]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    switch GlinkAttachmentSource(attachment, configuration: store.configuration) {
                    case .privateFile:
                        GlinkPrivateAttachment(store: store, attachment: attachment)
                    case .remote(let url) where GlinkUploadConstraints.isImageMIME(attachment.mimeType):
                        Button {
                            Task { await store.openExternalURL(url) }
                        } label: {
                            AsyncImage(url: url) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable().scaledToFill()
                                default:
                                    Rectangle()
                                        .fill(.quaternary)
                                        .overlay {
                                            Image(systemName: "photo")
                                                .foregroundStyle(.secondary)
                                        }
                                }
                            }
                            .frame(width: 84, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    case .remote(let url):
                        Button {
                            Task { await store.openExternalURL(url) }
                        } label: {
                            Label("Attachment", systemImage: "film")
                                .font(.caption2)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    case .unavailable:
                        Text("Attachment unavailable").font(.caption)
                    }
                }
            }
        }
    }

    private func uploadFiles(_ urls: [URL]) async {
        isUploading = true
        uploadError = nil
        defer { isUploading = false }

        for url in urls {
            do {
                let file = try GlinkUIHelpers.readSecurityScopedFile(url)
                try await draft.add(
                    store: store, data: file.data,
                    fileName: file.fileName,
                    mimeType: file.mimeType
                )
            } catch {
                uploadError = error.localizedDescription
            }
        }
    }

    private func sendReply() async {
        let trimmed = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isUploading else { return }
        isUploading = true
        defer { isUploading = false }

        do {
            _ = try await store.replyToThread(
                requestId: thread.id,
                text: trimmed,
                imageIds: try await draft.send(store: store)
            )
            replyText = ""
            draft.files = []
            uploadError = nil
        } catch {
            draft.invalidateMissingUploads(after: error)
            uploadError = error.localizedDescription
        }
    }
}
