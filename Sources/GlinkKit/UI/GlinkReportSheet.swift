import GlinkCore
import SwiftUI
import UniformTypeIdentifiers

#if canImport(PhotosUI) && !os(macOS)
import PhotosUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Native report form. Desktop sign-in and email verification apply only to host BFFs.
public struct GlinkReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var store: GlinkStore

    private let initialCategoryName: String?
    internal let initialIncludeDiagnostics: Bool
    private let metadataProvider: (@Sendable () -> [String: GlinkJSONValue])?
    private let onSubmitted: ((GlinkCreatedRequest) -> Void)?

    @State private var selectedCategoryId: String = ""
    #if os(iOS)
    @FocusState private var isTitleFocused: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @State private var isOptimizing = false
    @State private var title: String = ""
    @State private var details: String = ""
    @State private var draft = GlinkDraftFiles()
    @State private var reporterEmail = ""
    @State private var submitted: (id: String, link: GlinkClaimLink)?
    @State private var intakeCategories: [GlinkCategory] = []
    @State private var includeDiagnostics: Bool
    @State private var isDiagnosticsPreviewExpanded: Bool = false
    @State private var isLoadingDiagnosticsPreview: Bool = false
    @State private var diagnosticsPreviewText: String?
    @State private var didAttemptDiagnosticsPreview: Bool = false
    @State private var diagnosticsPreviewTask: Task<Void, Never>?
    @State private var isFileImporterPresented: Bool = false
    @State private var isDropTargeted: Bool = false
    #if canImport(PhotosUI) && !os(macOS)
    @State private var selectedPhoto: PhotosPickerItem?
    #endif
    @State private var verification: GlinkVerifyConfirm?
    @State private var pendingUploads = 0
    private var isUploading: Bool { pendingUploads > 0 }
    @State private var localError: String?

    public init(
        store: GlinkStore,
        initialCategoryName: String? = nil,
        includeDiagnosticsByDefault: Bool? = nil,
        metadataProvider: (@Sendable () -> [String: GlinkJSONValue])? = nil,
        onSubmitted: ((GlinkCreatedRequest) -> Void)? = nil
    ) {
        self.store = store
        self.initialCategoryName = initialCategoryName
        self.initialIncludeDiagnostics = includeDiagnosticsByDefault ?? store.configuration.includeDiagnosticsByDefault
        self._includeDiagnostics = State(initialValue: initialIncludeDiagnostics)
        self.metadataProvider = metadataProvider
        self.onSubmitted = onSubmitted
    }

    #if os(macOS)
    private var attachmentDrop: GlinkAttachmentDrop {
        GlinkAttachmentDrop(isTargeted: $isDropTargeted) { inputs in
            guard !store.needsDesktopAuth, !store.isSubmitting, !isUploading else { return }
            Task { await upload(inputs) }
        }
    }
    #endif

    private var barPadding: CGFloat {
        #if os(iOS)
        if verticalSizeClass == .compact { return 4 }
        #endif
        return 12
    }

    private var categories: [GlinkCategory] {
        store.configuration.isIntake ? intakeCategories : store.status?.categories ?? []
    }

    private var emailProof: String? {
        guard let verification, verification.expiresAt > Date(),
              verification.email.caseInsensitiveCompare(store.status?.reportingEmail ?? "") == .orderedSame
        else { return nil }
        return verification.emailProof
    }

    private var canSubmit: Bool {
        Self.canSubmit(
            emailVerified: store.configuration.isIntake || store.status?.emailVerified == true,
            needsDesktopAuth: store.needsDesktopAuth,
            busy: store.isSubmitting || isUploading,
            title: title,
            details: details
        )
    }

    nonisolated static func shouldAutoFocusTitle(needsDesktopAuth: Bool, submitted: Bool) -> Bool {
        !needsDesktopAuth && !submitted
    }

    nonisolated static func canSubmit(
        emailVerified: Bool?, needsDesktopAuth: Bool, busy: Bool, title: String, details: String
    ) -> Bool {
        emailVerified == true && !needsDesktopAuth && !busy
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        Group {
            if let submitted {
                VStack(spacing: 14) {
                    Image(systemName: "checkmark.circle").font(.largeTitle)
                    Text("Report sent").font(.headline)
                    GlinkClaimButton(store: store, reportID: submitted.id, link: submitted.link)
                    Text("The link works once for 1 hour.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Done") { dismiss() }
                        .buttonStyle(GlinkActionButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }
                .padding(28)
                .frame(minWidth: 300)
            } else {
                form
            }
        }
        .background(.regularMaterial)
        .tint(.primary)
    }

    private var form: some View {
        VStack(spacing: 0) {
            HStack {
                Text("New Report")
                    .font(.headline)
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .buttonStyle(.borderless)
                .disabled(isUploading || store.isSubmitting)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, barPadding)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if store.needsDesktopAuth {
                        GlinkDesktopAuthInlineView(store: store) {
                            syncDefaultCategory()
                        }
                    } else {
                        if !store.configuration.isIntake && store.status?.emailVerified == false {
                            GlinkEmailVerificationCard(store: store, verification: $verification)
                                .id(store.status?.reportingEmail)
                        } else if !store.configuration.isIntake && store.status == nil && !store.isLoadingStatus {
                            Button("Retry loading report settings") {
                                Task { await store.refreshStatus() }
                            }
                        }

                        if !categories.isEmpty {
                            categoryPicker
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Title")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            #if os(macOS)
                            GlinkDropForwardingTextField(
                                placeholder: "Short summary", text: $title, drop: attachmentDrop,
                                onSubmit: submitIfReady, autoFocus: Self.shouldAutoFocusTitle(
                                    needsDesktopAuth: store.needsDesktopAuth, submitted: submitted != nil
                                )
                            )
                            #else
                            TextField("Short summary", text: $title)
                                .focused($isTitleFocused)
                                .textFieldStyle(.roundedBorder)
                                .disabled(store.isSubmitting)
                            #endif
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Details")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Group {
                                #if os(macOS)
                                GlinkDropForwardingTextEditor(text: $details, drop: attachmentDrop)
                                #else
                                TextEditor(text: $details).font(.body)
                                #endif
                            }
                            .frame(minHeight: 120)
                            .padding(4)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                            )
                            .disabled(store.isSubmitting)
                        }

                        if store.configuration.isIntake {
                            #if os(macOS)
                            GlinkDropForwardingTextField(
                                placeholder: "Email for replies (optional)", text: $reporterEmail,
                                drop: attachmentDrop, onSubmit: submitIfReady, allowsAutocorrection: false
                            )
                            #else
                            TextField("Email for replies (optional)", text: $reporterEmail)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                            #endif
                            if !reporterEmail.isEmpty {
                                Text(GlinkValidator.reporterEmail(reporterEmail) == nil
                                     ? "Check the address. The report will be sent without email."
                                     : "Anyone with inbox access can claim this report.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }

                        attachmentsSection

                        if store.hasDiagnosticsProvider {
                            diagnosticsSection
                        }
                    }

                    if let localError {
                        Text(localError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(16)
                .disabled(isUploading || store.isSubmitting)
            }
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif

            Divider()

            HStack {
                if let email = store.status?.reportingEmail, !email.isEmpty, !store.needsDesktopAuth {
                    Text(email)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isUploading || store.isSubmitting)

                Button(action: submitIfReady) {
                    if store.isSubmitting || isUploading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Submit")
                    }
                }
                .buttonStyle(GlinkActionButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, barPadding)
        }
        #if os(macOS)
        .frame(width: 460, height: store.hasDiagnosticsProvider ? 500 : 460)
        #endif
        .contentShape(Rectangle())
        .overlay {
            if isDropTargeted && !store.needsDesktopAuth && !isUploading && !store.isSubmitting {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(.primary.opacity(0.65), style: StrokeStyle(lineWidth: 2, dash: [7]))
                        .padding(10)
                    VStack(spacing: 10) {
                        Image(systemName: "photo.on.rectangle.angled").font(.largeTitle)
                        Text("Drop images or videos to attach").font(.headline)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .onDrop(of: GlinkUIHelpers.allowedDropContentTypes, isTargeted: $isDropTargeted, perform: handleDrop)
        .interactiveDismissDisabled(store.isSubmitting || isUploading)
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: GlinkUIHelpers.allowedPickerContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { await upload(urls.map(GlinkMediaInput.file)) }
            case .failure(let error):
                localError = error.localizedDescription
            }
        }
        .task {
            if store.configuration.isIntake {
                intakeCategories = (try? await store.client.getCategories()) ?? []
            } else if store.status == nil && !store.needsDesktopAuth {
                _ = await store.refreshStatus()
            }
            syncDefaultCategory()
        }
        .onChange(of: store.status?.reportingEmail) { _, _ in verification = nil }
        #if !os(macOS)
        .onAppear {
            isTitleFocused = Self.shouldAutoFocusTitle(needsDesktopAuth: store.needsDesktopAuth, submitted: submitted != nil)
        }
        #endif
        .onChange(of: store.needsDesktopAuth) { _, needsAuth in
            verification = nil
            #if !os(macOS)
            isTitleFocused = Self.shouldAutoFocusTitle(needsDesktopAuth: needsAuth, submitted: submitted != nil)
            #endif
        }
        .onChange(of: store.status?.categories) { _, _ in
            syncDefaultCategory()
        }
        .onChange(of: includeDiagnostics) { _, isIncluded in
            if !isIncluded {
                isDiagnosticsPreviewExpanded = false
                diagnosticsPreviewTask?.cancel()
                diagnosticsPreviewTask = nil
                isLoadingDiagnosticsPreview = false
            }
        }
        .onDisappear {
            diagnosticsPreviewTask?.cancel()
            diagnosticsPreviewTask = nil
        }
    }

    @ViewBuilder
    private var categoryPicker: some View {
        if categories.count <= 4 {
            Picker("Category", selection: $selectedCategoryId) {
                ForEach(categories) { category in
                    Text(category.name).tag(category.id)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        } else {
            HStack {
                Text("Category")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Category", selection: $selectedCategoryId) {
                    ForEach(categories) { category in
                        Text(category.name).tag(category.id)
                    }
                }
                .labelsHidden()
            }
        }
    }

    private var attachmentsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    isFileImporterPresented = true
                } label: {
                    Label("Attach", systemImage: "paperclip")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isUploading || store.isSubmitting)

                Button {
                    localError = nil
                    pasteFromClipboard()
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isUploading || store.isSubmitting)

                Spacer()
                if isUploading {
                    ProgressView().controlSize(.small)
                    Text(isOptimizing ? "Optimizing media..." : "Uploading...")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Drop images or videos anywhere")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }

            #if canImport(PhotosUI) && !os(macOS)
            PhotosPicker(selection: $selectedPhoto, matching: .any(of: [.images, .videos])) {
                Label("Choose from Photos", systemImage: "photo.on.rectangle")
            }
            .onChange(of: selectedPhoto) { _, item in
                guard let item else { return }
                selectedPhoto = nil
                localError = nil
                Task {
                    await attach {
                        guard let copy = try await item.loadTransferable(type: GlinkMediaCopy.self) else {
                            throw GlinkAPIError(status: 400, message: "Couldn’t load the selected media.")
                        }
                        return try await copy.prepare(intake: store.configuration.isIntake)
                    }
                }
            }
            .disabled(isUploading || store.isSubmitting)
            #endif

            if !draft.files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(draft.files) { attachment in
                            HStack(spacing: 4) {
                                Image(systemName: GlinkUploadConstraints.isVideoMIME(attachment.mimeType) ? "film" : "photo")
                                    .font(.caption2)
                                Text(attachment.fileName)
                                    .font(.caption)
                                    .lineLimit(1)
                                Button {
                                    draft.files.removeAll { $0.id == attachment.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(attachment.fileName)")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.quaternary, in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    Color.secondary.opacity(0.25),
                    style: StrokeStyle(lineWidth: 1, dash: [4])
                )
        )
    }

    private var diagnosticsSection: some View {
        #if os(macOS)
        let controls = HStackLayout(spacing: 8)
        #else
        // Keep the switch in place when the preview button appears.
        let controls = VStackLayout(alignment: .leading, spacing: 8)
        #endif
        return VStack(alignment: .leading, spacing: 8) {
            controls {
                Toggle("Include sanitized diagnostics", isOn: $includeDiagnostics)
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #else
                    // The native switch thumb is white in both appearances.
                    .tint(Color(white: colorScheme == .dark ? 0.52 : 0.24))
                    #endif
                    .font(.caption)
                    .disabled(store.isSubmitting)

                #if os(macOS)
                Spacer()
                #endif
                if includeDiagnostics {
                    Button(isDiagnosticsPreviewExpanded ? "Hide preview" : "Preview diagnostics") {
                        toggleDiagnosticsPreview()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(store.isSubmitting || isLoadingDiagnosticsPreview)
                }
            }

            if includeDiagnostics && isDiagnosticsPreviewExpanded {
                Group {
                    if isLoadingDiagnosticsPreview {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Collecting diagnostics...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(8)
                    } else if let preview = diagnosticsPreviewText, !preview.isEmpty {
                        ScrollView {
                            Text(preview)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .padding(8)
                        }
                        .frame(maxHeight: 110)
                    } else if didAttemptDiagnosticsPreview {
                        Text("No diagnostics available.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func toggleDiagnosticsPreview() {
        if isDiagnosticsPreviewExpanded {
            isDiagnosticsPreviewExpanded = false
            diagnosticsPreviewTask?.cancel()
            diagnosticsPreviewTask = nil
            isLoadingDiagnosticsPreview = false
            return
        }

        isDiagnosticsPreviewExpanded = true
        guard !didAttemptDiagnosticsPreview, !isLoadingDiagnosticsPreview else { return }

        isLoadingDiagnosticsPreview = true
        diagnosticsPreviewTask?.cancel()
        diagnosticsPreviewTask = Task {
            let collected = await store.collectDiagnostics()
            guard !Task.isCancelled else { return }
            diagnosticsPreviewText = collected
            didAttemptDiagnosticsPreview = true
            isLoadingDiagnosticsPreview = false
            diagnosticsPreviewTask = nil
        }
    }

    private func syncDefaultCategory() {
        guard !categories.isEmpty else { return }
        if selectedCategoryId.isEmpty {
            if let preferred = preferredCategoryID() {
                selectedCategoryId = preferred
            } else if let first = categories.first {
                selectedCategoryId = first.id
            }
        } else if !categories.contains(where: { $0.id == selectedCategoryId }) {
            selectedCategoryId = preferredCategoryID() ?? categories.first?.id ?? ""
        }
    }

    /// Resolves the preferred category ID for `targetName`, preferring an exact case-insensitive match
    /// before falling back to a case-insensitive substring match.
    public nonisolated static func preferredCategoryID(
        matching targetName: String?,
        in categories: [GlinkCategory]
    ) -> String? {
        guard let target = targetName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !target.isEmpty else {
            return nil
        }
        if let exact = categories.first(where: {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(target) == .orderedSame
        }) {
            return exact.id
        }
        if let partial = categories.first(where: {
            $0.name.localizedCaseInsensitiveContains(target)
        }) {
            return partial.id
        }
        return nil
    }

    private func preferredCategoryID() -> String? {
        Self.preferredCategoryID(matching: initialCategoryName, in: categories)
    }

    private func pasteFromClipboard() {
        #if canImport(AppKit)
        let inputs = GlinkAttachmentDrop.inputs(.general)
        if !inputs.isEmpty {
            Task { await upload(inputs) }
            return
        }
        #elseif canImport(UIKit)
        if handleDrop(providers: UIPasteboard.general.itemProviders) { return }
        #endif
        localError = "No image or video found on the clipboard."
    }

    static func preferredDropType(for provider: NSItemProvider) -> UTType? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return .fileURL }
        if provider.hasItemConformingToTypeIdentifier(UTType.png.identifier) { return .png }
        return provider.registeredTypeIdentifiers.compactMap { UTType($0) }.first {
            $0.conforms(to: .image) || $0.conforms(to: .audiovisualContent)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !store.needsDesktopAuth, !store.isSubmitting, !isUploading else { return false }
        let items = providers.compactMap { provider in
            Self.preferredDropType(for: provider).map { (provider, $0) }
        }
        guard !items.isEmpty else { return false }
        Task {
            localError = nil
            for (provider, type) in items {
                await attach { try await load(provider, type: type) }
            }
        }
        return true
    }

    private func load(_ provider: NSItemProvider, type: UTType) async throws -> GlinkPreparedMedia {
        let intake = store.configuration.isIntake
        if type == .fileURL {
            let url: URL = try await withCheckedThrowingContinuation { continuation in
                provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, error in
                    let url = item as? URL ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    if let url, url.isFileURL {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                    }
                }
            }
            return try await GlinkPreparedMedia.prepare(fileURL: url, intake: intake)
        }
        if type.conforms(to: .audiovisualContent) {
            let copy: GlinkMediaCopy? = try await withCheckedThrowingContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    continuation.resume(with: Result { try url.map { try GlinkMediaCopy(copying: $0, type: type) } })
                }
            }
            if let copy { return try await copy.prepare(intake: intake) }
        }
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
        return try await GlinkMediaInput.bytes(data, type).prepare(intake: intake)
    }

    private func upload(_ inputs: [GlinkMediaInput]) async {
        localError = nil
        for input in inputs {
            await attach { try await input.prepare(intake: store.configuration.isIntake) }
        }
    }

    private func attach(_ prepare: () async throws -> GlinkPreparedMedia) async {
        pendingUploads += 1
        defer { pendingUploads -= 1 }
        do {
            isOptimizing = true
            defer { isOptimizing = false }
            let file = try await prepare()
            isOptimizing = false
            try await draft.add(
                store: store, data: file.data, fileName: file.fileName, mimeType: file.mimeType, emailProof: emailProof
            )
        } catch {
            localError = error.localizedDescription
        }
    }

    private func submitIfReady() {
        guard canSubmit else { return }
        Task { await submit() }
    }

    private func submit() async {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDetails = details.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSubmit else { return }
        pendingUploads += 1
        defer { pendingUploads -= 1 }

        diagnosticsPreviewTask?.cancel()
        diagnosticsPreviewTask = nil
        isLoadingDiagnosticsPreview = false

        let precollectedSnapshot: String? = if includeDiagnostics && didAttemptDiagnosticsPreview {
            diagnosticsPreviewText ?? ""
        } else {
            nil
        }

        localError = nil
        do {
            let content = try await store.prepareReportContent(
                title: trimmedTitle, content: trimmedDetails, includeDiagnostics: includeDiagnostics,
                precollectedDiagnostics: precollectedSnapshot
            )
            let created = try await store.submitReport(
                title: trimmedTitle,
                content: content,
                categoryId: selectedCategoryId.isEmpty ? nil : selectedCategoryId,
                imageIds: try await draft.send(store: store),
                meta: metadataProvider?(),
                emailProof: emailProof,
                reporterEmail: reporterEmail
            )
            title = ""
            details = ""
            draft.files = []
            diagnosticsPreviewText = nil
            didAttemptDiagnosticsPreview = false
            isDiagnosticsPreviewExpanded = false
            if let link = store.submittedClaim { submitted = (created.id, link) }
            onSubmitted?(created)
            if !store.configuration.isIntake { dismiss() }
        } catch {
            draft.invalidateMissingUploads(after: error)
            localError = error.localizedDescription
        }
    }
}

private struct GlinkEmailVerificationCard: View {
    let store: GlinkStore
    @Binding var verification: GlinkVerifyConfirm?
    @State private var challengeId: String?
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Verify email to submit").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
            }
            if let email = store.status?.reportingEmail, !email.isEmpty {
                Text(email).font(.caption).foregroundStyle(.secondary)
            }
            if challengeId != nil {
                #if os(macOS)
                GlinkDropForwardingTextField(
                    placeholder: "6-digit code", text: $code, drop: nil, onSubmit: { Task { await confirm() } },
                    allowsAutocorrection: false, contentType: .oneTimeCode
                )
                #else
                TextField("6-digit code", text: $code)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.oneTimeCode)
                    .keyboardType(.numberPad)
                    .onSubmit { Task { await confirm() } }
                #endif
            }
            HStack {
                Button(challengeId == nil ? "Send Code" : "Resend") {
                    Task { await send() }
                }
                if verification != nil {
                    Button("Refresh status") {
                        Task { await refresh() }
                    }
                } else if challengeId != nil {
                    Spacer()
                    Button("Verify") { Task { await confirm() } }
                        .buttonStyle(GlinkActionButtonStyle())
                        .disabled(!GlinkStore.isValidVerificationCode(code))
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .disabled(busy)
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private func send() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            challengeId = try await store.startEmailVerification().challengeId
            verification = nil
            code = ""
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func confirm() async {
        guard !busy, let challengeId, GlinkStore.isValidVerificationCode(code) else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            verification = try await store.confirmEmailVerification(challengeId: challengeId, code: code)
            self.challengeId = nil
            code = ""
            if store.status?.emailVerified != true {
                error = store.errorMessage ?? "Code accepted. Refresh status to continue."
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        if await store.refreshStatus()?.emailVerified != true {
            error = store.errorMessage ?? "Email still unverified. Request a new code."
        }
    }
}
