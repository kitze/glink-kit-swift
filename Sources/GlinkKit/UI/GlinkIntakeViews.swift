import GlinkCore
import SwiftUI
import UniformTypeIdentifiers

extension View {
    func glinkCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return background(.thinMaterial, in: shape)
            .overlay(shape.strokeBorder(.separator, lineWidth: 0.5))
    }
}

/// Keep Intake files local until Send. Reuse successful uploads if a later file fails.
@MainActor
@Observable
final class GlinkDraftFiles {
    struct File: Identifiable {
        let id = UUID()
        let fileName: String
        let mimeType: String
        var data: Data?
        var imageId: String?
        var uploadedAt: ContinuousClock.Instant?
    }
    var files: [File] = []

    func add(store: GlinkStore, data: Data, fileName: String, mimeType: String, emailProof: String? = nil) async throws {
        if store.configuration.isIntake {
            guard files.count < 5, data.count <= GlinkUploadConstraints.maxIntakeBytes else {
                throw GlinkAPIError(status: 413, message: "Attach up to 5 files of 5 MiB each.")
            }
            let type = try GlinkUploadConstraints.validate(mimeType: mimeType, byteCount: data.count)
            guard type != "video/quicktime" else {
                throw GlinkAPIError(status: 415, message: "Choose an MP4 or WebM video.")
            }
            files.append(File(fileName: fileName, mimeType: type, data: data))
        } else {
            let uploaded = try await store.uploadAttachment(
                data: data, fileName: fileName, mimeType: mimeType, emailProof: emailProof
            )
            files.append(File(fileName: fileName, mimeType: mimeType, imageId: uploaded.imageId))
        }
    }

    func send(store: GlinkStore) async throws -> [String] {
        for file in files {
            guard let data = file.data else { continue }
            if file.imageId != nil, let uploadedAt = file.uploadedAt,
               uploadedAt.duration(to: .now) < .seconds(7200) { continue }
            let uploaded = try await store.client.uploadIntakeAttachment(data)
            guard let index = files.firstIndex(where: { $0.id == file.id }) else { continue }
            files[index].imageId = uploaded.id
            files[index].uploadedAt = .now
        }
        return files.compactMap(\.imageId)
    }

    /// Keep the local bytes until success so a retry can replace expired pending files.
    func invalidateMissingUploads(after error: Error) {
        guard let apiError = error as? GlinkAPIError, [404, 410].contains(apiError.status) else { return }
        for index in files.indices where files[index].data != nil {
            files[index].imageId = nil
            files[index].uploadedAt = nil
        }
    }
}

public struct GlinkDigestView: View {
    private let digest: GlinkDigest

    public init(digest: GlinkDigest) { self.digest = digest }

    nonisolated static func heading(title: String, fromVersion: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let version = fromVersion.hasPrefix("v") ? fromVersion : "v" + fromVersion
        return "What's new since \(version)"
    }

    public var body: some View {
        if digest.shouldPresent {
            VStack(alignment: .leading, spacing: 16) {
                Text(Self.heading(title: digest.title, fromVersion: digest.fromVersion))
                    .font(.title3.bold())
                group("Features", digest.groups.features)
                group("Improvements", digest.groups.improvements)
                group("Bug Fixes", digest.groups.bugFixes)
                group("Other", digest.groups.other)
                ForEach(digest.releases) { release in
                    ForEach(release.entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(release.title).font(.headline)
                            Text(entry.content).textSelection(.enabled)
                            ForEach(entry.media, id: \.url) { media in
                                if let url = try? GlinkValidator.validateSafeRemoteURL(media.url) {
                                    Link("View media", destination: url)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func group(_ title: String, _ changes: [GlinkDigest.Change]) -> some View {
        if !changes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                ForEach(changes) { change in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.secondary)
                        Text(change.title).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

struct GlinkClaimButton: View {
    let store: GlinkStore
    let reportID: String
    let link: GlinkClaimLink?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading) {
            Button {
                busy = true
                error = nil
                Task {
                    defer { busy = false }
                    do {
                        let current: GlinkClaimLink
                        if let link, !link.needsRefresh {
                            current = link
                        } else {
                            current = try await store.client.claimLink(for: reportID)
                        }
                        try await store.openClaimLink(current)
                    } catch { self.error = error.localizedDescription }
                }
            } label: {
                Label("Claim on Glink", systemImage: "arrow.up.right.square")
            }
            .buttonStyle(GlinkActionButtonStyle())
            .disabled(busy)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }
}

enum GlinkAttachmentSource: Equatable {
    case privateFile
    case remote(URL)
    case unavailable

    init(_ attachment: GlinkAttachment, configuration: GlinkConfiguration) {
        if configuration.isIntake && attachment.requiresAuth == true {
            self = .privateFile
        } else if let url = try? GlinkValidator.validateSafeRemoteURL(attachment.url) {
            self = .remote(url)
        } else {
            self = .unavailable
        }
    }
}

struct GlinkPrivateAttachment: View {
    let store: GlinkStore
    let attachment: GlinkAttachment
    @State private var bytes: Data?
    @State private var failed = false
    @State private var exporting = false

    private var type: UTType { UTType(mimeType: attachment.mimeType) ?? .data }
    private var image: Image? {
        guard let bytes, type.conforms(to: .image) else { return nil }
        #if os(macOS)
        return NSImage(data: bytes).map { Image(nsImage: $0) }
        #else
        return UIImage(data: bytes).map { Image(uiImage: $0) }
        #endif
    }

    var body: some View {
        Group {
            if let bytes {
                Button { exporting = true } label: {
                    if let image {
                        image.resizable().scaledToFit().frame(width: 108, height: 76)
                    } else {
                        Label("Save file", systemImage: "square.and.arrow.down")
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Save attachment")
                .fileExporter(isPresented: $exporting, document: AttachmentDocument(data: bytes),
                              contentType: type, defaultFilename: "Attachment") { _ in }
            } else if failed {
                Text("Attachment unavailable").font(.caption)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: attachment.id) {
            do { bytes = try await store.client.attachmentData(id: attachment.id) }
            catch { failed = true }
        }
    }

    private struct AttachmentDocument: FileDocument {
        static var readableContentTypes: [UTType] { [.data] }
        let data: Data
        init(data: Data) { self.data = data }
        init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
        func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
            FileWrapper(regularFileWithContents: data)
        }
    }
}
