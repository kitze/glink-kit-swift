import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import GlinkKit

final class GlinkReportMediaTests: XCTestCase {
    func testTitleFocus() {
        let focus = GlinkReportSheet.shouldAutoFocusTitle
        XCTAssertTrue(focus(false, false))
        XCTAssertFalse(focus(true, false))
        XCTAssertTrue(focus(false, false))
        XCTAssertFalse(focus(false, true))
        XCTAssertFalse(focus(true, true))
    }

    func testPickerAndDropTypes() throws {
        let types: [UTType] = [
            .image, .png, .jpeg, .gif, .webP, .heic, .tiff, .bmp,
            .movie, .video, .mpeg4Movie, .quickTimeMovie, try XCTUnwrap(UTType(mimeType: "video/webm")),
        ]
        let picker = GlinkUIHelpers.allowedPickerContentTypes
        XCTAssertTrue(Set(types).isSubset(of: picker))
        XCTAssertFalse(picker.contains(.fileURL))
        XCTAssertFalse(picker.contains(.audiovisualContent))
        for ext in ["mp3", "m4a"] {
            let audio = try XCTUnwrap(UTType(filenameExtension: ext))
            XCTAssertFalse(picker.contains { audio.conforms(to: $0) })
        }
        XCTAssertTrue(Set(types + [.fileURL, .audiovisualContent]).isSubset(of: GlinkUIHelpers.allowedDropContentTypes))
    }

