import CoreData
import UIKit

enum WorkspaceError: LocalizedError {
    case missingRecord, invalidArchive, fileTooLarge, invalidImage
    var errorDescription: String? {
        switch self {
        case .missingRecord: return "A saved item could not be found."
        case .invalidArchive: return "This file is not a valid Nexus AI backup."
        case .fileTooLarge: return "This file exceeds the supported size."
        case .invalidImage: return "This image could not be prepared."
        }
    }
}

@MainActor
final class WorkspaceRepository {
    static let maximumArchiveSize = 100 * 1024 * 1024
    let directory: URL
    private let context: NSManagedObjectContext
    private let attachmentsDirectory: URL
    private var pendingWrites: Set<URL> = []
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var draftsDirectory: URL { directory.appendingPathComponent("Drafts", isDirectory: true) }

    private struct SavedDraft: Codable {
        var text: String
        var images: [SavedImage]
        struct SavedImage: Codable { var attachment: Attachment; var data: Data }
    }

    convenience init(directory: URL, inMemory: Bool = false) throws {
        try self.init(directory: directory, coordinator: Self.makeCoordinator(directory: directory, inMemory: inMemory))
        try Self.recoverInterruptedMessages(in: context)
        try Self.removeOrphans(in: context, directory: attachmentsDirectory)
    }

    static func open(directory: URL, inMemory: Bool) async throws -> WorkspaceRepository {
        let coordinator = try await Task.detached(priority: .userInitiated) {
            let coordinator = try Self.makeCoordinator(directory: directory, inMemory: inMemory)
            let maintenance = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            maintenance.persistentStoreCoordinator = coordinator
            try maintenance.performAndWait {
                try Self.recoverInterruptedMessages(in: maintenance)
            }
            return coordinator
        }.value
        try Task.checkCancellation()
        return WorkspaceRepository(directory: directory, coordinator: coordinator)
    }

    private init(directory: URL, coordinator: NSPersistentStoreCoordinator) {
        self.directory = directory
        attachmentsDirectory = directory.appendingPathComponent("Attachments", isDirectory: true)
        context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
    }

