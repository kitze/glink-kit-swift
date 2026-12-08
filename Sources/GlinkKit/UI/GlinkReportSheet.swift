import GlinkCore
import SwiftUI
import UniformTypeIdentifiers

/// Spotlight / menu-ready Bug / Feature / Improvement report sheet supporting file picker,
/// drag-and-drop (images & videos), macOS clipboard screenshot paste, attachment preview chips,
/// and inline 2-step desktop OTP authentication when `store.needsDesktopAuth` is true.
public struct GlinkReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable private var store: GlinkStore

    private let metadataProvider: (@Sendable () -> [String: GlinkJSONValue])?
    private let onSubmitted: ((GlinkCreatedRequest) -> Void)?

    @State private var selectedCategoryId: String = ""
    @State private var title: String = ""
    @State private var details: String = ""
    @State private var attachments: [GlinkUploadedAttachment] = []
    @State private var isFileImporterPresented: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var isUploading: Bool = false
    @State private var localError: String?

    public init(
        store: GlinkStore,
        metadataProvider: (@Sendable () -> [String: GlinkJSONValue])? = nil,
        onSubmitted: ((GlinkCreatedRequest) -> Void)? = nil
    ) {
        self.store = store
        self.metadataProvider = metadataProvider
        self.onSubmitted = onSubmitted
    }

    private var categories: [GlinkCategory] {
        store.status?.categories ?? []
    }

    private var canSubmit: Bool {
        !store.needsDesktopAuth
            && !store.isSubmitting
            && !isUploading
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("New Report")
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

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if store.needsDesktopAuth {
                        GlinkDesktopAuthInlineView(store: store) {
                            syncDefaultCategory()
                        }
                    } else {
                        if !categories.isEmpty {
                            categoryPicker
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Title")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            TextField("Short summary", text: $title)
                                .textFieldStyle(.roundedBorder)
                                .disabled(store.isSubmitting)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Details")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            TextEditor(text: $details)
                                .font(.body)
                                .frame(minHeight: 120)
                                .padding(4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                )
                                .disabled(store.isSubmitting)
                        }

                        attachmentsSection
                    }

                    if let localError {
                        Text(localError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(16)
            }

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

                Button {
                    Task { await submit() }
                } label: {
                    if store.isSubmitting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Submit")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        #if os(macOS)
        .frame(width: 460, height: 460)
        #else
        .frame(minWidth: 320, minHeight: 420)
        #endif
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: GlinkUIHelpers.allowedUploadContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { await uploadURLs(urls) }
            case .failure(let error):
                localError = error.localizedDescription
            }
        }
        .task {
            if store.status == nil && !store.needsDesktopAuth {
                _ = await store.refreshStatus()
            }
            syncDefaultCategory()
        }
        .onChange(of: store.status?.categories) { _, _ in
            syncDefaultCategory()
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

                #if canImport(AppKit)
                Button {
                    pasteFromClipboard()
                } label: {
                    Label("Paste Image", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isUploading || store.isSubmitting)
                #endif

                if isUploading {
                    ProgressView()
                        .controlSize(.small)
                }

                Spacer()

                Text("Drop images or videos")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(attachments) { attachment in
                            HStack(spacing: 4) {
                                Image(systemName: GlinkUploadConstraints.isVideoMIME(attachment.mimeType) ? "film" : "photo")
                                    .font(.caption2)
                                Text(attachment.fileName)
                                    .font(.caption)
                                    .lineLimit(1)
                                Button {
                                    attachments.removeAll { $0.id == attachment.id }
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
                    isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25),
                    style: StrokeStyle(lineWidth: 1, dash: [4])
                )
        )
        .onDrop(of: [.fileURL, .png, .jpeg, .gif, .movie], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private func syncDefaultCategory() {
        if selectedCategoryId.isEmpty, let first = categories.first {
            selectedCategoryId = first.id
        } else if !selectedCategoryId.isEmpty, !categories.contains(where: { $0.id == selectedCategoryId }), let first = categories.first {
            selectedCategoryId = first.id
        }
    }

    #if canImport(AppKit)
    private func pasteFromClipboard() {
        guard let item = GlinkUIHelpers.readClipboardImage() else {
            localError = "No supported image found on clipboard."
            return
        }
        Task {
            await uploadRawData(data: item.data, fileName: item.fileName, mimeType: item.mimeType)
        }
    }
    #endif

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let resolvedURL: URL?
                    if let url = item as? URL {
                        resolvedURL = url
                    } else if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        resolvedURL = nil
                    }
                    guard let url = resolvedURL else { return }
                    Task { @MainActor in
                        await self.uploadURLs([url])
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.png.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, _ in
                    guard let data, !data.isEmpty else { return }
                    let name = "dropped-\(Int(Date().timeIntervalSince1970)).png"
                    Task { @MainActor in
                        await self.uploadRawData(data: data, fileName: name, mimeType: "image/png")
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.jpeg.identifier) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.jpeg.identifier) { data, _ in
                    guard let data, !data.isEmpty else { return }
                    let name = "dropped-\(Int(Date().timeIntervalSince1970)).jpg"
                    Task { @MainActor in
                        await self.uploadRawData(data: data, fileName: name, mimeType: "image/jpeg")
                    }
                }
            }
        }
        return accepted
    }

    private func uploadURLs(_ urls: [URL]) async {
        isUploading = true
        localError = nil
        defer { isUploading = false }

        for url in urls {
            do {
                let file = try GlinkUIHelpers.readSecurityScopedFile(url)
                let uploaded = try await store.uploadAttachment(
                    data: file.data,
                    fileName: file.fileName,
                    mimeType: file.mimeType
                )
                attachments.append(uploaded)
            } catch {
                localError = error.localizedDescription
            }
        }
    }

    private func uploadRawData(data: Data, fileName: String, mimeType: String) async {
        isUploading = true
        localError = nil
        defer { isUploading = false }

        do {
            let uploaded = try await store.uploadAttachment(
                data: data,
                fileName: fileName,
                mimeType: mimeType
            )
            attachments.append(uploaded)
        } catch {
            localError = error.localizedDescription
        }
    }

    private func submit() async {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDetails = details.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedDetails.isEmpty else { return }

        localError = nil
        do {
            let created = try await store.submitReport(
                title: trimmedTitle,
                content: trimmedDetails,
                categoryId: selectedCategoryId.isEmpty ? nil : selectedCategoryId,
                imageIds: attachments.map(\.imageId),
                meta: metadataProvider?()
            )
            title = ""
            details = ""
            attachments = []
            onSubmitted?(created)
            dismiss()
        } catch {
            localError = error.localizedDescription
        }
    }
}