    @MainActor
    func testProviderPrefersPNGButKeepsOriginalFileURLs() {
        let provider = NSItemProvider()
        for type in [UTType.tiff, .jpeg, .png, .fileURL] {
            provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
                completion(Data(), nil)
                return nil
            }
            let expected: UTType = type == .jpeg ? .tiff : type
            XCTAssertEqual(GlinkReportSheet.preferredDropType(for: provider), expected)
        }
    }

    func testRejectsPDFBeforeRasterization() async throws {
        let buffer = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: buffer))
        var bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        context.fill(bounds)
        context.endPDFPage()
        context.closePDF()
        let pdf = buffer as Data
        let document = try XCTUnwrap(CGDataProvider(data: pdf as CFData))
        XCTAssertEqual(CGPDFDocument(document)?.numberOfPages, 1)

        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let original = base.appendingPathExtension("pdf")
        let renamed = base.appendingPathExtension("png")
        defer {
            try? FileManager.default.removeItem(at: original)
            try? FileManager.default.removeItem(at: renamed)
        }
        try pdf.write(to: original)
        try pdf.write(to: renamed)

        func assertUnsupported(_ operation: () async throws -> GlinkPreparedMedia) async {
            do {
                _ = try await operation()
                XCTFail("Accepted an unsupported file")
            } catch let error as GlinkAPIError {
                XCTAssertEqual(error.status, 415)
                XCTAssertEqual(error.code, "INVALID_FILE_TYPE")
                XCTAssertEqual(error.message, "Unsupported file type. Choose an image or video.")
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
        await assertUnsupported { try await GlinkPreparedMedia.prepare(fileURL: original, intake: false) }
        await assertUnsupported { try await GlinkPreparedMedia.prepare(fileURL: renamed, intake: true) }
        await assertUnsupported { try await GlinkReportImage.prepare(pdf) }

        // Even decodable image bytes cannot override an unsupported extension.
        try imageData(.png).write(to: original)
        await assertUnsupported {
            try await GlinkPreparedMedia.prepare(fileURL: original, intake: false, typeHint: .png)
        }
    }

    private func imageData(_ type: UTType, frames: Int = 1, metadata: [CFString: Any] = [:]) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 4000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let buffer = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(buffer, type.identifier as CFString, frames, nil))
        for index in 0..<frames {
            context.setFillColor(gray: CGFloat(index), alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 4000, height: 1000))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), metadata as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return buffer as Data
    }

    func testOrientationDownscaleAndPrivacy() async throws {
        let data = try imageData(.jpeg, metadata: [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 32, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "private"],
        ])
        func properties(_ data: Data) throws -> [CFString: Any] {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        }
        let original = try properties(data)
        XCTAssertNotNil(original[kCGImagePropertyGPSDictionary])
        XCTAssertNotNil(original[kCGImagePropertyExifDictionary])
        let output = try await GlinkReportImage.prepare(data)
        let props = try properties(output.data)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 3072)
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 768)
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertNil(exif?[kCGImagePropertyExifUserComment])
        let smaller = try await GlinkReportImage.prepare(data, maxBytes: output.data.count / 2)
        XCTAssertLessThanOrEqual(smaller.data.count, output.data.count / 2)
        XCTAssertLessThan(try XCTUnwrap(properties(smaller.data)[kCGImagePropertyPixelHeight] as? Int), 3072)
    }

    func testAnimatedGIFAndRawImageLimit() async throws {
        let gif = try imageData(.gif, frames: 2)
        let output = try await GlinkReportImage.prepare(gif, maxBytes: gif.count)
        XCTAssertEqual(output.mimeType, "image/gif")
        XCTAssertEqual(output.data, gif)
        do {
            _ = try await GlinkReportImage.prepare(Data(count: GlinkUploadConstraints.maxRawImageInputBytes + 1))
            XCTFail("Accepted an oversized image")
        } catch let error as GlinkAPIError { XCTAssertEqual(error.status, 413) }
    }

    private func writeMovie(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(adaptor.pixelBufferPool)
        let deadline = ContinuousClock.now + .seconds(10)
        for index in 0..<12 {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw writer.error ?? URLError(.timedOut)
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            let frame = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            memset(CVPixelBufferGetBaseAddress(frame), Int32(index * 16), CVPixelBufferGetDataSize(frame))
            CVPixelBufferUnlockBaseAddress(frame, [])
            XCTAssertTrue(adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 12)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }

    func testQuickTimeExportAndCleanup() async throws {
        let temp = FileManager.default.temporaryDirectory
        func exports() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: temp.path).filter { $0.hasPrefix("glink-video-") })
        }
        let before = try exports()
        let mov = temp.appendingPathComponent("\(UUID()).mov")
        let mp4 = temp.appendingPathComponent("\(UUID()).mp4")
        defer {
            try? FileManager.default.removeItem(at: mov)
            try? FileManager.default.removeItem(at: mp4)
        }
        try await writeMovie(to: mov)
        let budget = 1024 * 1024
        let result = try await GlinkReportVideo.prepare(fileURL: mov, mimeType: "video/quicktime", maxBytes: budget)
        XCTAssertEqual(result.mimeType, "video/mp4")
        XCTAssertTrue(result.fileName.hasSuffix(".mp4"))
        XCTAssertLessThanOrEqual(result.data.count, budget)
        XCTAssertEqual(String(decoding: result.data[4..<8], as: UTF8.self), "ftyp")
        try result.data.write(to: mp4)
        let asset = AVURLAsset(url: mp4)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let descriptions = try await XCTUnwrap(tracks.first).load(.formatDescriptions)
        XCTAssertEqual(descriptions.first?.mediaSubType.rawValue, kCMVideoCodecType_H264)
        let fallback = try await GlinkReportVideo.prepare(Data(contentsOf: mov), mimeType: "video/quicktime", maxBytes: budget)
        XCTAssertEqual(fallback.mimeType, "video/mp4")
        XCTAssertEqual(try exports(), before)
    }

    func testProviderCopiesCleanUpOnSuccessAndFailure() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try imageData(.tiff).write(to: url)
        let copy = try GlinkMediaCopy(copying: url, type: .tiff)
        try Data([0]).write(to: url, options: .atomic)
        let output = try await copy.prepare(intake: true)
        XCTAssertEqual(output.mimeType, "image/jpeg")
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.url.path))
        let invalid = try GlinkMediaCopy(copying: url, type: .tiff)
        do {
            _ = try await invalid.prepare(intake: false)
            XCTFail("Accepted invalid media")
        } catch is GlinkAPIError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: invalid.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testMixedCaseWebMPassthrough() async throws {
        let data = Data([0x1A, 0x45, 0xDF, 0xA3])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        let bytes = try await GlinkReportVideo.prepare(data, mimeType: "VIDEO/WEBM", maxBytes: data.count)
        let file = try await GlinkReportVideo.prepare(fileURL: url, mimeType: "VIDEO/WEBM", maxBytes: data.count)
        for media in [bytes, file] {
            XCTAssertEqual(media.data, data)
            XCTAssertEqual(media.mimeType, "video/webm")
        }
    }

    func testWebMAndRawVideoLimit() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).webm")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = Data([0x1A, 0x45, 0xDF, 0xA3])
        try data.write(to: url)
        let output = try await GlinkReportVideo.prepare(fileURL: url, mimeType: "video/webm", maxBytes: data.count)
        XCTAssertEqual(output.data, data)
        XCTAssertEqual(output.mimeType, "video/webm")
        do {
            _ = try await GlinkReportVideo.prepare(data, mimeType: "video/webm", maxBytes: 3)
            XCTFail("Accepted an oversized WebM")
        } catch let error as GlinkAPIError { XCTAssertTrue(error.message.contains("WebM")) }

        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(GlinkUploadConstraints.maxRawVideoInputBytes + 1))
        try file.close()
        do {
            _ = try await GlinkPreparedMedia.prepare(fileURL: url, intake: true)
            XCTFail("Accepted an oversized video")
        } catch let error as GlinkAPIError {
            XCTAssertEqual(error.status, 413)
            XCTAssertTrue(error.message.contains("250 MiB"))
        }
    }
}
