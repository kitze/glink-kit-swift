import GlinkCore
import SwiftUI

/// Native bell with an accent dot and an accessible unread count.
public struct GlinkBellButton: View {
    @Bindable private var store: GlinkStore
    private let autoLoadStatus: Bool
    private let includeDiagnosticsByDefault: Bool?

    @State private var isPopoverPresented: Bool = false

    public init(
        store: GlinkStore,
        autoLoadStatus: Bool = true,
        includeDiagnosticsByDefault: Bool? = nil
    ) {
        self.store = store
        self.autoLoadStatus = autoLoadStatus
        self.includeDiagnosticsByDefault = includeDiagnosticsByDefault
    }

    var notificationsPopover: GlinkNotificationsPopover {
        GlinkNotificationsPopover(store: store, includeDiagnosticsByDefault: includeDiagnosticsByDefault)
    }

    private var isEnabled: Bool {
        if let status = store.status {
            return status.enabled
        }
        return true
    }

    public var body: some View {
        Group {
            if isEnabled {
                Button {
                    isPopoverPresented.toggle()
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: store.totalUnread > 0 ? "bell.fill" : "bell")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 24, height: 24)

                        if store.totalUnread > 0 {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityLabel(accessibilityLabel)
                .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                    notificationsPopover
                }
            }
        }
        .task {
            if autoLoadStatus, store.status == nil, !store.needsDesktopAuth {
                _ = await store.refreshStatus()
            }
        }
    }

    private var accessibilityLabel: String {
        let unread = store.totalUnread
        if unread > 0 {
            return "Notifications, \(unread) unread"
        }
        return "Notifications"
    }
}
