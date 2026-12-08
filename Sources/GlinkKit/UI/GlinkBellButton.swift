import GlinkCore
import SwiftUI

/// Toolbar / header Bell button displaying the red unread badge (`totalUnread`, capped at `99+`,
/// hidden when `0` or `!status.enabled`) and opening `GlinkNotificationsPopover`.
public struct GlinkBellButton: View {
    @Bindable private var store: GlinkStore
    private let autoLoadStatus: Bool

    @State private var isPopoverPresented: Bool = false

    public init(store: GlinkStore, autoLoadStatus: Bool = true) {
        self.store = store
        self.autoLoadStatus = autoLoadStatus
    }

    private var isEnabled: Bool {
        if let status = store.status {
            return status.enabled
        }
        return true
    }

    private var badgeText: String? {
        let count = store.totalUnread
        guard count > 0, store.status?.enabled == true else { return nil }
        return count > 99 ? "99+" : String(count)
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

                        if let badgeText {
                            Text(badgeText)
                                .font(.system(size: 9, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 15, minHeight: 15)
                                .background(Color.red, in: Capsule())
                                .offset(x: 6, y: -4)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel)
                .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
                    GlinkNotificationsPopover(store: store)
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
