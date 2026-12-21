import XCTest
import UIKit
import UniformTypeIdentifiers
@testable import NexusAI

final class WorkspaceTests: XCTestCase {
    @MainActor
    func testNativePickerDelegateDeliversBatchOnlyOnceAndHandlesCancel() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.plainText], asCopy: true)
        let fixture = URL(fileURLWithPath: "/tmp/fixture.txt")
        let second = URL(fileURLWithPath: "/tmp/second.pdf")
        var selected: [[URL]] = []
        let handler = ComposerFilePicker.Coordinator { selected.append($0) }
        handler.documentPicker(picker, didPickDocumentsAt: [fixture, second])
        handler.documentPickerWasCancelled(picker)
        XCTAssertEqual(selected.count, 1)
        XCTAssertEqual(selected.first, [fixture, second])

        let cancel = ComposerFilePicker.Coordinator { selected.append($0) }
        cancel.documentPickerWasCancelled(picker)
        XCTAssertEqual(selected.count, 2)
        XCTAssertEqual(selected.last, [])
    }

    @MainActor
    func testCopiedFileImportPreservesDocumentBytesAndImageHandling() throws {
        let folder = freshDirectory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes = Data("a,b\n1,2".utf8)
        let url = folder.appendingPathComponent("fixture.csv")
        try bytes.write(to: url)
        guard case .document(let doc) = try MessageFilePreparation.prepare(url, sendOriginal: true, viaVPS: true) else {
            return XCTFail("Expected original file for ChatGPT via VPS")
        }
        XCTAssertEqual(doc.data, bytes)
        XCTAssertEqual(doc.name, "fixture.csv")
        guard case .text(let copy) = try MessageFilePreparation.prepare(url, sendOriginal: false) else {
            return XCTFail("Expected extracted text for other providers")
        }
        XCTAssertEqual(copy.text, "a,b\n1,2")
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }.pngData())
        let photo = folder.appendingPathComponent("fixture.png")
        try png.write(to: photo)
        guard case .image(let prepared) = try MessageFilePreparation.prepare(photo, sendOriginal: true) else {
            return XCTFail("Expected the existing image attachment path")
        }
        XCTAssertEqual(Array(prepared.data.prefix(3)), [0xFF, 0xD8, 0xFF])
    }

    @MainActor
    func testStagedTextFileCanBeRemovedAndReachesProviderOnlyOnSend() async throws {
        let folder = freshDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let provider = AgentFixture()
        let repo = try WorkspaceRepository(directory: folder, inMemory: true)
        let model = try WorkspaceModel(repository: repo, credentials: FixtureCredentials(), providers: [provider])
        await model.connect(.openAI)
        let removed = ComposerTextFile(name: "removed.txt", text: "Not sent")
        model.addTextFile(removed)
        model.removeTextFile(removed.id)
        XCTAssertFalse(model.canSend)
        model.addTextFile(ComposerTextFile(name: "checked.csv", text: "a,b"))
        XCTAssertTrue(model.canSend)
        XCTAssertTrue(model.draft.isEmpty)
        model.send()
        for _ in 0..<100 where model.activeGeneration != nil { await Task.yield() }
        XCTAssertTrue(model.textFiles.isEmpty)
        XCTAssertEqual(provider.requests.first?.turns.last?.text, "[File: checked.csv]\na,b")
    }



    @MainActor
    func testDraftAndStagedImageSurviveRepositoryReopen() throws {
        let path = freshDirectory()
        defer { try? FileManager.default.removeItem(at: path) }
        let image = StagedImage(attachment: Attachment(name: "fixture.png", bytes: 3), data: Data([1, 2, 3]))
        let id = UUID()
        try WorkspaceRepository(directory: path).saveDraft("unfinished", images: [image], for: id)
        let restored = try WorkspaceRepository(directory: path).draft(for: id)
        XCTAssertEqual(restored.0, "unfinished")
        XCTAssertEqual(restored.1.first?.attachment, image.attachment)
        XCTAssertEqual(restored.1.first?.data, image.data)
    }

    func testMessageFilePreparationReadsUTF8AndRejectsBinary() throws {
        XCTAssertEqual(try MessageFilePreparation.text(Data("let answer = 42".utf8), filename: "answer.swift"), "let answer = 42")
        XCTAssertThrowsError(try MessageFilePreparation.text(Data([0xFF, 0xFE]), filename: "unknown.txt"))
        XCTAssertEqual(MessageFilePreparation.contentTypes(sendOriginal: false), [.item])
        let rtf = Data("{\\rtf1 Hello \\b world\\b0}".utf8)
        XCTAssertTrue(try MessageFilePreparation.text(rtf, filename: "notes.rtf").contains("Hello world"))
    }

    @MainActor
    func testAutoSendPhotoRetriesSavedTurnAndKeepsConversationPresets() async throws {
        let path = freshDirectory()
        defer { try? FileManager.default.removeItem(at: path) }
        let repository = try WorkspaceRepository(directory: path, inMemory: true)
        let adapter = PhotoRetryProvider()
        let model = try WorkspaceModel(repository: repository, credentials: FixtureCredentials(), providers: [adapter])
        await model.connect(.openAI)
        XCTAssertEqual(model.model?.vision, false)
        let preset = SystemPromptPreset(name: "Fixture", prompt: "Describe the photo.")
        model.saveSystemPromptPresets([preset])
        model.setSystemPromptPreset(preset.id)
        model.setAutoSendPhotos(true)
        var settings = model.preferences
        settings.autoScrollReply = true
        settings.autoScrollSpeed = 42
        settings.autoScrollPasses = 4
        model.updatePreferences(settings)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
        let photo = try ImagePreparation.prepare(image, name: "Camera")
        let session = model.draftSessionID
        model.acceptCameraPhoto(photo, session: session, autoSend: true)
        model.acceptCameraPhoto(photo, session: session, autoSend: true)
        for _ in 0..<100 where model.activeGeneration != nil { await Task.yield() }
        let conversation = try XCTUnwrap(model.activeConversation)
        let responseID = try XCTUnwrap(model.retryablePhotoReply)
        XCTAssertEqual(model.messages.first?.attachments, [photo.attachment])
        XCTAssertEqual(model.messages.last?.text, "Partial")
        XCTAssertEqual(model.messages.last?.generationError, ProviderError.incompatibleImages.errorDescription)
        let failed = try repository.messages(in: conversation.id)
        XCTAssertEqual(failed.last?.generationError, ProviderError.incompatibleImages.errorDescription)
        XCTAssertEqual(try Data(contentsOf: repository.url(for: photo.attachment)), photo.data)
        model.selectModel(provider: .openAI, id: "vision-fixture")
        XCTAssertEqual(model.retryablePhotoReply, responseID)
        model.send(retryingPhotoReply: responseID)
        for _ in 0..<100 where model.activeGeneration != nil { await Task.yield() }
        let saved = try repository.messages(in: conversation.id)
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(saved.last?.text, "Success")
        XCTAssertEqual(saved.last?.id, responseID)
        XCTAssertEqual(saved.first?.model, "unknown-fixture")
        XCTAssertEqual(saved.last?.model, "vision-fixture")
        XCTAssertNil(saved.last?.generationError)
        XCTAssertEqual(adapter.requests.map(\.instructions), [preset.prompt, preset.prompt])
        XCTAssertEqual(adapter.requests.map(\.model.id), ["unknown-fixture", "vision-fixture"])
        XCTAssertEqual(adapter.requests.compactMap { $0.turns.last?.images }, [[photo.data], [photo.data]])
        XCTAssertTrue(model.images.isEmpty)
        model.draft = "A text follow-up"
        model.selectModel(provider: .openAI, id: "unknown-fixture")
        model.send()
        for _ in 0..<100 where model.activeGeneration != nil { await Task.yield() }
        XCTAssertEqual(adapter.requests.last?.turns.first?.images, [photo.data])
        XCTAssertEqual(adapter.requests.last?.turns.last?.images, [])
        model.newConversation()
        XCTAssertNil(model.conversationSettings.systemPromptPresetID)
        model.acceptCameraPhoto(photo, session: session, autoSend: true)
        XCTAssertTrue(model.images.isEmpty)
        model.acceptCameraPhoto(photo, session: model.draftSessionID, autoSend: false)
        XCTAssertEqual(model.images.map(\.id), [photo.id])
        XCTAssertEqual(adapter.requests.count, 3)
        model.open(try XCTUnwrap(model.conversations.first { $0.id == conversation.id }))
        let restored = try WorkspaceModel(repository: repository, credentials: FixtureCredentials(), providers: [adapter])
        XCTAssertEqual(restored.conversationSettings.systemPromptPresetID, preset.id)
        XCTAssertEqual(restored.preferences.customSystemPrompts, [preset])
        XCTAssertEqual(restored.preferences.autoSendPhotos, true)
        XCTAssertEqual(restored.preferences.autoScrollReply, true)
        XCTAssertEqual(restored.preferences.effectiveScrollSpeed, 42)
        XCTAssertEqual(restored.preferences.effectiveScrollPasses, 4)
    }

    func testCameraZoomSliderMapsAndClampsEachHardwareRange() {
        let ultraWide = CameraZoomRange(minimum: 1, maximum: 16, wideFactor: 2)
        XCTAssertEqual(ultraWide.initialFactor / ultraWide.wideFactor, 0.5)
        XCTAssertTrue(ultraWide.canAdjust)
        XCTAssertEqual(ultraWide.factor(at: 0) / ultraWide.wideFactor, 0.5)
        XCTAssertEqual(ultraWide.factor(at: 0.5), 4, accuracy: 0.001)
        XCTAssertEqual(ultraWide.position(for: 4), 0.5, accuracy: 0.001)
        XCTAssertEqual(ultraWide.clamp(0.7), 1)
        XCTAssertEqual(ultraWide.factor(at: 2), 16)
        XCTAssertEqual(ultraWide.position(for: 90), 1)
        let front = CameraZoomRange(minimum: 1, maximum: 4, wideFactor: 1)
        XCTAssertEqual(front.initialFactor, 1)
        XCTAssertEqual(front.factor(at: 0.5), 2, accuracy: 0.001)
        XCTAssertFalse(CameraZoomRange(minimum: 1, maximum: 1, wideFactor: 1).canAdjust)
    }

    @MainActor
    func testCanStageAndSendAnImageWithoutVisionMetadata() async throws {
        let path = freshDirectory()
        defer { try? FileManager.default.removeItem(at: path) }
        let repository = try WorkspaceRepository(directory: path, inMemory: true)
        let model = try WorkspaceModel(
            repository: repository, credentials: FixtureCredentials(), providers: [PausingProvider()]
        )
        let sample = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
        let photo = try ImagePreparation.prepare(sample, name: "Sample")
        model.addImage(photo)
        XCTAssertEqual(model.images.map(\.attachment), [photo.attachment])
        XCTAssertFalse(model.canSend)

        await model.connect(.openAI)
        model.selectModel(provider: .openAI, id: "fixture")
        XCTAssertEqual(model.model?.vision, false)
        model.draft = "Hello"
        XCTAssertEqual(model.images.map(\.attachment), [photo.attachment])
        XCTAssertTrue(model.canSend)
        model.removeImage(photo.id)
        XCTAssertTrue(model.canSend)
        model.addImage(photo)
        XCTAssertEqual(model.images.map(\.attachment), [photo.attachment])
        XCTAssertTrue(model.canSend)
    }

    @MainActor
    func testSelectedImageFileIsBoundedAndUsesImagePreparation() async throws {
        let directory = freshDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("sample.png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
        try XCTUnwrap(image.pngData()).write(to: url)
        let data = try ImagePreparation.readSelectedFile(url)
        XCTAssertEqual(try ImagePreparation.prepare(data, name: url.lastPathComponent).attachment.name, "sample.png")
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(ImagePreparation.maximumInput + 1))
        try file.close()
        XCTAssertThrowsError(try ImagePreparation.readSelectedFile(url))
    }

    @MainActor
    func testVPSInstructionsAndModelSurviveReopen() throws {
        let path = freshDirectory()
        defer { try? FileManager.default.removeItem(at: path) }
        let repo = try WorkspaceRepository(directory: path)
        let chat = Conversation(title: "Test", provider: .gemini, model: "auto", hybridRoute: .vps)
        try repo.save(chat)
        let model = try WorkspaceModel(repository: repo, credentials: FixtureCredentials(), providers: [])
        model.open(chat)
        XCTAssertEqual(model.vpsInstructions(for: chat), "")
        model.selectModel(provider: .gemini, id: "Fast", route: .vps)
        var settings = model.conversationSettings
        let preset = try XCTUnwrap(model.systemPromptPresets.first)
        settings.systemPromptPresetID = preset.id
        settings.instructions = "Keep it short."
        model.updateConversationSettings(settings)
        let saved = try XCTUnwrap(repo.conversations().first)
        XCTAssertEqual(saved.model, "Fast")
        XCTAssertEqual(model.model?.id, "Fast")
        XCTAssertEqual(model.vpsInstructions(for: saved), preset.prompt + "\n\nKeep it short.")
    }

    @MainActor
    func testEveryInterfaceScalePersistsWithoutResettingDraftRoute() async throws {
        let path = freshDirectory()
        defer { try? FileManager.default.removeItem(at: path) }
        let repository = try WorkspaceRepository(directory: path)
        let model = try WorkspaceModel(repository: repository, credentials: FixtureCredentials(), providers: [])
        XCTAssertEqual(model.preferences.effectiveInterfaceScale, 100)
        model.selectModel(provider: .gemini, id: "auto", route: .vps)
        model.draft = "Keep this draft"
        for value in stride(from: 50, through: 120, by: 5) {
            model.setInterfaceScale(value)
            XCTAssertEqual(model.preferences.effectiveInterfaceScale, value)
            XCTAssertEqual(try repository.preferences().effectiveInterfaceScale, value)
            XCTAssertEqual(model.draftHybridRoute, .vps)
            XCTAssertEqual(model.draft, "Keep this draft")
        }
        XCTAssertEqual(try WorkspaceRepository(directory: path).preferences().effectiveInterfaceScale, 120)
        XCTAssertEqual(InterfaceScale.normalized(113), 115)
        XCTAssertEqual(InterfaceScale.normalized(Int.max), 120)
        XCTAssertEqual(InterfaceScale.normalized(Int.min), 50)
        model.setInterfaceScale(50)
        XCTAssertEqual(try WorkspaceRepository(directory: path).preferences().effectiveInterfaceScale, 50)
    }

    func testCompactInterfaceScalePreservesTouchAndReadableText() {
        for percent in [50, 70, 80, 100, 120] {
            let style = WorkspaceStyle(dark: true, scale: CGFloat(percent) / 100)
            XCTAssertGreaterThanOrEqual(style.control, 44)
            XCTAssertLessThanOrEqual(style.controlDiameter, style.control)
            XCTAssertGreaterThanOrEqual(style.textSize(17, minimum: 14), 14)
            XCTAssertEqual(style.metric(20), CGFloat(percent) / 5, accuracy: 0.001)
        }
    }

    @MainActor
    func testSQLiteRestoresPartialOutputAndSearchAfterRestart() async throws {
        let path = freshDirectory()
        defer { try? FileManager.default.removeItem(at: path) }
        let conversation = Conversation(title: "Résumé", provider: .openAI, model: "test")
        let initial = try WorkspaceRepository(directory: path)
        let user = Message(role: .user, text: "Look for the Needle")
        let partial = Message(role: .assistant, text: "Saved partial", status: .generating)
        try initial.saveTurn(conversation, user: user, assistant: partial, images: [])
        let reopened = try WorkspaceRepository(directory: path)
        XCTAssertEqual(try reopened.conversations(matching: "resume").first?.id, conversation.id)
        XCTAssertEqual(try reopened.conversations(matching: "needle").first?.id, conversation.id)
        let restored = try XCTUnwrap(reopened.messages(in: conversation.id).first(where: { $0.id == partial.id }))
        XCTAssertEqual(restored.text, "Saved partial")
        XCTAssertEqual(restored.status, .interrupted)
    }

    @MainActor
    func testArchiveRoundTripRetainsAttachmentsAndProjectWithoutOverwriting() async throws {
        let sourcePath = freshDirectory()
        let targetPath = freshDirectory()
        defer {
            try? FileManager.default.removeItem(at: sourcePath)
            try? FileManager.default.removeItem(at: targetPath)
        }
        let source = try WorkspaceRepository(directory: sourcePath)
        let project = Project(name: "Demo", instructions: "Summarize")
        try source.save(project)
        let conversation = Conversation(title: "Photo", provider: .gemini, model: "gemini-test", projectID: project.id)
        let sample = UIGraphicsImageRenderer(size: CGSize(width: 50, height: 50)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        }
        let photo = try ImagePreparation.prepare(sample, name: "Sample")
        let user = Message(role: .user, text: "Image fixture", attachments: [photo.attachment])
        let assistant = Message(role: .assistant, text: "Response")
        try source.saveTurn(conversation, user: user, assistant: assistant, images: [photo])
        let target = try WorkspaceRepository(directory: targetPath)
        let archive = try source.export()
        try target.importArchive(archive)
        try target.importArchive(archive)
        let restored = try target.conversations()
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(Set(restored.map(\.id)).count, 2)
        XCTAssertFalse(restored.map(\.id).contains(conversation.id))
        let thread = try XCTUnwrap(restored.first)
        let attachment = try XCTUnwrap(target.messages(in: thread.id).flatMap(\.attachments).first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.url(for: attachment).path))
        let restoredProject = try XCTUnwrap(thread.projectID)
        try target.deleteProject(restoredProject)
        XCTAssertNil(try target.conversations().first(where: { $0.id == thread.id })?.projectID)
        try target.deleteConversation(thread.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.url(for: attachment).path))
    }

    @MainActor
    func testInvalidArchiveDoesNotMutateHistory() async throws {
        let path = freshDirectory()
        defer { try? FileManager.default.removeItem(at: path) }
        let repository = try WorkspaceRepository(directory: path, inMemory: true)
        XCTAssertThrowsError(try repository.importArchive(Data("{}".utf8)))
        XCTAssertEqual(try repository.conversations(), [])
    }

    @MainActor
    func testStopKeepsPartialResponseInConversation() async throws {
        let path = freshDirectory()
        defer { try? FileManager.default.removeItem(at: path) }
        let repository = try WorkspaceRepository(directory: path, inMemory: true)
        let adapter = PausingProvider()
        let model = try WorkspaceModel(
            repository: repository, credentials: FixtureCredentials(), providers: [adapter]
        )
        await model.connect(.openAI)
        model.draft = "Hello"
        XCTAssertTrue(model.canSend)
        model.send()
        for _ in 0..<100 {
            if !model.response.visibleText.isEmpty { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.response.visibleText, "Partial reply")
        model.stop()
        for _ in 0..<100 {
            if model.activeGeneration == nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let id = try XCTUnwrap(model.activeConversation?.id)
        let messages = try repository.messages(in: id)
        XCTAssertEqual(messages.map(\.text), ["Hello", "Partial reply"])
        XCTAssertEqual(messages.last?.status, .stopped)
    }

    @MainActor
    func testAgentRunSurvivesReopen() async throws {
        let path = freshDirectory()
        defer { try? FileManager.default.removeItem(at: path) }
        let repository = try WorkspaceRepository(directory: path)
        let provider = AgentFixture()
        let model = try WorkspaceModel(repository: repository, credentials: FixtureCredentials(), providers: [provider])
        await model.connect(.openAI)
        model.draft = "Make a document"
        model.agentEnabled = true
        model.send()
        for _ in 0..<100 where model.activeGeneration != nil { await Task.yield() }
        XCTAssertEqual(provider.requests.count, 2)
        XCTAssertEqual(provider.requests.last?.turns.map(\.role), [.user, .assistant, .user])
        XCTAssertFalse(model.agentEnabled)
        XCTAssertNil(model.agentStep)
        let chat = try XCTUnwrap(model.activeConversation)
        let reply = try XCTUnwrap(model.messages.last)
        let reopened = try WorkspaceRepository(directory: path)
        let saved = try XCTUnwrap(reopened.messages(in: chat.id).last)
        XCTAssertEqual(saved.text, reply.text)
    }

    @MainActor
    func testSendingInChatDoesNotClearUnrelatedDraft() async throws {
        let path = freshDirectory()
        defer { try? FileManager.default.removeItem(at: path) }
        let repo = try WorkspaceRepository(directory: path)
        let model = try WorkspaceModel(repository: repo, credentials: FixtureCredentials(), providers: [AgentFixture()])
        await model.connect(.openAI)
        let chat = Conversation(title: "Existing", provider: .openAI, model: "fixture")
        try repo.save(chat)
        model.draft = "Keep this"
        model.open(chat)
        model.draft = "Send this"
        model.send()
        for _ in 0..<100 where model.activeGeneration != nil { await Task.yield() }
        model.newConversation()
        XCTAssertEqual(model.draft, "Keep this")
        model.open(chat)
        XCTAssertEqual(model.draft, "")
        model.clearHistory()
        XCTAssertEqual(try repo.draft(for: nil).0, "")
    }

    private func freshDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("NexusTest-" + UUID().uuidString)
    }
}

