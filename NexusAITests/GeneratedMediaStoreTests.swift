import XCTest
import UIKit
@testable import NexusAI

final class GeneratedMediaStoreTests: XCTestCase {
    @MainActor
    func testMediaOnlySendKeepsFilesButNeverReplaysOutputAsInputImages() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try WorkspaceRepository(directory: directory)
        let provider = OutputFixture()
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 9, height: 6)).image { _ in }.pngData())
        let csv = Data("a,b\n1,2".utf8)
        provider.output = [
            try GeneratedMedia(name: "chart.png", mimeType: "image/png", data: png),
            try GeneratedMedia(name: "table.csv", mimeType: "text/csv", data: csv)
        ]
        let workspace = try WorkspaceModel(repository: repository, credentials: OutputCredentials(), providers: [provider])
        await workspace.connect(.openAI)
        XCTAssertTrue(workspace.canGenerateFiles)
        workspace.agentEnabled = true
        workspace.generateFiles = true
        workspace.draft = "Summarize"
        workspace.addTextFile(ComposerTextFile(name: "input.txt", text: "Source text", bytes: 11))
        workspace.send()
        XCTAssertEqual(workspace.messages.last?.metadata["creatingMedia"], "true")
        try await waitForReply(workspace)
        let chat = try XCTUnwrap(workspace.activeConversation)
        let stored = try repository.messages(in: chat.id)
        XCTAssertEqual(stored.first?.displayText, "Summarize")
        XCTAssertEqual(stored.first?.sentFiles?.first?.name, "input.txt")
        XCTAssertEqual(stored.first?.sentFiles?.first?.bytes, 11)
        let reply = try XCTUnwrap(stored.last)
        XCTAssertEqual(reply.status, .complete)
        XCTAssertTrue(reply.text.isEmpty)
        XCTAssertEqual(reply.attachments.map(\.isImage), [true, false])
        XCTAssertEqual(try repository.conversations(matching: "table.csv").first?.id, chat.id)
        XCTAssertEqual(try reply.attachments.map { try Data(contentsOf: repository.url(for: $0)) }, [png, csv])
        XCTAssertFalse(workspace.generateFiles)
        provider.output = []
        workspace.draft = "Next"
        workspace.send()
        try await waitForReply(workspace)
        XCTAssertEqual(provider.requests.map(\.generateFiles), [true, false])
        let followUp = try XCTUnwrap(provider.requests.last)
        XCTAssertTrue(followUp.turns.flatMap(\.images).isEmpty)
        XCTAssertEqual(followUp.turns.first?.text, "Summarize\n\n[File: input.txt]\nSource text")
        let restored = try WorkspaceRepository(directory: directory)
        XCTAssertEqual(try restored.messages(in: chat.id).first(where: { $0.id == reply.id }), reply)
        try restored.importArchive(restored.export())
        let copy = try XCTUnwrap(restored.conversations().first { $0.id != chat.id })
        XCTAssertEqual(try restored.messages(in: copy.id).first?.displayText, "Summarize")
        let files = try restored.messages(in: copy.id).flatMap(\.attachments)
        XCTAssertEqual(try files.map { try Data(contentsOf: restored.url(for: $0)) }, [png, csv])
        XCTAssertTrue(Set(files.map(\.id)).isDisjoint(with: reply.attachments.map(\.id)))
        let originalExport = MediaExportCache.directory.appendingPathComponent(try XCTUnwrap(reply.attachments.first).id.uuidString)
        let copyExport = MediaExportCache.directory.appendingPathComponent(try XCTUnwrap(files.first).id.uuidString)
        defer {
            try? FileManager.default.removeItem(at: originalExport)
            try? FileManager.default.removeItem(at: copyExport)
        }
        try FileManager.default.createDirectory(at: originalExport, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: copyExport, withIntermediateDirectories: true)
        try restored.deleteConversation(copy.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copyExport.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalExport.path))
        for file in files { XCTAssertFalse(FileManager.default.fileExists(atPath: restored.url(for: file).path)) }
        for file in reply.attachments { XCTAssertTrue(FileManager.default.fileExists(atPath: restored.url(for: file).path)) }
        try restored.clearHistory()
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalExport.path))
    }

    @MainActor
    func testInvalidSentFileMetadataCannotHideImportedText() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try WorkspaceRepository(directory: directory, inMemory: true)
        let chat = Conversation(title: "Import", provider: .openAI, model: "test")
        let file = SentFile(id: UUID(), name: "input.txt", bytes: 42)
        let original = "Summarize\n\nDifferent payload"
        let message = Message(role: .user, text: original, sentFiles: [file], displayPrompt: "Summarize")
        let archive = WorkspaceArchive(projects: [], threads: [.init(conversation: chat, messages: [message])], images: [:])
        try repository.importArchive(JSONEncoder().encode(archive))
        let restored = try XCTUnwrap(repository.conversations().first)
        let imported = try XCTUnwrap(repository.messages(in: restored.id).first)
        XCTAssertEqual(imported.displayText, original)
        XCTAssertNil(imported.sentFiles)
    }

    func testMediaCacheExpiresOnlyOldUUIDFolders() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = FileManager.default
        defer { try? manager.removeItem(at: directory) }
        let recent = directory.appendingPathComponent(UUID().uuidString)
        let old = directory.appendingPathComponent(UUID().uuidString)
        let unrelated = directory.appendingPathComponent("unrelated")
        for folder in [recent, old, unrelated] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        for folder in [old, unrelated] {
            try manager.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -72 * 60 * 60)], ofItemAtPath: folder.path)
        }
        MediaExportCache.purgeExpired(in: directory)
        XCTAssertFalse(manager.fileExists(atPath: old.path))
        XCTAssertTrue(manager.fileExists(atPath: recent.path))
        XCTAssertTrue(manager.fileExists(atPath: unrelated.path))
    }

    @MainActor
    func testGeneratedOutputLimitsAndLegacyAttachmentDecoding() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try WorkspaceRepository(directory: directory, inMemory: true)
        let provider = OutputFixture()
        let document = try GeneratedMedia(name: "sample.txt", mimeType: "text/plain", data: Data("sample".utf8))
        provider.output = Array(repeating: document, count: GeneratedMedia.maximumCount + 1)
        let workspace = try WorkspaceModel(repository: repository, credentials: OutputCredentials(), providers: [provider])
        await workspace.connect(.openAI)
        workspace.generateFiles = true
        workspace.selectModel(provider: .gemini, id: "auto", route: .vps)
        XCTAssertFalse(workspace.canGenerateFiles)
        XCTAssertFalse(workspace.generateFiles)
        workspace.selectModel(provider: .openAI, id: "output-test")
        workspace.draft = "Generate"
        workspace.send()
        try await waitForReply(workspace)
        let reply = try XCTUnwrap(workspace.messages.last)
        XCTAssertEqual(reply.status, .failed)
        XCTAssertTrue(reply.attachments.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Attachments").path), [])
        let legacy = Data(#"{"id":"1CBC69CB-ADF9-4709-97A6-1024FC06DE12","name":"camera.png","bytes":3}"#.utf8)
        let oldPhoto = try JSONDecoder().decode(Attachment.self, from: legacy)
        XCTAssertEqual(oldPhoto.filename, oldPhoto.id.uuidString + ".jpg")
        XCTAssertTrue(oldPhoto.isImage)
        var valid = ReplyMedia()
        valid.append(document)
        do {
            _ = try await repository.saveReply(Message(role: .assistant, text: ""), in: UUID(), media: valid)
            XCTFail("No files should be committed for a missing conversation")
        } catch WorkspaceError.missingRecord {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Attachments").path), [])
    }

    @MainActor
    func testImageGenerationRequiresExplicitSelectionAndSkipsPlanner() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try WorkspaceRepository(directory: directory, inMemory: true)
        let provider = OutputFixture()
        let workspace = try WorkspaceModel(repository: repository, credentials: OutputCredentials(), providers: [provider])
        await workspace.connect(.openAI)
        XCTAssertEqual(workspace.model?.id, "output-test")
        workspace.selectModel(provider: .openAI, id: "gpt-image-1")
        workspace.agentEnabled = true
        let sample = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
        workspace.addImage(try ImagePreparation.prepare(sample, name: "Sample"))
        XCTAssertFalse(workspace.canGenerateFiles)
        XCTAssertFalse(workspace.canSend)
        workspace.send()
        XCTAssertEqual(workspace.images.count, 1)
        workspace.draft = "Edit photo"
        XCTAssertTrue(workspace.canSend)
        workspace.send()
        try await waitForReply(workspace)
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertEqual(provider.requests.first?.model.id, "gpt-image-1")
    }

    @MainActor
    private func waitForReply(_ workspace: WorkspaceModel) async throws {
        for _ in 0..<500 where workspace.activeGeneration != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(workspace.activeGeneration)
    }
}

private struct OutputCredentials: CredentialStore {
    func key(for provider: ProviderID) throws -> String? { "unit-test" }
    func set(_ key: String, for provider: ProviderID) throws {}
    func remove(_ provider: ProviderID) throws {}
}

@MainActor
private final class OutputFixture: AIProvider {
    let id = ProviderID.openAI
    var requests: [ChatRequest] = []
    var output: [GeneratedMedia] = []
    func availableModels(_ key: String) async throws -> [AIModel] {
        [.init(provider: id, id: "gpt-image-1", name: "Image", summary: "", vision: true),
         .init(provider: id, id: "output-test", name: "Test", summary: "", vision: true, tools: true)]
    }
    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        requests.append(request)
        if output.isEmpty { emit(.text("Done")) }
        for item in output { emit(.media(item)) }
        emit(.completed)
    }
    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        try await sendMessage(request, key: key, emit: emit)
    }
}
