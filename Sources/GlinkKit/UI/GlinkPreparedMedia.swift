#if os(iOS)
import CoreTransferable
#endif
import Foundation
import GlinkCore
import UniformTypeIdentifiers

enum GlinkMediaInput: Sendable {
    case file(URL)
    case bytes(Data, UTType)

    func prepare(intake: Bool) async throws -> GlinkPreparedMedia {
        switch self {
        case .file(let url):
            return try await GlinkPreparedMedia.prepare(fileURL: url, intake: intake)
        case .bytes(let data, let type):
            if GlinkReportImage.supports(type) {
                return try await GlinkReportImage.prepare(data)
            }
            guard type.conforms(to: .audiovisualContent), !type.conforms(to: .audio) else {
                throw GlinkPreparedMedia.unsupportedType
            }
            return try await GlinkReportVideo.prepare(
                data, mimeType: type.preferredMIMEType ?? "video/quicktime",
                maxBytes: intake ? GlinkUploadConstraints.maxIntakeVideoBytes : GlinkUploadConstraints.maxVideoBytes
            )
        }
    }
}

struct GlinkPreparedMedia: Sendable {
    let data: Data
    let fileName: String
    let mimeType: String

    static let unsupportedType = GlinkAPIError(
        status: 415, code: "INVALID_FILE_TYPE", message: "Unsupported file type. Choose an image or video."
    )

    static func fileSize(_ url: URL) throws -> Int {
        guard url.isFileURL else { throw GlinkAPIError(status: 400, message: "Choose a local file.") }
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize else {
            throw GlinkAPIError(status: 400, message: "Couldn’t read this file.")
        }
        return size
    }

    static func prepare(fileURL url: URL, intake: Bool, typeHint: UTType? = nil) async throws -> Self {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        let mime = GlinkUIHelpers.mimeType(for: url)
        // A provider hint must never override an explicit file extension.
        let type = url.pathExtension.isEmpty ? typeHint : UTType(filenameExtension: url.pathExtension)
        if mime.hasPrefix("video/") || type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true {
            return try await GlinkReportVideo.prepare(
                fileURL: url, mimeType: mime,
                maxBytes: intake ? GlinkUploadConstraints.maxIntakeVideoBytes : GlinkUploadConstraints.maxVideoBytes
            )
        }
        guard let type, GlinkReportImage.supports(type) else { throw unsupportedType }
        guard try fileSize(url) <= GlinkUploadConstraints.maxRawImageInputBytes else {
            throw GlinkAPIError(status: 413, message: "Choose an image up to 50 MiB.")
        }
        let result = try await GlinkReportImage.prepare(Data(contentsOf: url))
        let name = url.deletingPathExtension().lastPathComponent
        let ext = (result.fileName as NSString).pathExtension
        return Self(data: result.data, fileName: name + "." + ext, mimeType: result.mimeType)
    }
}

// File providers own their URLs only until the callback returns.
struct GlinkMediaCopy: Sendable {
    let url: URL
    private let type: UTType

    init(copying original: URL, type: UTType) throws {
        self.type = type
        let video = type.conforms(to: .audiovisualContent)
        let limit = video ? GlinkUploadConstraints.maxRawVideoInputBytes : GlinkUploadConstraints.maxRawImageInputBytes
        guard try GlinkPreparedMedia.fileSize(original) <= limit else {
            throw GlinkAPIError(status: 413, message: "Choose a file up to \(limit / 1024 / 1024) MiB.")
        }
        let ext = original.pathExtension.isEmpty
            ? type.preferredFilenameExtension ?? (video ? "mov" : "png") : original.pathExtension
        url = FileManager.default.temporaryDirectory.appendingPathComponent("glink-media-\(UUID()).\(ext)")
        do {
            try FileManager.default.copyItem(at: original, to: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func prepare(intake: Bool) async throws -> GlinkPreparedMedia {
        defer { try? FileManager.default.removeItem(at: url) }
        let media = try await GlinkPreparedMedia.prepare(fileURL: url, intake: intake, typeHint: type)
        let ext = (media.fileName as NSString).pathExtension
        let name = GlinkUploadConstraints.isVideoMIME(media.mimeType) ? "video" : "image"
        return GlinkPreparedMedia(data: media.data, fileName: name + "." + ext, mimeType: media.mimeType)
    }
}

#if os(iOS)
extension GlinkMediaCopy: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try Self(copying: $0.file, type: .movie) }
        FileRepresentation(importedContentType: .image) { try Self(copying: $0.file, type: .image) }
    }
}
#endif
