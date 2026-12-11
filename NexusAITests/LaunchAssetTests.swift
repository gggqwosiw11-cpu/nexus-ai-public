import CryptoKit
import ImageIO
import XCTest
import UIKit
@testable import NexusAI

final class LaunchAssetTests: XCTestCase {
    @MainActor
    func testSystemLaunchUsesBundledPosterAndBackground() throws {
        let launch = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any])
        let image = try XCTUnwrap(launch["UIImageName"] as? String)
        let color = try XCTUnwrap(launch["UIColorName"] as? String)
        XCTAssertNotNil(UIImage(named: image))
        XCTAssertNotNil(UIColor(named: color))
    }

    @MainActor
    func testBackgroundStoreOpenLoadsAnExistingWorkspace() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let repository = try WorkspaceRepository(directory: directory)
            try repository.save(Conversation(title: "Persisted", provider: .openAI, model: "fixture"))
        }
        let reopened = try await WorkspaceRepository.open(directory: directory, inMemory: false)
        XCTAssertEqual(try reopened.conversations().map(\.title), ["Persisted"])
    }
    func testMinimumLaunchExposureCountsOnlyActivePlaybackTime() {
        var exposure = LaunchExposure()
        XCTAssertFalse(exposure.hasShownMinimum(elapsed: exposure.elapsed(at: 20), animated: true))

        exposure.setActive(true, at: 20)
        exposure.setActive(false, at: 20.5)
        XCTAssertEqual(exposure.elapsed(at: 30), 0.5)
        XCTAssertFalse(exposure.hasShownMinimum(elapsed: exposure.elapsed(at: 30), animated: true))

        exposure.setActive(true, at: 30)
        XCTAssertTrue(exposure.hasShownMinimum(elapsed: exposure.elapsed(at: 30.5), animated: true))
        XCTAssertTrue(exposure.hasShownMinimum(elapsed: 0.25, animated: false))
    }

    func testBundledLaunchGIFMatchesSuppliedAnimation() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Refined", withExtension: "gif"))
        let digest = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, "f6a2f7839b1de2c8ad0d946127e7f42d366d5480d2401f9f65ba7ebd2062e6dd")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 34)
        let poster = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 24, nil))
        XCTAssertEqual(poster.width, 390)
        XCTAssertEqual(poster.height, 640)
    }
}
