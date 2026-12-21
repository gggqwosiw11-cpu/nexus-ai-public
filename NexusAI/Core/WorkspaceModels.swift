import Foundation

enum ProviderID: String, Codable, CaseIterable, Identifiable {
    case openAI, anthropic, gemini

    var id: String { rawValue }
    var name: String {
        switch self {
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Gemini"
        }
    }
}

struct AIModel: Codable, Equatable, Identifiable {
    let provider: ProviderID
    let id: String
    let name: String
    let summary: String
    let vision: Bool
    var streaming = true
    var tools = false
    var contextLimit: Int? = nil
    var outputLimit: Int? = nil
    var codeExecution: Bool? = nil
}

enum Role: String, Codable { case system, user, assistant }
enum GenerationStatus: String, Codable { case complete, generating, stopped, failed, interrupted }
enum Appearance: String, Codable, CaseIterable { case dark, light, system }

enum OpenAIBilling: String, Codable { case apiKey, chatGPTPlan }

enum ExternalDestination: String, Codable, CaseIterable, Identifiable {
    case claudeChat, claudeCode, gemini

    var id: String { rawValue }
    var provider: ProviderID { self == .gemini ? .gemini : .anthropic }
    var name: String {
        switch self {
        case .claudeChat: return "Claude Chat"
        case .claudeCode: return "Claude Code"
        case .gemini: return "Gemini"
        }
    }
}

enum HybridRoute: Codable, Equatable {
    case official(ExternalDestination)
    case custom(UUID)
    case vps
}

enum DefaultChatProvider: Hashable {
    case native(ProviderID)
    case chatGPTVPS
}

struct PendingHandoff: Codable, Equatable, Identifiable {
    var id = UUID()
    let destination: ExternalDestination
    let prompt: String
}

struct Attachment: Codable, Identifiable, Equatable {
    var id = UUID()
    let name: String
    let bytes: Int
    // Legacy user photos are always JPEG, regardless of the picked name.
    var mimeType: String? = nil
    var isImage: Bool { mimeType?.hasPrefix("image/") ?? true }
    var filename: String {
        let ext = mimeType == nil ? "jpg" : (name as NSString).pathExtension.lowercased()
        return id.uuidString + "." + ext
    }
}

struct SentFile: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let bytes: Int?
    var mimeType: String? = nil
}

struct StagedImage: Identifiable {
    let attachment: Attachment
    let data: Data
    var id: UUID { attachment.id }
}

struct ProviderInputFile: Identifiable, Equatable {
    let id: UUID
    let name: String
    let mimeType: String
    let data: Data


    init(id: UUID = UUID(), name: String, mimeType: String, data: Data) throws {
        guard !name.isEmpty, name.utf8.count <= 120, !name.contains("/"), !name.contains("\\"),
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              mimeType.utf8.count <= 128, mimeType.contains("/"), !mimeType.contains(";"), !data.isEmpty,
              data.count <= 8 * 1024 * 1024 else { throw WorkspaceError.fileTooLarge }
        self.id = id; self.name = name; self.mimeType = mimeType; self.data = data
    }
}

struct Message: Codable, Identifiable, Equatable {
    var id = UUID()
    let role: Role
    var text: String
    var date = Date()
    var attachments: [Attachment] = []
    var status: GenerationStatus = .complete
    var generationError: String? = nil
    var provider: ProviderID? = nil
    var model: String? = nil
    var artifactEdits: [String: String]? = nil
    var metadata: [String: String] = [:]
    var openAIBilling: OpenAIBilling? = nil
    var hybridRoute: HybridRoute? = nil
    var providerName: String? = nil
    var sentFiles: [SentFile]? = nil
    var displayPrompt: String? = nil

    // Keep extracted text available as model context, not as a second visible copy.
    var displayText: String {
        guard role == .user, sentFiles?.isEmpty == false, let displayPrompt else { return text }
        return displayPrompt
    }

    mutating func validateSentFileSummary(maximumBytes: Int) {
        guard sentFiles != nil || displayPrompt != nil else { return }
        // Up to eight extracted files plus eight originals after switching to VPS.
        guard role == .user, let files = sentFiles, let first = files.first, files.count <= 16,
              Set(files.map(\.id)).count == files.count,
              files.allSatisfy({ file in
                  !file.name.isEmpty && file.name.utf8.count <= 1024 &&
                  !file.name.contains("/") && !file.name.contains("\\") &&
                  file.name.rangeOfCharacter(from: .controlCharacters) == nil &&
                  (file.bytes.map { (1...maximumBytes).contains($0) } ?? true)
              }),
              let prompt = displayPrompt, prompt == prompt.trimmingCharacters(in: .whitespacesAndNewlines),
              text == prompt || text.hasPrefix((prompt.isEmpty ? "" : prompt + "\n\n") + "[File: \(first.name)]\n") else {
            sentFiles = nil
            displayPrompt = nil
            return
        }
    }
}

