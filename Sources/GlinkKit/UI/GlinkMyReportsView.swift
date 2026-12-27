import GlinkCore
import SwiftUI

/// A report inbox for an app's Settings screen.
public struct GlinkMyReportsView: View {
    private let store: GlinkStore
    private let initialCategoryName: String?
    private let includeDiagnosticsByDefault: Bool?
    private let metadataProvider: (@Sendable () -> [String: GlinkJSONValue])?
    private let showHeader: Bool
    @State private var filter: GlinkRequestStatusFilter = .all
    @State private var showingReport = false

    public init(
        store: GlinkStore,
        initialCategoryName: String? = nil,
        includeDiagnosticsByDefault: Bool? = nil,
        metadataProvider: (@Sendable () -> [String: GlinkJSONValue])? = nil,
        showHeader: Bool = true
    ) {
        self.store = store
        self.initialCategoryName = initialCategoryName
        self.includeDiagnosticsByDefault = includeDiagnosticsByDefault
        self.metadataProvider = metadataProvider
        self.showHeader = showHeader
    }

    enum ListState { case loading, empty, reports }

    nonisolated static func listState(loading: Bool, empty: Bool, hasMore: Bool) -> ListState {
        guard empty else { return .reports }
        if loading { return .loading }
        return hasMore ? .reports : .empty
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let message = store.errorMessage, !store.needsDesktopAuth {
                Text(message).font(.caption).foregroundStyle(.red).padding(8)
            }
            if store.needsDesktopAuth {
                GlinkDesktopAuthInlineView(store: store) {
                    Task { await store.loadRequests(status: filter) }
                }
                .padding(12)
            } else if let thread = store.activeThread {
                GlinkThreadView(store: store, thread: thread, onReplied: refresh)
            } else {
                if showHeader {
                    HStack {
                        Text("My Reports").font(.headline)
                        Spacer()
                        Button(action: refresh) { Label("Refresh", systemImage: "arrow.clockwise") }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .disabled(store.isLoadingRequests)
                        Button { showingReport = true } label: {
                            Label("Report", systemImage: "plus")
                        }
                        .buttonStyle(GlinkActionButtonStyle())
                        .controlSize(.small)
                    }
                    .padding(12)
                    Divider()
                }
                GlinkReportsList(store: store, requestFilter: $filter) { showingReport = true }
            }
        }
        .tint(.primary)
        .sheet(isPresented: $showingReport) {
            GlinkReportSheet(
                store: store, initialCategoryName: initialCategoryName,
                includeDiagnosticsByDefault: includeDiagnosticsByDefault, metadataProvider: metadataProvider
            ) { _ in
                filter = .all
                refresh()
            }
        }
        .task {
            if !store.needsDesktopAuth { await store.loadRequests(status: filter) }
        }
    }

    private func refresh() {
        Task { await store.loadRequests(status: filter, startingVisit: false) }
    }
}

struct GlinkReportsList: View {
    let store: GlinkStore
    @Binding var requestFilter: GlinkRequestStatusFilter
    var report: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach([GlinkRequestStatusFilter.all, .open, .closed], id: \.self) { filter in
                    Button(filter.rawValue.capitalized) {
                        requestFilter = filter
                        Task { _ = await store.loadRequests(status: filter, startingVisit: false) }
                    }
                    .buttonStyle(GlinkActionButtonStyle(prominent: requestFilter == filter))
                    .accessibilityAddTraits(requestFilter == filter ? .isSelected : [])
                    .controlSize(.mini)
                }
                Spacer()
                if (store.isLoadingRequests && !store.requests.isEmpty) || store.isLoadingThread {
                    ProgressView().controlSize(.small)
                }
            }
            .disabled(store.isLoadingRequests || store.isLoadingThread)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()

            switch GlinkMyReportsView.listState(
                loading: store.isLoadingRequests, empty: store.requests.isEmpty, hasMore: store.nextReportsCursor != nil
            ) {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .empty:
                ContentUnavailableView {
                    Label(store.configuration.isIntake || report != nil ? "No Reports" : "No Requests", systemImage: "tray")
                } actions: {
                    if let report {
                        Button(action: report) { Label("Report a Bug", systemImage: "plus") }
                            .buttonStyle(GlinkActionButtonStyle())
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .reports:
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(store.requests) { item in
                            requestRow(item)
                        }
                        if store.nextReportsCursor != nil {
                            Button("Load More") { Task { await store.loadMoreReports() } }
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
            Button {
                Task { await store.openThread(id: item.id) }
            } label: {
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
                            if item.commentCount > 0 || report != nil {
                                Label("\(item.commentCount)", systemImage: "bubble.left")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            GlinkDateLabel(date: item.updatedAt)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.isLoadingThread || store.isLoadingRequests)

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
}
