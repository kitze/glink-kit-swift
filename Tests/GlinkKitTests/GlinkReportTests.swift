import Foundation
@testable import GlinkKit
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("Report attachments and verification")
struct GlinkReportTests {
    @MainActor
    @Test func verificationRetryAndRefresh() async throws {
        let host = "\(UUID().uuidString.lowercased()).test.glink.local"
        let store = try GlinkStore(configuration: GlinkConfiguration(
            baseURL: URL(string: "https://\(host)/api/glink")!,
            tokenStore: GlinkMemoryTokenStore(),
            urlSession: makeMockURLSession()
        ))
        defer { MockHTTPStore.shared.unregister(hosts: [host]) }
        MockHTTPStore.shared.register(hosts: [host]) { request in
            switch request.url.path {
            case "/api/glink/status":
                let verified = MockHTTPStore.shared.requests(forHost: host).count > 1
                return jsonResponse(#"{"enabled":true,"emailVerified":\#(verified),"reportingEmail":"user@example.com"}"#)
            case "/api/glink/verify/start":
                return jsonResponse(#"{"challengeId":"c1","expiresAt":"2030-01-01T00:00:00Z","resendAfterSeconds":30}"#)
            case "/api/glink/verify/confirm":
                let body = try request.jsonObject()
                #expect(body["challengeId"] as? String == "c1")
                if body["code"] as? String == "000000" {
                    return jsonResponse(#"{"verified":false,"email":"user@example.com","emailProof":"","expiresAt":"2030-01-01T00:00:00Z"}"#)
                }
                if body["code"] as? String != "012345" {
                    return jsonResponse(#"{"error":"Incorrect code"}"#, status: 400)
                }
                return jsonResponse(#"{"verified":true,"email":"user@example.com","emailProof":"proof","expiresAt":"2030-01-01T00:00:00Z"}"#)
            default:
                throw URLError(.badURL)
            }
        }

        await store.refreshStatus()
        #expect(store.status?.emailVerified == false)
        let challenge = try await store.startEmailVerification()
        #expect(challenge.challengeId == "c1")
        for code in ["12345", "1234567", "12345a", "１２３４５６", "999999", "000000"] {
            do {
                try await store.confirmEmailVerification(challengeId: challenge.challengeId, code: code)
                Issue.record("Accepted invalid code")
            } catch {
                #expect(store.errorMessage == error.localizedDescription)
                #expect(store.status?.emailVerified == false)
            }
        }
        let result = try await store.confirmEmailVerification(challengeId: challenge.challengeId, code: "012345")
        #expect(result.emailProof == "proof")
        #expect(store.status?.emailVerified == true)
        #expect(store.errorMessage == nil)
        #expect(!store.needsDesktopAuth && !store.hasDesktopSession)
        let paths = MockHTTPStore.shared.requests(forHost: host).map { $0.url.lastPathComponent }
        #expect(paths == ["status", "start", "confirm", "confirm", "confirm", "status"])
    }

    @Test func submissionRequirements() {
        let allowed = GlinkReportSheet.canSubmit
        #expect(allowed(true, false, false, "Title", "Details"))
        #expect(!allowed(nil, false, false, "Title", "Details"))
        #expect(!allowed(false, false, false, "Title", "Details"))
        #expect(!allowed(true, true, false, "Title", "Details"))
        #expect(!allowed(true, false, true, "Title", "Details"))
        #expect(!allowed(true, false, false, " ", "Details"))
        #expect(!allowed(true, false, false, "Title", "\n"))
    }

    @Test func normalizeImages() async throws {
        let context = try #require(CGContext(
            data: nil, width: 4000, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let original = try #require(context.makeImage())
        for type in [UTType.png, .tiff] {
            let buffer = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(buffer, type.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, original, nil)
            try #require(CGImageDestinationFinalize(destination))
            let output = try await GlinkReportImage.prepare(buffer as Data)
            let expected: UTType = type == .png ? .png : .jpeg
            let source = try #require(CGImageSourceCreateWithData(output.data as CFData, nil))
            #expect(CGImageSourceGetType(source) as String? == expected.identifier)
            #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 3072)
            #expect(output.mimeType == expected.preferredMIMEType)
            #expect(output.fileName.hasSuffix(type == .png ? ".png" : ".jpg"))
            #expect(output.data.count <= GlinkUploadConstraints.maxImageBytes)
        }
        await #expect(throws: GlinkAPIError.self) {
            _ = try await GlinkReportImage.prepare(Data())
        }
    }
}

extension GlinkReportTests {
    @Test func intakeCompressesLargeScreenshots() async throws {
        let width = 1536
        let height = 1536
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        // Deterministic noise makes the PNG too large for Intake, but small enough for BFF.
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt32.self)
        var state: UInt32 = 123
        for index in 0..<(width * height) {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            pixels[index] = state
        }
        let buffer = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(destination))
        let bff = try await GlinkReportImage.prepare(buffer as Data)
        #expect(bff.mimeType == "image/png")
        #expect(bff.data.count > GlinkUploadConstraints.maxIntakeBytes)
        let intake = try await GlinkReportImage.prepare(buffer as Data, maxBytes: GlinkUploadConstraints.maxIntakeBytes)
        #expect(intake.mimeType == "image/jpeg")
        #expect(intake.data.count <= GlinkUploadConstraints.maxIntakeBytes)
    }
}
