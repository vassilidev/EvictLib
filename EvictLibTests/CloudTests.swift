import Foundation
import Photos
import Testing
@testable import EvictLib

struct CloudTests {
    @Test func finishesOnceWithTheFirstResult() async throws {
        let value: Int = try await Cloud.request { _, finish in
            finish(.success(1))
            finish(.success(2))
            return {}
        }
        #expect(value == 1)
    }

    @Test func silentDownloadFailsAsOffline() async {
        let cancelled = Unchecked(false)
        await #expect(throws: Transformer.Failure.self) {
            let _: Int = try await Cloud.request(stall: 0.3) { _, _ in { cancelled.value = true } }
        }
        #expect(cancelled.value)
    }

    @Test func stopEndsADownload() async {
        let cancelled = Unchecked(false)
        let task = Task { () throws -> Int in try await Cloud.request { _, _ in { cancelled.value = true } } }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(cancelled.value)
    }

    @Test func recognizesNetworkErrors() {
        #expect(Cloud.needsNetwork(PHPhotosError(.networkAccessRequired)))
        #expect(Cloud.needsNetwork(URLError(.notConnectedToInternet)))
        #expect(Cloud.needsNetwork(NSError(domain: "x", code: 1, userInfo: [NSUnderlyingErrorKey: URLError(.timedOut)])))
        #expect(!Cloud.needsNetwork(PHPhotosError(.notEnoughSpace)))
        #expect(!Cloud.needsNetwork(Transformer.Failure.noGain))
    }

    @MainActor @Test func exportNeverReusesAName() throws {
        let folder = URL.temporaryDirectory.appending(path: "Export \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var seen = Set<String>()
        for _ in 0..<4 {
            let url = Library.free("My photo.jpg", "ABCDEFGH-1", in: folder)
            try Data([1]).write(to: url)
            seen.insert(url.lastPathComponent)
        }
        #expect(seen.count == 4)
    }
}
