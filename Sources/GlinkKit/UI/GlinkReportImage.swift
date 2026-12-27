import Foundation
import GlinkCore
import ImageIO
import UniformTypeIdentifiers

enum GlinkReportImage {
    static func supports(_ type: UTType) -> Bool {
        type.conforms(to: .image) && !type.conforms(to: .pdf)
    }

    static func prepare(
        _ data: Data, maxBytes: Int = GlinkUploadConstraints.maxImageBytes
    ) async throws -> GlinkPreparedMedia {
        guard data.count <= GlinkUploadConstraints.maxRawImageInputBytes else {
            throw GlinkAPIError(status: 413, message: "Choose an image up to 50 MiB.")
        }
        // ImageIO can render PDF pages. Validate the bytes before requesting a thumbnail.
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), supports(type) else {
            throw GlinkPreparedMedia.unsupportedType
        }
        if type == .gif, CGImageSourceGetCount(source) > 1, data.count <= maxBytes {
            return GlinkPreparedMedia(data: data, fileName: "animation.gif", mimeType: "image/gif")
        }

        // Decode at the target size, apply orientation, and omit source metadata.
        var encodings: [(UTType, Double)] = [(.jpeg, 0.85), (.jpeg, 0.72), (.jpeg, 0.55), (.jpeg, 0.40)]
        if type == .png { encodings.insert((.png, 1), at: 0) }
        for size in [3072, 2048, 1600, 1280] {
            try Task.checkCancellation()
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw GlinkAPIError(status: 400, message: "Couldn’t open this image.")
            }
            for (encoding, quality) in encodings {
                let buffer = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(buffer, encoding.identifier as CFString, 1, nil)
                else { continue }
                let properties = [kCGImageDestinationLossyCompressionQuality: quality]
                CGImageDestinationAddImage(destination, image, properties as CFDictionary)
                guard CGImageDestinationFinalize(destination), buffer.length > 0,
                      buffer.length <= maxBytes else { continue }
                return GlinkPreparedMedia(
                    data: buffer as Data,
                    fileName: encoding == .png ? "image.png" : "image.jpg",
                    mimeType: encoding == .png ? "image/png" : "image/jpeg"
                )
            }
        }
        throw GlinkAPIError(status: 413, message: "Couldn’t prepare this image within the size limit.")
    }
}