    private nonisolated static func makeCoordinator(directory: URL, inMemory: Bool) throws -> NSPersistentStoreCoordinator {
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("Attachments", isDirectory: true),
                                                withIntermediateDirectories: true)
        if !inMemory {
            var localDirectory = directory
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try localDirectory.setResourceValues(resources)
        }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: WorkspaceSchema.version1())
        try coordinator.addPersistentStore(
            ofType: inMemory ? NSInMemoryStoreType : NSSQLiteStoreType,
            configurationName: nil,
            at: inMemory ? nil : directory.appendingPathComponent("Workspace.sqlite"),
            options: [
                NSMigratePersistentStoresAutomaticallyOption: true,
                NSInferMappingModelAutomaticallyOption: true,
                NSPersistentStoreFileProtectionKey: FileProtectionType.completeUntilFirstUserAuthentication
            ]
        )
        return coordinator
    }

    func conversations(matching query: String = "") throws -> [Conversation] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Conversation")
        request.sortDescriptors = [NSSortDescriptor(key: "modified", ascending: false)]
        request.fetchBatchSize = 40
        if !query.isEmpty {
            request.predicate = NSPredicate(format: "title CONTAINS[cd] %@ OR ANY messages.text CONTAINS[cd] %@", query, query)
        }
        return try context.fetch(request).map { try read(Conversation.self, from: $0) }
    }

    func messages(in id: UUID) throws -> [Message] {
        // A chat reads every saved payload. Fetch the column in one query instead
        // of faulting managed objects in batches while the drawer is closing.
        let request = NSFetchRequest<NSDictionary>(entityName: "Message")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["payload"]
        request.predicate = NSPredicate(format: "conversation.id == %@", argumentArray: [id as NSUUID])
        request.sortDescriptors = [
            NSSortDescriptor(key: "date", ascending: true),
            NSSortDescriptor(key: "id", ascending: true)
        ]
        return try context.fetch(request).map {
            guard let data = $0["payload"] as? Data else { throw WorkspaceError.missingRecord }
            return try decoder.decode(Message.self, from: data)
        }
    }

    func projects() throws -> [Project] {
        try all("Project").map { try read(Project.self, from: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func save(_ conversation: Conversation) throws {
        try transaction { _ = try writeConversation(conversation) }
    }

    func save(_ project: Project) throws {
        try transaction { _ = try write(project, entity: "Project", id: project.id as NSUUID) }
    }

    func deleteProject(_ id: UUID) throws {
        try transaction {
            guard let project = try find("Project", id as NSUUID) else { return }
            let conversations = (project.value(forKey: "conversations") as? Set<NSManagedObject>) ?? []
            for record in conversations {
                var conversation = try read(Conversation.self, from: record)
                conversation.projectID = nil
                _ = try writeConversation(conversation)
            }
            context.delete(project)
        }
    }

    func deleteConversation(_ id: UUID) throws {
        let deleted = try Self.attachmentIDs(in: context, conversationID: id)
        try transaction {
            if let record = try find("Conversation", id as NSUUID) { context.delete(record) }
        }
        MediaExportCache.removeCopies(for: deleted)
        try? removeOrphans()
        try? FileManager.default.removeItem(at: draftsDirectory.appendingPathComponent(id.uuidString))
    }

    func clearHistory() throws {
        let deleted = try Self.attachmentIDs(in: context)
        try transaction { try all("Conversation").forEach(context.delete) }
        MediaExportCache.removeCopies(for: deleted)
        try? removeOrphans()
        try? FileManager.default.removeItem(at: draftsDirectory)
    }

    func saveDraft(_ text: String, images: [StagedImage], for id: UUID?) throws {
        try FileManager.default.createDirectory(at: draftsDirectory, withIntermediateDirectories: true)
        let value = SavedDraft(text: text, images: images.map { .init(attachment: $0.attachment, data: $0.data) })
        let data = try encoder.encode(value)
        try data.write(to: draftsDirectory.appendingPathComponent(id?.uuidString ?? "new-chat"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var url = draftsDirectory
        var resources = URLResourceValues(); resources.isExcludedFromBackup = true
        try? url.setResourceValues(resources)
    }

    func draft(for id: UUID?) throws -> (String, [StagedImage]) {
        let url = draftsDirectory.appendingPathComponent(id?.uuidString ?? "new-chat")
        guard FileManager.default.fileExists(atPath: url.path) else { return ("", []) }
        let saved = try decoder.decode(SavedDraft.self, from: Data(contentsOf: url))
        return (saved.text, saved.images.map { StagedImage(attachment: $0.attachment, data: $0.data) })
    }

    func removeDraft(for id: UUID?) { try? FileManager.default.removeItem(at: draftsDirectory.appendingPathComponent(id?.uuidString ?? "new-chat")) }

    func saveTurn(_ conversation: Conversation, user: Message, assistant: Message?, images: [StagedImage]) throws {
        var written: [URL] = []
        do {
            for image in images {
                let url = url(for: image.attachment)
                try image.data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                written.append(url)
            }
            try transaction {
                if assistant == nil, let record = try find("Conversation", conversation.id as NSUUID),
                   try read(Conversation.self, from: record).pendingHandoff != nil { throw HandoffError.alreadyPending }
                let record = try writeConversation(conversation)
                try writeMessage(user, conversation: record)
                if let assistant { try writeMessage(assistant, conversation: record) }
            }
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    func saveMessage(_ message: Message, in conversationID: UUID) throws {
        try transaction {
            guard let conversation = try find("Conversation", conversationID as NSUUID) else { throw WorkspaceError.missingRecord }
            try writeMessage(message, conversation: conversation)
        }
    }

    func saveReply(_ message: Message, in conversationID: UUID, media: ReplyMedia) async throws -> Message {
        guard !media.exceedsLimit else { throw WorkspaceError.fileTooLarge }
        guard !media.items.isEmpty else {
            try saveMessage(message, in: conversationID)
            return message
        }
        guard message.role == .assistant, message.status == .complete else { throw WorkspaceError.missingRecord }
        var saved = message
        let files = media.items.map { item -> (url: URL, data: Data) in
            let attachment = Attachment(name: item.name, bytes: item.data.count, mimeType: item.mimeType)
            saved.attachments.append(attachment)
            return (url(for: attachment), item.data)
        }
        // Startup cleanup and deletion of another conversation can run during disk I/O.
        let urls = files.map { $0.url }
        pendingWrites.formUnion(urls)
        defer { pendingWrites.subtract(urls) }
        do {
            try Task.checkCancellation()
            try await Task.detached(priority: .userInitiated) {
                for file in files {
                    try file.data.write(to: file.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            }.value
            try Task.checkCancellation()
            try saveMessage(saved, in: conversationID)
            return saved
        } catch {
            for url in urls { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    func finishHandoff(_ id: UUID, in conversationID: UUID, response: Message?) throws {
        try transaction {
            guard let record = try find("Conversation", conversationID as NSUUID) else { throw WorkspaceError.missingRecord }
            var conversation = try read(Conversation.self, from: record)
            guard conversation.pendingHandoff?.id == id else { throw HandoffError.noLongerPending }
            conversation.pendingHandoff = nil
            conversation.modified = Date()
            _ = try writeConversation(conversation)
            if let response { try writeMessage(response, conversation: record) }
        }
    }

    func url(for attachment: Attachment) -> URL {
        attachmentsDirectory.appendingPathComponent(attachment.filename)
    }

    func preferences() throws -> Preferences {
        try find("Preferences", "app" as NSString).map { try read(Preferences.self, from: $0) } ?? Preferences()
    }

    func save(_ preferences: Preferences) throws {
        try transaction { _ = try write(preferences, entity: "Preferences", id: "app" as NSString) }
    }

    func customProviders() throws -> [CustomProvider] {
        try find("Preferences", "custom-providers" as NSString).map { try read([CustomProvider].self, from: $0) } ?? []
    }

    func saveCustomProviders(_ providers: [CustomProvider]) throws {
        try transaction { _ = try write(providers, entity: "Preferences", id: "custom-providers" as NSString) }
    }

    func settings(for provider: ProviderID) throws -> ProviderSettings {
        try find("ProviderSettings", provider.rawValue as NSString).map { try read(ProviderSettings.self, from: $0) } ?? ProviderSettings()
    }

    func save(_ settings: ProviderSettings, for provider: ProviderID) throws {
        try transaction { _ = try write(settings, entity: "ProviderSettings", id: provider.rawValue as NSString) }
    }

    func export(conversationID: UUID? = nil) throws -> Data {
        let conversations = try conversations().filter { conversationID == nil || $0.id == conversationID }
        let projectIDs = Set(conversations.compactMap(\.projectID))
        let projects = try projects().filter { conversationID == nil || projectIDs.contains($0.id) }
        var images: [UUID: Data] = [:]
        var bytes = 0
        let threads = try conversations.map { conversation in
            let messages = try messages(in: conversation.id)
            for attachment in messages.flatMap(\.attachments) where images[attachment.id] == nil {
                bytes += attachment.bytes
                guard bytes < Self.maximumArchiveSize else { throw WorkspaceError.fileTooLarge }
                images[attachment.id] = try Data(contentsOf: url(for: attachment))
            }
            return WorkspaceArchive.Thread(conversation: conversation, messages: messages)
        }
        let data = try encoder.encode(WorkspaceArchive(projects: projects, threads: threads, images: images))
        guard data.count <= Self.maximumArchiveSize else { throw WorkspaceError.fileTooLarge }
        return data
    }

    func importArchive(_ data: Data) throws {
        guard data.count <= Self.maximumArchiveSize else { throw WorkspaceError.fileTooLarge }
        guard let archive = try? decoder.decode(WorkspaceArchive.self, from: data), archive.version == 1 else {
            throw WorkspaceError.invalidArchive
        }
        var projectIDs: [UUID: UUID] = [:]
        for project in archive.projects {
            guard projectIDs[project.id] == nil else { throw WorkspaceError.invalidArchive }
            projectIDs[project.id] = UUID()
        }
        var imageIDs = Set<UUID>()
        var threads = archive.threads
        var files: [(attachment: Attachment, data: Data)] = []
        for index in threads.indices {
            var conversation = threads[index].conversation
            conversation.id = UUID()
            if conversation.pendingHandoff != nil { conversation.pendingHandoff?.id = UUID() }
            if let oldProject = conversation.projectID {
                guard let newProject = projectIDs[oldProject] else { throw WorkspaceError.invalidArchive }
                conversation.projectID = newProject
            }
            threads[index].conversation = conversation
            for messageIndex in threads[index].messages.indices {
                var message = threads[index].messages[messageIndex]
                message.id = UUID()
                message.validateSentFileSummary(maximumBytes: ImagePreparation.maximumInput)
                if message.status == .generating { message.status = .interrupted }
                let isReply = message.role == .assistant
                var media = ReplyMedia()
                message.attachments = try message.attachments.map { attachment in
                    guard imageIDs.insert(attachment.id).inserted, let image = archive.images[attachment.id],
                          image.count == attachment.bytes else { throw WorkspaceError.invalidArchive }
                    if let mime = attachment.mimeType {
                        // Archives are untrusted: validate original output and always mint a fresh ID.
                        guard isReply, let item = try? GeneratedMedia(name: attachment.name, mimeType: mime, data: image) else {
                            throw WorkspaceError.invalidArchive
                        }
                        media.append(item)
                        guard !media.exceedsLimit else { throw WorkspaceError.fileTooLarge }
                        let restored = Attachment(name: item.name, bytes: item.data.count, mimeType: item.mimeType)
                        files.append((restored, item.data))
                        return restored
                    }
                    let staged = try ImagePreparation.prepare(image, name: attachment.name)
                    files.append((staged.attachment, staged.data))
                    return staged.attachment
                }
                threads[index].messages[messageIndex] = message
            }
        }
        guard imageIDs == Set(archive.images.keys) else { throw WorkspaceError.invalidArchive }
        var written: [URL] = []
        do {
            for file in files {
                let target = url(for: file.attachment)
                try file.data.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                written.append(target)
            }
            try transaction {
                for var project in archive.projects {
                    guard let id = projectIDs[project.id] else { throw WorkspaceError.invalidArchive }
                    project.id = id
                    _ = try write(project, entity: "Project", id: id as NSUUID)
                }
                for thread in threads {
                    let record = try writeConversation(thread.conversation)
                    for message in thread.messages { try writeMessage(message, conversation: record) }
                }
            }
        } catch {
            for target in written { try? FileManager.default.removeItem(at: target) }
            throw error
        }
    }

    private func writeConversation(_ conversation: Conversation) throws -> NSManagedObject {
        let record = try write(conversation, entity: "Conversation", id: conversation.id as NSUUID)
        record.setValue(conversation.title, forKey: "title")
        record.setValue(conversation.modified, forKey: "modified")
        record.setValue(conversation.archived, forKey: "archived")
        let project = try conversation.projectID.flatMap { try find("Project", $0 as NSUUID) }
        if conversation.projectID != nil && project == nil { throw WorkspaceError.missingRecord }
        record.setValue(project, forKey: "project")
        return record
    }

    private func writeMessage(_ message: Message, conversation: NSManagedObject) throws {
        let record = try write(message, entity: "Message", id: message.id as NSUUID)
        record.setValue(message.date, forKey: "date")
        let filenames = (message.sentFiles ?? []).map(\.name) + message.attachments.map(\.name)
        record.setValue(([message.text] + filenames).joined(separator: "\n"), forKey: "text")
        record.setValue(message.status.rawValue, forKey: "status")
        record.setValue(conversation, forKey: "conversation")
        for attachment in message.attachments {
            let image = try write(attachment, entity: "Attachment", id: attachment.id as NSUUID)
            image.setValue(record, forKey: "message")
        }
    }

    private nonisolated static func recoverInterruptedMessages(in context: NSManagedObjectContext) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Message")
        request.predicate = NSPredicate(format: "status == %@", GenerationStatus.generating.rawValue)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        for record in try context.fetch(request) {
            var message = try read(Message.self, from: record, decoder: decoder)
            message.status = .interrupted
            record.setValue(message.status.rawValue, forKey: "status")
            record.setValue(try encoder.encode(message), forKey: "payload")
        }
        if context.hasChanges { try context.save() }
    }

    private func removeOrphans() throws {
        try Self.removeOrphans(in: context, directory: attachmentsDirectory, excluding: pendingWrites)
    }

    func cleanStartupOrphans() async throws {
        guard let coordinator = context.persistentStoreCoordinator else { return }
        let directory = attachmentsDirectory
        let candidates = try await Task.detached(priority: .utility) {
            MediaExportCache.purgeExpired()
            let inspection = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            inspection.persistentStoreCoordinator = coordinator
            return try inspection.performAndWait {
                try Self.orphanFiles(in: inspection, directory: directory)
            }
        }.value
        try Task.checkCancellation()
        // Check the main context again in case an attachment was saved while the scan ran.
        for file in candidates where !pendingWrites.contains(file) {
            if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
               try find("Attachment", id as NSUUID) != nil { continue }
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile { continue }
        }
    }

    private nonisolated static func removeOrphans(in context: NSManagedObjectContext, directory: URL, excluding: Set<URL> = []) throws {
        for file in try orphanFiles(in: context, directory: directory) where !excluding.contains(file) {
            try FileManager.default.removeItem(at: file)
        }
    }

    private nonisolated static func orphanFiles(in context: NSManagedObjectContext, directory: URL) throws -> [URL] {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        guard !files.isEmpty else { return [] }
        let live = try attachmentIDs(in: context)
        return files.filter { file in
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { return false }
            return !live.contains(id)
        }
    }

    private nonisolated static func attachmentIDs(in context: NSManagedObjectContext, conversationID: UUID? = nil) throws -> Set<UUID> {
        let request = NSFetchRequest<NSDictionary>(entityName: "Attachment")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id"]
        if let conversationID {
            request.predicate = NSPredicate(format: "message.conversation.id == %@", argumentArray: [conversationID as NSUUID])
        }
        return try Set(context.fetch(request).map { record in
            guard let id = record["id"] as? UUID else { throw WorkspaceError.missingRecord }
            return id
        })
    }

    private func all(_ entity: String) throws -> [NSManagedObject] {
        try context.fetch(NSFetchRequest<NSManagedObject>(entityName: entity))
    }

    private func find(_ entity: String, _ id: NSObject) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: entity)
        request.predicate = NSPredicate(format: "id == %@", argumentArray: [id])
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func read<Value: Decodable>(_ type: Value.Type, from record: NSManagedObject) throws -> Value {
        try Self.read(type, from: record, decoder: decoder)
    }

    private nonisolated static func read<Value: Decodable>(_ type: Value.Type, from record: NSManagedObject,
                                                          decoder: JSONDecoder) throws -> Value {
        guard let data = record.value(forKey: "payload") as? Data else { throw WorkspaceError.missingRecord }
        return try decoder.decode(type, from: data)
    }

    private func write<Value: Encodable>(_ value: Value, entity: String, id: NSObject) throws -> NSManagedObject {
        let record = try find(entity, id) ?? NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
        record.setValue(id, forKey: "id")
        record.setValue(try encoder.encode(value), forKey: "payload")
        return record
    }

    private func transaction(_ work: () throws -> Void) throws {
        do {
            try work()
            if context.hasChanges { try context.save() }
        } catch {
            context.rollback()
            throw error
        }
    }
}
