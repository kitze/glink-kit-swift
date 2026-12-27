import AVFoundation
import Foundation
import GlinkCore
import UniformTypeIdentifiers

enum GlinkReportVideo {
    private static let presets = [
        AVAssetExportPreset1280x720,
        AVAssetExportPreset960x540,
        AVAssetExportPreset640x480,
        AVAssetExportPresetMediumQuality,
        AVAssetExportPresetLowQuality,
    ]

    static func prepare(_ data: Data, mimeType: String, maxBytes: Int) async throws -> GlinkPreparedMedia {
        try checkSize(data.count)
        if mimeType.lowercased() == "video/webm" {
            try checkWebMSize(data.count, maxBytes: maxBytes)
            return GlinkPreparedMedia(data: data, fileName: "video.webm", mimeType: "video/webm")
        }
        let ext = UTType(mimeType: mimeType)?.preferredFilenameExtension ?? "mov"
        let url = temporaryURL(extension: ext)
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        let video = try await prepare(fileURL: url, mimeType: mimeType, maxBytes: maxBytes)
        return GlinkPreparedMedia(data: video.data, fileName: "video.mp4", mimeType: video.mimeType)
    }

    static func prepare(fileURL: URL, mimeType: String, maxBytes: Int) async throws -> GlinkPreparedMedia {
        let size = try GlinkPreparedMedia.fileSize(fileURL)
        try checkSize(size)
        if mimeType.lowercased() == "video/webm" || fileURL.pathExtension.lowercased() == "webm" {
            try checkWebMSize(size, maxBytes: maxBytes)
            let data = try Data(contentsOf: fileURL)
            try checkWebMSize(data.count, maxBytes: maxBytes)
            return GlinkPreparedMedia(data: data, fileName: fileURL.lastPathComponent, mimeType: "video/webm")
        }

        let asset = AVURLAsset(url: fileURL)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw GlinkAPIError(status: 415, message: "Choose a file with a video track.")
        }
        for preset in presets {
            try Task.checkCancellation()
            guard let session = AVAssetExportSession(asset: asset, presetName: preset),
                  session.supportedFileTypes.contains(.mp4) else { continue }
            let url = temporaryURL(extension: "mp4")
            defer { try? FileManager.default.removeItem(at: url) }
            session.shouldOptimizeForNetworkUse = true
            session.fileLengthLimit = Int64(maxBytes)
            do {
                if #available(macOS 15, iOS 18, *) {
                    try await session.export(to: url, as: .mp4)
                } else {
                    session.outputURL = url
                    session.outputFileType = .mp4
                    await session.export()
                    guard session.status == .completed else { continue }
                }
            } catch {
                try Task.checkCancellation()
                continue
            }
            guard try GlinkPreparedMedia.fileSize(url) <= maxBytes else { continue }
            let data = try Data(contentsOf: url)
            guard !data.isEmpty, data.count <= maxBytes else { continue }
            return GlinkPreparedMedia(
                data: data, fileName: fileURL.deletingPathExtension().lastPathComponent + ".mp4", mimeType: "video/mp4"
            )
        }
        throw GlinkAPIError(status: 413, message: "Couldn’t compress this video. Try a shorter clip.")
    }

    private static func temporaryURL(extension ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("glink-video-\(UUID()).\(ext)")
    }

    private static func checkSize(_ count: Int) throws {
        guard count > 0, count <= GlinkUploadConstraints.maxRawVideoInputBytes else {
            throw GlinkAPIError(status: 413, message: "Choose a nonempty video up to 250 MiB.")
        }
    }

    private static func checkWebMSize(_ count: Int, maxBytes: Int) throws {
        guard count <= maxBytes else {
            throw GlinkAPIError(status: 413, message: "WebM is too large. Trim the video or choose an MP4 or MOV.")
        }
    }
}
