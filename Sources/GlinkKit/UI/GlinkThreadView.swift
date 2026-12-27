import GlinkCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Thread Detail View

public struct GlinkThreadView: View {
    @Bindable private var store: GlinkStore
    private let thread: GlinkThread
    private let onReplied: (() -> Void)?

    #if os(macOS)
    @State private var isDropTargeted = false
    #endif
    @State private var replyText: String = ""
    @State private var draft = GlinkDraftFiles()
    @State private var isFileImporterPresented: Bool = false
    @State private var isOptimizing = false
    @State private var isUploading: Bool = false
    @State private var uploadError: String?

    public init(store: GlinkStore, thread: GlinkThread) {
        self.init(store: store, thread: thread, onReplied: nil)
    }

    init(store: GlinkStore, thread: GlinkThread, onReplied: (() -> Void)?) {
        self.store = store
        self.thread = thread
        self.onReplied = onReplied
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
                            GlinkDateLabel(date: thread.createdAt)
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
                                    GlinkDateLabel(date: event.createdAt)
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
                                GlinkDateLabel(date: comment.createdAt)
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

                if isUploading {
                    Text(isOptimizing ? "Optimizing media..." : "Uploading...")
                        .font(.caption).foregroundStyle(.secondary)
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

                    #if os(macOS)
                    GlinkDropForwardingTextEditor(
                        text: $replyText,
                        drop: GlinkAttachmentDrop(isTargeted: $isDropTargeted) { inputs in
                            guard thread.locked != true, !isUploading, !store.isSubmitting else { return }
                            Task { await uploadFiles(inputs) }
                        },
                        lineLimit: 4
                    )
                    .padding(.vertical, 4)
                    .overlay(alignment: .leading) {
                        if replyText.isEmpty {
                            Text("Reply...").foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25))
                            .allowsHitTesting(false)
                    }
                    #else
                    TextField("Reply...", text: $replyText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                        .disabled(store.isSubmitting)
                    #endif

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
            allowedContentTypes: GlinkUIHelpers.allowedPickerContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { await uploadFiles(urls.map(GlinkMediaInput.file)) }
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

    private func uploadFiles(_ inputs: [GlinkMediaInput]) async {
        isUploading = true
        uploadError = nil
        defer { isUploading = false }

        for input in inputs {
            do {
                isOptimizing = true
                defer { isOptimizing = false }
                let file = try await input.prepare(intake: store.configuration.isIntake)
                isOptimizing = false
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
            onReplied?()
            uploadError = nil
        } catch {
            draft.invalidateMissingUploads(after: error)
            uploadError = error.localizedDescription
        }
    }
}