@MainActor
private final class PhotoRetryProvider: AIProvider {
    let id = ProviderID.openAI
    private(set) var requests: [ChatRequest] = []

    func availableModels(_ key: String) async throws -> [AIModel] {
        [
            AIModel(provider: id, id: "unknown-fixture", name: "Unknown", summary: "", vision: false),
            AIModel(provider: id, id: "vision-fixture", name: "Vision", summary: "", vision: true)
        ]
    }

    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        try await streamMessage(request, key: key, emit: emit)
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        requests.append(request)
        if requests.count == 1 {
            emit(.text("Partial"))
            throw ProviderError.incompatibleImages
        }
        emit(.text("Success"))
        emit(.completed)
    }
}

private struct FixtureCredentials: CredentialStore {
    func key(for provider: ProviderID) throws -> String? { "fixture-key" }
    func set(_ key: String, for provider: ProviderID) throws {}
    func remove(_ provider: ProviderID) throws {}
}

@MainActor
private struct PausingProvider: AIProvider {
    let id = ProviderID.openAI

    func availableModels(_ key: String) async throws -> [AIModel] {
        [AIModel(provider: id, id: "fixture", name: "Fixture", summary: "", vision: false)]
    }

    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        XCTFail("The test expects a streamed request")
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        emit(.text("Partial reply"))
        try await Task.sleep(nanoseconds: 10_000_000_000)
        emit(.completed)
    }
}

@MainActor
private final class AgentFixture: AIProvider {
    let id = ProviderID.openAI
    var requests: [ChatRequest] = []

    func availableModels(_ key: String) async throws -> [AIModel] {
        [.init(provider: id, id: "fixture", name: "Test", summary: "", vision: false)]
    }

    func streamMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        try await sendMessage(request, key: key, emit: emit)
    }

    func sendMessage(_ request: ChatRequest, key: String, emit: (GenerationEvent) -> Void) async throws {
        requests.append(request)
        emit(.text(requests.count == 1 ? "Brief" : "~~~markdown\nOriginal\n~~~"))
        emit(.completed)
    }
}
