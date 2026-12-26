import CryptoKit
import Foundation

struct GlinkChallenge: Decodable, Sendable {
    let challengeId: String
    let nonce: String
    let difficultyBits: Int
    let algorithm: String
    let inputFormat: String
    let expiresAt: Date

    func solve() async throws -> String {
        guard algorithm == "sha256-leading-zero-bits", inputFormat == "<nonce>:<solution>",
              (1...18).contains(difficultyBits), !nonce.isEmpty else {
            throw GlinkAPIError(status: 400, code: "INVALID_POW", message: "Unsupported challenge.")
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        let worker = Task.detached(priority: .utility) {
            var counter = 0
            while true {
                if counter.isMultiple(of: 512) {
                    try Task.checkCancellation()
                    guard ContinuousClock.now < deadline else {
                        throw GlinkAPIError(status: 400, code: "INVALID_POW", message: "Challenge expired. Try again.")
                    }
                }
                let digest = SHA256.hash(data: Data("\(nonce):\(counter)".utf8))
                var zeros = 0
                for byte in digest {
                    zeros += byte.leadingZeroBitCount
                    if byte != 0 { break }
                }
                if zeros >= difficultyBits { return String(counter) }
                counter += 1
            }
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
