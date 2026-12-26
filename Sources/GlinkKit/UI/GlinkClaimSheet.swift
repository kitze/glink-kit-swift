import GlinkCore
import SwiftUI

/// 2-way claim handshake preview sheet showing verified unclaimed requests with explicit
/// Claim checkboxes, "Not mine" dismiss toggles, Confirm action, and `EMAIL_MISMATCH` alert handling.
public struct GlinkClaimSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable private var store: GlinkStore

    private let initialHandoffToken: String?
    private let onCompleted: ((GlinkClaimConfirmResult) -> Void)?

    @State private var handoffToken: String?
    @State private var claimURL: URL?
    @State private var preview: GlinkClaimPreview?
    @State private var claimIDs: Set<String> = []
    @State private var dismissIDs: Set<String> = []
    @State private var isLoading: Bool = false
    @State private var isConfirming: Bool = false
    @State private var result: GlinkClaimConfirmResult?
    @State private var errorMessage: String?
    @State private var showEmailMismatchAlert: Bool = false
    @State private var emailMismatchMessage: String = ""

    public init(
        store: GlinkStore,
        handoffToken: String? = nil,
        onCompleted: ((GlinkClaimConfirmResult) -> Void)? = nil
    ) {
        self.store = store
        self.initialHandoffToken = handoffToken
        self.onCompleted = onCompleted
    }

    private var canConfirm: Bool {
        handoffToken != nil && !isConfirming && (!claimIDs.isEmpty || !dismissIDs.isEmpty)
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Claim Requests")
                    .font(.headline)
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            contentBody

            Divider()

            footerBar
        }
        #if os(macOS)
        .frame(width: 460, height: 420)
        #else
        .frame(minWidth: 320, minHeight: 380)
        #endif
        .alert("Email Mismatch", isPresented: $showEmailMismatchAlert) {
            if let claimURL {
                Button("Open on Glink") {
                    Task { await store.openExternalURL(claimURL) }
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(emailMismatchMessage)
        }
        .task {
            await loadPreview()
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let result {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.green)
                Text("Claimed \(result.claimedCount), Dismissed \(result.dismissedCount)")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let preview {
            if preview.requests.isEmpty {
                ContentUnavailableView(
                    "No Claimable Requests",
                    systemImage: "checkmark.seal"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text(preview.email)
                            .font(.caption.weight(.medium))
                        if !preview.projectName.isEmpty {
                            Text("•")
                                .foregroundStyle(.secondary)
                            Text(preview.projectName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(preview.requests.count) found")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    Divider()

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(preview.requests) { req in
                                claimRow(req)
                            }
                        }
                        .padding(14)
                    }
                }
            }
        } else if let errorMessage {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(.red)
                Text(errorMessage)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                if let claimURL {
                    Button("Open on Glink") {
                        Task { await store.openExternalURL(claimURL) }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Spacer()
        }
    }

    private func claimRow(_ req: GlinkClaimableRequest) -> some View {
        let isClaimed = claimIDs.contains(req.id)
        let isDismissed = dismissIDs.contains(req.id)

        return HStack(alignment: .top, spacing: 10) {
            Button {
                if isClaimed {
                    claimIDs.remove(req.id)
                } else {
                    claimIDs.insert(req.id)
                    dismissIDs.remove(req.id)
                }
            } label: {
                Image(systemName: isClaimed ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isClaimed ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Claim \(req.title)")

            VStack(alignment: .leading, spacing: 4) {
                Text(req.title)
                    .font(.subheadline.weight(.medium))
                    .strikethrough(isDismissed)
                    .foregroundStyle(isDismissed ? .secondary : .primary)

                HStack(spacing: 6) {
                    if let category = req.category {
                        GlinkPill(text: category.name, tint: .secondary)
                    }
                    if !req.sourceApp.isEmpty {
                        GlinkPill(text: req.sourceApp, tint: .secondary)
                    }
                    Text(req.createdAt, style: .date)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Toggle("Not mine", isOn: Binding(
                get: { isDismissed },
                set: { next in
                    if next {
                        dismissIDs.insert(req.id)
                        claimIDs.remove(req.id)
                    } else {
                        dismissIDs.remove(req.id)
                    }
                }
            ))
            .toggleStyle(.button)
            .controlSize(.mini)
            .tint(isDismissed ? .red : .secondary)
        }
        .padding(10)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
    }

    private var footerBar: some View {
        HStack {
            if let errorMessage, preview != nil {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }

            Spacer()

            if result != nil {
                Button("Done") {
                    dismiss()
                }
                .buttonStyle(GlinkActionButtonStyle())
            } else {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    Task { await confirm() }
                } label: {
                    if isConfirming {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(confirmTitle)
                    }
                }
                .buttonStyle(GlinkActionButtonStyle())
                .disabled(!canConfirm)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var confirmTitle: String {
        if claimIDs.isEmpty && dismissIDs.isEmpty {
            return "Confirm"
        }
        return "Confirm (\(claimIDs.count) claim, \(dismissIDs.count) dismiss)"
    }

    private func loadPreview() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let token: String
            if let initialHandoffToken, !initialHandoffToken.isEmpty {
                token = initialHandoffToken
            } else {
                let handoff = try await store.startClaimHandoff()
                token = handoff.handoffToken
                claimURL = URL(string: handoff.claimUrl)
            }

            handoffToken = token
            let loaded = try await store.previewClaim(handoffToken: token)
            preview = loaded
            claimIDs = Set(loaded.requests.map(\.id))
            dismissIDs = []
        } catch let apiError as GlinkAPIError where apiError.isEmailMismatch {
            emailMismatchMessage = apiError.message
            errorMessage = apiError.message
            showEmailMismatchAlert = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func confirm() async {
        guard let handoffToken else { return }
        isConfirming = true
        errorMessage = nil
        defer { isConfirming = false }

        do {
            let confirmed = try await store.confirmClaim(
                handoffToken: handoffToken,
                requestIds: Array(claimIDs).sorted(),
                dismissIds: Array(dismissIDs).sorted()
            )
            result = confirmed
            onCompleted?(confirmed)
        } catch let apiError as GlinkAPIError where apiError.isEmailMismatch {
            emailMismatchMessage = apiError.message
            errorMessage = apiError.message
            showEmailMismatchAlert = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