struct GenerationSettings: Codable, Equatable {
    var instructions = ""
    var systemPromptPresetID: String? = nil
    var maximumOutput = 2048
    var streaming = true
}

struct SystemPromptPreset: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var prompt: String

    static let builtIn: [Self] = [
        .init(id: "general", name: "General Assistant", prompt: "Help with a wide range of tasks. Give clear, practical answers and ask for clarification when needed."),
        .init(id: "coding", name: "Coding Assistant", prompt: "Help with programming and technical tasks. Explain your reasoning, use concrete examples, and consider edge cases."),
        .init(id: "study", name: "Study Assistant", prompt: "Teach concepts step by step with examples. Adapt explanations to the learner’s level."),
        .init(id: "concise", name: "Concise", prompt: "Answer briefly and directly. Include only details needed to answer the question."),
        .init(id: "research", name: "Research", prompt: "Analyze the question in detail. Distinguish evidence from assumptions, state uncertainty, and cite sources when available.")
    ]
}

struct Conversation: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var provider: ProviderID
    var model: String
    var created = Date()
    var modified = Date()
    var projectID: UUID? = nil
    var archived = false
    var settings = GenerationSettings()
    var openAIBilling: OpenAIBilling? = nil
    var hybridRoute: HybridRoute? = nil
    var providerName: String? = nil
    var pendingHandoff: PendingHandoff? = nil

    var effectiveOpenAIBilling: OpenAIBilling { openAIBilling ?? .apiKey }
    var isCustom: Bool {
        if case .custom = hybridRoute { return true }
        return false
    }
    var routeName: String {
        if hybridRoute == .vps { return provider == .openAI ? "ChatGPT · VPS" : "Gemini · VPS" }
        if case .official(let destination) = hybridRoute { return destination.name }
        return providerName ?? provider.name
    }
}

struct Project: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var instructions = ""
}

struct Preferences: Codable, Equatable {
    var appearance: Appearance = .dark
    var language = "system"
    var haptics = true
    var provider: ProviderID = .openAI
    var model = ""
    var chat = GenerationSettings()
    var lastConversationID: UUID?
    var lastDraftProject: UUID?
    var favoriteModels: Set<String>?
    var openAIBilling: OpenAIBilling? = nil
    var interfaceScale: Int? = nil
    var customSystemPrompts: [SystemPromptPreset]? = nil
    var autoSendPhotos: Bool? = nil
    var autoScrollReply: Bool? = nil
    var autoScrollSpeed: Int? = nil
    var autoScrollPasses: Int? = nil
    // Keep API preferences when the separate Personal VPS route is selected.
    var defaultHybridRoute: HybridRoute? = nil
    var defaultChatProvider: DefaultChatProvider {
        defaultHybridRoute == .vps ? .chatGPTVPS : .native(provider)
    }
    var effectiveInterfaceScale: Int { InterfaceScale.normalized(interfaceScale ?? 100) }
    var effectiveScrollSpeed: Int { min(72, max(12, autoScrollSpeed ?? 24)) }
    var effectiveScrollPasses: Int { min(99, max(0, autoScrollPasses ?? 0)) }
}

enum InterfaceScale {
    static let minimum = 50
    static let maximum = 120
    static let step = 5

    static func normalized(_ value: Int) -> Int {
        let clamped = min(maximum, max(minimum, value))
        return minimum + ((clamped - minimum + step / 2) / step) * step
    }
}

struct ProviderSettings: Codable {
    var catalog: [AIModel] = []
    var lastConnected: Date?
}

struct ChatRequest {
    struct Turn {
        let role: Role
        let text: String
        let images: [Data]
        var files: [ProviderInputFile] = []
    }
    let model: AIModel
    let instructions: String
    let turns: [Turn]
    let maximumOutput: Int
    var generateFiles = false
}

enum GenerationEvent: Equatable {
    case text(String)
    case media(GeneratedMedia)
    case metadata(String, String)
    case completed
}

// Only commit complete output. A failed, cancelled or resumed stream cannot leave partial files.
struct ReplyMedia {
    private(set) var items: [GeneratedMedia] = []
    private(set) var exceedsLimit = false
    private var bytes = 0

    mutating func append(_ item: GeneratedMedia) {
        guard !exceedsLimit else { return }
        guard items.count < GeneratedMedia.maximumCount,
              item.data.count <= GeneratedMedia.maximumTotalBytes - bytes else {
            exceedsLimit = true
            items.removeAll()
            return
        }
        items.append(item)
        bytes += item.data.count
    }
}

struct WorkspaceArchive: Codable {
    struct Thread: Codable {
        var conversation: Conversation
        var messages: [Message]
    }
    var version = 1
    let projects: [Project]
    let threads: [Thread]
    let images: [UUID: Data]
}
