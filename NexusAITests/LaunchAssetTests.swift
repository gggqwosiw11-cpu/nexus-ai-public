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
    @MainActor
    func testStartupRecoversInterruptedGenerationAndDefersOrphanCleanup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let conversation = Conversation(title: "Interrupted", provider: .openAI, model: "fixture")
        let orphan = directory.appendingPathComponent("Attachments/\(UUID().uuidString).jpg")
        do {
            let repository = try WorkspaceRepository(directory: directory)
            var reply = Message(role: .assistant, text: "Partial response")
            reply.status = .generating
            try repository.saveTurn(conversation, user: Message(role: .user, text: "Prompt"),
                                    assistant: reply, images: [])
            try Data([0]).write(to: orphan)
        }
        let repository = try await WorkspaceRepository.open(directory: directory, inMemory: false)
        XCTAssertEqual(try repository.messages(in: conversation.id).first { $0.role == .assistant }?.status, .interrupted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))
        try await repository.cleanStartupOrphans()
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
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
