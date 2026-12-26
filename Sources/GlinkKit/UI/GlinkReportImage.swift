import Foundation
import GlinkCore
import ImageIO
import UniformTypeIdentifiers

struct GlinkReportImage: Sendable {
    let data: Data
    let fileName: String
    let mimeType: String

    // Decode at the target size, apply orientation, and omit source metadata.
    static func prepare(_ data: Data, maxBytes: Int = GlinkUploadConstraints.maxImageBytes) async throws -> Self {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 3072,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw GlinkAPIError(status: 400, message: "Couldn’t open this image.")
        }

        // Preserve screenshot text losslessly when possible. Convert camera formats to JPEG.
        let isPNG = CGImageSourceGetType(source) as String? == UTType.png.identifier
        var encodings: [(UTType, Double)] = [(.jpeg, 0.85), (.jpeg, 0.7), (.jpeg, 0.5)]
        if isPNG { encodings.insert((.png, 1), at: 0) }
        for (type, quality) in encodings {
            let buffer = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(buffer, type.identifier as CFString, 1, nil)
            else { continue }
            let properties = [kCGImageDestinationLossyCompressionQuality: quality]
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination), buffer.length > 0,
                  buffer.length <= maxBytes else { continue }
            let name = "screenshot-\(UUID().uuidString)"
            return Self(
                data: buffer as Data,
                fileName: name + (type == .png ? ".png" : ".jpg"),
                mimeType: type == .png ? "image/png" : "image/jpeg"
            )
        }
        throw GlinkAPIError(status: 400, message: "Couldn’t prepare this image within the size limit.")
    }
}
