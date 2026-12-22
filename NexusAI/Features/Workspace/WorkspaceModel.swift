import Combine
import SwiftUI

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published private(set) var conversations: [Conversation] = []
    @Published private(set) var projects: [Project] = []
    @Published private(set) var messages: [Message] = []
    @Published private(set) var activeConversation: Conversation?
    @Published private(set) var preferences: Preferences
    @Published private(set) var providerSettings: [ProviderID: ProviderSettings] = [:]
    @Published private(set) var connectedKeys: Set<ProviderID> = []
    @Published private(set) var checkingProviders: Set<ProviderID> = []
    @Published private(set) var draftProvider: ProviderID
    @Published private(set) var draftModel: String
    @Published private(set) var draftOpenAIBilling: OpenAIBilling
    @Published private(set) var draftHybridRoute: HybridRoute?
    @Published private(set) var customProviders: [CustomProvider] = []
    @Published var displayedHandoff: HandoffPresentation?
    @Published private(set) var chatGPTConnection: ChatGPTConnection
    @Published private(set) var chatGPTAccount: String?
    @Published private(set) var chatGPTModels: [AIModel] = []
    @Published private(set) var workingOnChatGPT = false
    @Published var confirmChatGPTPlan = false
    @Published var chooseImageGenerator = false
    @Published private(set) var showManageUsageOnError = false
    @Published private(set) var draftProject: UUID?
    private(set) var draftSessionID = UUID() { didSet { documents = []; providerFiles = []; textFiles = []; generateFiles = false } }
    @Published private(set) var documents: [VPSDocument] = []
    @Published private(set) var providerFiles: [ProviderInputFile] = []
    @Published private(set) var textFiles: [ComposerTextFile] = []

    func addTextFile(_ file: ComposerTextFile) {
        guard textFiles.count < 8,
              textFiles.reduce(file.prompt.utf8.count, { $0 + $1.prompt.utf8.count }) <= 100_000 else {
            report(WorkspaceError.fileTooLarge)
            return
        }
        textFiles.append(file)
    }

    func removeTextFile(_ id: UUID) { textFiles.removeAll { $0.id == id } }

    private var preparedDraftText: String {
        ([draft.trimmingCharacters(in: .whitespacesAndNewlines)] + textFiles.map(\.prompt))
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private var draftTitle: String {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return makeTitle(prompt.isEmpty ? (textFiles.first?.name ?? providerFiles.first?.name ?? documents.first?.name ?? "") : prompt)
    }

    private func userMessage(input: String, in chat: Conversation) -> Message {
        let summaries = textFiles.map { SentFile(id: $0.id, name: $0.name, bytes: $0.bytes) }
            + documents.map { SentFile(id: $0.id, name: $0.name, bytes: $0.data.count) }
            + providerFiles.map { SentFile(id: $0.id, name: $0.name, bytes: $0.data.count, mimeType: $0.mimeType) }
        return Message(
            role: .user, text: input, date: chat.modified, attachments: images.map(\.attachment),
            provider: chat.provider, model: chat.model, openAIBilling: chat.openAIBilling,
            hybridRoute: chat.hybridRoute, providerName: chat.providerName,
            sentFiles: summaries.isEmpty ? nil : summaries,
            displayPrompt: summaries.isEmpty ? nil : draft.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
    var canAttachVPSDocuments: Bool { usesVPS && draftProvider == .openAI }
    var canAttachOriginalFiles: Bool {
        if usesVPS { return canAttachVPSDocuments }
        return draftHybridRoute == nil && !usesChatGPTPlan && model?.isImageGenerationModel != true
            && (draftProvider == .openAI || draftProvider == .gemini)
    }

    var incompatibleFiles: Bool {
        guard !providerFiles.isEmpty else { return false }
        return usesVPS || !canAttachOriginalFiles || providerFiles.contains {
            !MessageFilePreparation.canSendOriginal(($0.name as NSString).pathExtension.lowercased(), provider: draftProvider, viaVPS: false)
        }
    }

    func addProviderFile(_ file: ProviderInputFile) {
        guard providerFiles.count + images.count < 8,
              providerFiles.reduce(file.data.count, { $0 + $1.data.count }) + images.reduce(0, { $0 + $1.data.count }) <= 16 * 1024 * 1024 else {
            report(WorkspaceError.fileTooLarge); return
        }
        providerFiles.append(file)
    }

    func removeProviderFile(_ id: UUID) { providerFiles.removeAll { $0.id == id } }

    func addDocument(_ document: VPSDocument) {
        guard canAttachVPSDocuments else { return }
        guard VPSDocument.fits(documents + [document], images: images.map(\.data)) else { report(WorkspaceError.fileTooLarge); return }
        documents.append(document)
    }

    func removeDocument(_ id: UUID) { documents.removeAll { $0.id == id } }
    @Published private(set) var images: [StagedImage] = [] { didSet { persistDraft() } }
    @Published private(set) var activeGeneration: UUID?
    @Published var draft = "" { didSet { scheduleDraftSave() } }
    @Published private var draftSettings: GenerationSettings?
    @Published var errorMessage: String?
    @Published private(set) var planErrorDiagnostics: String?
    let response = LiveResponse()

    let repository: WorkspaceRepository
    private let credentials: CredentialStore
    private let providers: [ProviderID: any AIProvider]
    private let chatGPT: ChatGPTSession?
    private let chatGPTProvider: (any AIProvider)?
    private let customCredentials: CustomCredentialStore
    private let customTransport: ProviderTransport
    private let planDiagnostics: PlanDiagnostics?
    private var signingIn: Task<Void, Never>?
    private var pendingDraftSave: Task<Void, Never>?
    private var draftPersistenceReady = false
    private var restoringDraft = false
    private var generation: Task<Void, Never>?
    private var flushPartial: (() -> Void)?

    init(
        repository: WorkspaceRepository, credentials: CredentialStore, providers: [any AIProvider],
        chatGPT: ChatGPTSession? = nil, chatGPTProvider: (any AIProvider)? = nil,
        customCredentials: CustomCredentialStore = KeychainCredentials(), customTransport: ProviderTransport = HTTPProviderTransport(),
        planDiagnostics: PlanDiagnostics? = nil
    ) throws {
        self.repository = repository
        self.credentials = credentials
        self.providers = Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0) })
        self.chatGPT = chatGPT
        self.chatGPTProvider = chatGPTProvider
        self.customCredentials = customCredentials
        self.customTransport = customTransport
        self.planDiagnostics = planDiagnostics
        chatGPTConnection = chatGPT?.connection ?? .verificationRequired
        chatGPTAccount = chatGPT?.accountLabel
        let preferences = try repository.preferences()
        self.preferences = preferences
        draftProvider = preferences.provider
        draftModel = preferences.model
        draftOpenAIBilling = preferences.openAIBilling ?? .apiKey
        customProviders = try repository.customProviders()
        for provider in ProviderID.allCases {
            providerSettings[provider] = try repository.settings(for: provider)
            if (try? credentials.key(for: provider)) != nil { connectedKeys.insert(provider) }
        }
        try refresh()
        if let id = preferences.lastConversationID,
           let previous = conversations.first(where: { $0.id == id }) {
            activeConversation = previous
            messages = try repository.messages(in: id)
            draftProject = previous.projectID
            draftProvider = previous.provider
            draftModel = previous.model
            draftOpenAIBilling = previous.effectiveOpenAIBilling
            draftHybridRoute = previous.hybridRoute
        } else {
            applyNewChatDefaults()
            draftProject = projects.first { $0.id == preferences.lastDraftProject }?.id
        }
        do { (draft, images) = try repository.draft(for: activeConversation?.id ?? draftProject) }
        catch { report(error) }
        draftPersistenceReady = true
    }

    @Published private(set) var vpsConfigured = (try? VPSConnection.load()) != nil
    var usesVPS: Bool { draftHybridRoute == .vps && draftProvider != .anthropic }

    func configureVPS(_ connection: VPSConnection?) async throws {
        if let connection {
            let response = try await VPSClient(connection).call("health")
            guard response["service"] as? String == "nexus-chat-v1" else { throw VPSFailure.invalid }
            try KeychainCredentials().set(JSONEncoder().encode(connection), account: VPSConnection.account)
        } else {
            try KeychainCredentials().remove(account: VPSConnection.account)
        }
        vpsConfigured = connection != nil
    }

    var model: AIModel? {
        if usesVPS {
            return AIModel(provider: draftProvider, id: draftModel, name: draftModel == "auto" ? "VPS" : draftModel, summary: "Web chat", vision: true)
        }
        if case .custom = draftHybridRoute { return draftCustomProvider?.models.first { $0.id == draftModel }?.choice }
        if draftHybridRoute != nil { return nil }
        return catalog(for: draftProvider, openAIBilling: draftOpenAIBilling).first { $0.id == draftModel }
    }
    var officialDestination: ExternalDestination? {
        if case .official(let destination) = draftHybridRoute, destination != .gemini { return destination }
        return nil
    }
    var draftCustomProvider: CustomProvider? {
        guard case .custom(let id) = draftHybridRoute else { return nil }
        return customProviders.first { $0.id == id }
    }
    var draftProviderName: String {
        if usesVPS { return draftProvider == .openAI ? "ChatGPT" : "Gemini" }
        return officialDestination?.name ?? draftCustomProvider?.name ?? activeConversation?.providerName ?? draftProvider.name
    }
    var openAIBilling: OpenAIBilling { preferences.openAIBilling ?? .apiKey }
    var usesChatGPTPlan: Bool { draftHybridRoute == nil && draftProvider == .openAI && draftOpenAIBilling == .chatGPTPlan }
    var billingMismatch: Bool { draftHybridRoute == nil && draftProvider == .openAI && draftOpenAIBilling != openAIBilling }
    var canUseChatGPTPlan: Bool { chatGPTConnection == .connected && chatGPTProvider != nil }
    var hasChatGPTSession: Bool { chatGPT?.registration?.grant != nil }
    private var requiresImagePrompt: Bool {
        draftHybridRoute == nil && draftProvider == .openAI && !usesChatGPTPlan && model?.isImageGenerationModel == true
    }
    var canSend: Bool {
        let hasText = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !textFiles.isEmpty
        if incompatibleFiles { return false }
        if requiresImagePrompt && !hasText { return false }
        if !documents.isEmpty && (!canAttachVPSDocuments || !VPSDocument.fits(documents, images: images.map(\.data))) { return false }
        if officialDestination != nil {
            return generation == nil && activeConversation?.pendingHandoff == nil && hasText
        }
        return canRequestGeneration && (hasText || !images.isEmpty || !documents.isEmpty || !providerFiles.isEmpty)
    }

    private var canRequestGeneration: Bool {
        guard generation == nil, model != nil else { return false }
        if usesVPS { return vpsConfigured }
        if case .custom = draftHybridRoute {
            return draftCustomProvider?.enabled == true && draftCustomProvider?.credentialID != nil
        }
        let configured = usesChatGPTPlan ? canUseChatGPTPlan : connectedKeys.contains(draftProvider)
        return configured && !billingMismatch
    }

    func report(_ error: Error) {
        planErrorDiagnostics = nil
        let planError = error as? ChatGPTPlanError
        showManageUsageOnError = planError == .usageLimit || planError == .usageUnavailable || planError == .revocationUnconfirmed
        errorMessage = error.localizedDescription
    }

    func catalog(for provider: ProviderID, openAIBilling: OpenAIBilling? = nil) -> [AIModel] {
        if provider == .openAI, (openAIBilling ?? self.openAIBilling) == .chatGPTPlan { return chatGPTModels }
        return providerSettings[provider]?.catalog ?? []
    }

    func search(_ query: String) -> [Conversation] {
        do { return try repository.conversations(matching: query.trimmingCharacters(in: .whitespacesAndNewlines)) }
        catch { report(error); return [] }
    }

    @Published var agentEnabled = false
    @Published private(set) var agentStep: String?
    @Published var generateFiles = false
    var canGenerateFiles: Bool {
        guard draftHybridRoute == nil, !usesChatGPTPlan, !billingMismatch, let model,
              !model.isImageGenerationModel else { return false }
        switch draftProvider {
        case .openAI: return model.tools
        case .anthropic: return model.codeExecution == true
        case .gemini: return false
        }
    }

    func newConversation(project: UUID? = nil) {
        guard persistDraft() else { return }
        restoreNewDraft(project)
    }

    private func restoreNewDraft(_ project: UUID? = nil) {
        pendingDraftSave?.cancel()
        restoringDraft = true
        defer { restoringDraft = false }
        draftSessionID = UUID()
        activeConversation = nil
        messages = []
        do { (draft, images) = try repository.draft(for: project) }
        catch { draft = ""; images = []; report(error) }
        draftSettings = nil
        draftProject = project
        applyNewChatDefaults()
        rememberConversation(nil)
    }

    private func applyNewChatDefaults() {
        draftOpenAIBilling = openAIBilling
        switch preferences.defaultChatProvider {
        case .chatGPTVPS:
            draftProvider = .openAI
            draftModel = "auto"
            draftHybridRoute = .vps
            agentEnabled = false
        case .native(let provider):
            draftProvider = provider
            draftModel = modelID(for: provider, preferred: preferences.model)
            draftHybridRoute = nil
        }
    }

    func open(_ conversation: Conversation) {
        guard activeConversation?.id != conversation.id else { return }
        do {
            let loaded = try repository.messages(in: conversation.id)
            let saved = try repository.draft(for: conversation.id)
            guard persistDraft() else { return }
            restoringDraft = true
            draftSessionID = UUID()
            activeConversation = conversation
            messages = loaded
            draftProject = conversation.projectID
            draftProvider = conversation.provider
            draftModel = conversation.model
            draftOpenAIBilling = conversation.effectiveOpenAIBilling
            draftHybridRoute = conversation.hybridRoute
            (draft, images) = saved
            restoringDraft = false
            rememberConversation(conversation.id)
        } catch { report(error) }
    }

    func selectProvider(_ provider: ProviderID) {
        selectModel(provider: provider, id: modelID(for: provider, preferred: preferences.model))
    }

    /// Called only by an explicit API/model selection. Browsing providers never changes the active route.
    func selectDirectModel(provider: ProviderID, id: String? = nil) {
        guard generation == nil else { return }
        let catalog = catalog(for: provider, openAIBilling: .apiKey)
        let chatModels = catalog.filter { !$0.isImageGenerationModel }
        let preferred = [
            draftProvider == provider && draftHybridRoute == nil && !usesChatGPTPlan ? draftModel : nil,
            conversations.first {
                $0.provider == provider && $0.hybridRoute == nil &&
                    (provider != .openAI || $0.effectiveOpenAIBilling == .apiKey)
            }?.model,
            preferences.provider == provider ? preferences.model : nil
        ].compactMap { $0 }
        let nextID = id ?? preferred.first { candidate in chatModels.contains { $0.id == candidate } }
            ?? chatModels.first?.id ?? ""
        if provider == .openAI && openAIBilling != .apiKey {
            chooseOpenAIBilling(.apiKey)
            guard openAIBilling == .apiKey else { return }
        }
        selectModel(provider: provider, id: nextID)
    }

    func selectModel(provider: ProviderID, id: String, route: HybridRoute? = nil, name: String? = nil) {
        guard generation == nil else { return }
        guard route != .official(.gemini), route != .vps || provider != .anthropic else { return }
        let billing = openAIBilling
        if var conversation = activeConversation {
            if conversation.pendingHandoff?.destination == .gemini { conversation.pendingHandoff = nil }
            conversation.provider = provider
            conversation.model = id
            conversation.openAIBilling = route == nil && provider == .openAI ? billing : nil
            conversation.hybridRoute = route
            conversation.providerName = name
            do {
                try repository.save(conversation)
                try refresh()
            } catch { report(error); return }
        }
        draftProvider = provider
        draftModel = id
        draftOpenAIBilling = billing
        draftHybridRoute = route
        generateFiles = false
        if officialDestination != nil || usesVPS || model?.isImageGenerationModel == true { agentEnabled = false }
    }

    func updatePreferences(_ updated: Preferences) {
        do {
            try repository.save(updated)
            let changedNativeDefault = updated.provider != preferences.provider || updated.model != preferences.model ||
                updated.openAIBilling != preferences.openAIBilling
            if changedNativeDefault { generateFiles = false }
            preferences = updated
            if changedNativeDefault && activeConversation == nil {
                if draftHybridRoute != nil { return }
                draftProvider = updated.provider
                draftOpenAIBilling = openAIBilling
                draftModel = modelID(for: updated.provider, preferred: updated.model)
            }
        } catch { report(error) }
    }

    func setDefaultChatProvider(_ choice: DefaultChatProvider) {
        guard choice != preferences.defaultChatProvider else { return }
        var updated = preferences
        switch choice {
        case .chatGPTVPS:
            updated.defaultHybridRoute = .vps
        case .native(let provider):
            updated.defaultHybridRoute = nil
            if updated.provider != provider { updated.model = "" }
            updated.provider = provider
        }
        // A default is for the next new chat, not a change to the conversation or draft on screen.
        saveChatPreferences(updated)
    }

    func setDefaultChatModel(_ id: String) {
        var updated = preferences
        updated.model = id
        saveChatPreferences(updated)
    }

    func toggleFavorite(_ key: String) {
        var updated = preferences
        var favorites = preferences.favoriteModels ?? []
        if !favorites.insert(key).inserted { favorites.remove(key) }
        updated.favoriteModels = favorites
        saveChatPreferences(updated)
    }

    func setInterfaceScale(_ percent: Int) {
        let percent = InterfaceScale.normalized(percent)
        guard percent != preferences.effectiveInterfaceScale else { return }
        var updated = preferences
        updated.interfaceScale = percent
        do { try repository.save(updated); preferences = updated }
        catch { report(error) }
    }

    func updateConversationSettings(_ settings: GenerationSettings) {
        guard var conversation = activeConversation else { draftSettings = settings; return }
        conversation.settings = settings
        update(conversation)
    }

    var conversationSettings: GenerationSettings {
        activeConversation?.settings ?? draftSettings ?? preferences.chat
    }

    var systemPromptPresets: [SystemPromptPreset] {
        SystemPromptPreset.builtIn + (preferences.customSystemPrompts ?? [])
    }

    func setSystemPromptPreset(_ id: String?) {
        var settings = conversationSettings
        settings.systemPromptPresetID = id
        updateConversationSettings(settings)
    }

    func setAutoSendPhotos(_ enabled: Bool) {
        var updated = preferences
        updated.autoSendPhotos = enabled
        saveChatPreferences(updated)
    }

    func saveSystemPromptPresets(_ presets: [SystemPromptPreset]) {
        var updated = preferences
        updated.customSystemPrompts = presets
        saveChatPreferences(updated)
    }

    private func saveChatPreferences(_ updated: Preferences) {
        do { try repository.save(updated); preferences = updated }
        catch { report(error) }
    }

    func update(_ conversation: Conversation) {
        do { try repository.save(conversation); try refresh() }
        catch { report(error) }
    }

    func delete(_ conversation: Conversation) {
        guard activeGeneration != conversation.id else { return }
        do {
            try repository.deleteConversation(conversation.id)
            if activeConversation?.id == conversation.id { restoreNewDraft() }
            try refresh()
        } catch { report(error) }
    }

    func save(_ project: Project) {
        do { try repository.save(project); try refresh() }
        catch { report(error) }
    }

    func delete(_ project: Project) {
        do {
            try repository.deleteProject(project.id)
            repository.removeDraft(for: project.id)
            if draftProject == project.id {
                if activeConversation == nil { restoreNewDraft() } else { draftProject = nil }
            }
            try refresh()
        } catch { report(error) }
    }

    func clearHistory() {
        guard generation == nil else { return }
        do {
            try repository.clearHistory()
            restoreNewDraft()
            try refresh()
        } catch { report(error) }
    }

    func importArchive(_ data: Data) {
        do { try repository.importArchive(data); try refresh() }
        catch { report(error) }
    }

    func addImage(_ image: StagedImage) {
        if !providerFiles.isEmpty {
            let fileBytes = providerFiles.reduce(0) { $0 + $1.data.count }
            guard images.count + providerFiles.count < 8,
                  images.reduce(fileBytes + image.data.count, { $0 + $1.data.count }) <= 16 * 1024 * 1024 else {
                report(WorkspaceError.fileTooLarge)
                return
            }
        }
        guard images.count < ImagePreparation.maximumCount else { report(WorkspaceError.fileTooLarge); return }
        guard documents.isEmpty || VPSDocument.fits(documents, images: (images + [image]).map(\.data)) else { report(WorkspaceError.fileTooLarge); return }
        images.append(image)
    }

    func acceptCameraPhoto(_ photo: StagedImage, session: UUID, autoSend: Bool) {
        guard session == draftSessionID, !images.contains(where: { $0.id == photo.id }) else { return }
        guard !messages.contains(where: { $0.attachments.contains(photo.attachment) }) else { return }
        addImage(photo)
        guard autoSend, images.contains(where: { $0.id == photo.id }) else { return }
        guard officialDestination == nil else {
            errorMessage = "Photo kept in the composer. Choose an API model to attempt sending it."
            return
        }
        guard generation == nil else {
            errorMessage = "Photo kept in the composer. Send it after the current response finishes."
            return
        }
        guard !requiresImagePrompt || !preparedDraftText.isEmpty else {
            errorMessage = "Photo kept in the composer. Describe the changes you want before sending."
            return
        }
        send()
    }

    func removeImage(_ id: UUID) { images.removeAll { $0.id == id } }

    func connect(_ provider: ProviderID, newKey: String? = nil) async {
        guard provider != .openAI || openAIBilling == .apiKey else { report(ChatGPTPlanError.billingMismatch); return }
        guard !checkingProviders.contains(provider), let adapter = providers[provider] else { return }
        checkingProviders.insert(provider)
        defer { checkingProviders.remove(provider) }
        do {
            let candidate = newKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = try candidate ?? credentials.key(for: provider)
            guard let key else { throw CredentialError.missing }
            guard !key.isEmpty, key.utf8.count <= 4096,
                  key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw CredentialError.invalid }
            let catalog = try await adapter.validateCredentials(key)
            try Task.checkCancellation()
            guard provider != .openAI || openAIBilling == .apiKey else { return }
            if newKey != nil {
                try credentials.set(key, for: provider)
                connectedKeys.insert(provider)
            }
            let settings = ProviderSettings(catalog: catalog, lastConnected: Date())
            try repository.save(settings, for: provider)
            providerSettings[provider] = settings
            if draftProvider == provider && !billingMismatch && draftModel.isEmpty,
               let first = catalog.first(where: { !$0.isImageGenerationModel }) {
                selectModel(provider: provider, id: first.id)
            }
        } catch is CancellationError {
        } catch { report(error) }
    }

    func removeCredential(_ provider: ProviderID) {
        guard !checkingProviders.contains(provider) else { return }
        do {
            try credentials.remove(provider)
            if provider == draftProvider { generateFiles = false }
            connectedKeys.remove(provider)
            let settings = ProviderSettings()
            try repository.save(settings, for: provider)
            providerSettings[provider] = settings
        } catch { report(error) }
    }

    func chooseOpenAIBilling(_ method: OpenAIBilling) {
        guard generation == nil else { return }
        guard method != .chatGPTPlan || canUseChatGPTPlan else { return }
        var updated = preferences
        updated.openAIBilling = method
        if method != openAIBilling, updated.provider == .openAI { updated.model = "" }
        updatePreferences(updated)
    }

    func signInWithChatGPT() {
        guard signingIn == nil, !workingOnChatGPT, generation == nil, let chatGPT else { return }
        workingOnChatGPT = true
        signingIn = Task {
            defer {
                signingIn = nil
                workingOnChatGPT = false
            }
            do {
                try await chatGPT.signIn(requestConsent: chatGPTConnection == .consentRequired)
                updateChatGPTConnection()
                if canUseChatGPTPlan {
                    chooseOpenAIBilling(.chatGPTPlan)
                    confirmChatGPTPlan = chatGPT.registration?.confirmed == false
                    try await loadChatGPTModels()
                }
            } catch is CancellationError {
            } catch {
                updateChatGPTConnection()
                report(error)
            }
        }
    }

    func acknowledgeChatGPTPlan() {
        do { try chatGPT?.confirmPlan() }
        catch { report(error) }
        confirmChatGPTPlan = false
    }

    func cancelChatGPTSignIn() { signingIn?.cancel() }

    func refreshChatGPTModels() async {
        guard !workingOnChatGPT, canUseChatGPTPlan else { return }
        workingOnChatGPT = true
        defer { workingOnChatGPT = false }
        do { try await loadChatGPTModels() }
        catch is CancellationError {}
        catch {
            handleChatGPTError(error)
        }
    }

    func disconnectChatGPT() async {
        guard !workingOnChatGPT, let chatGPT else { return }
        workingOnChatGPT = true
        defer {
            updateChatGPTConnection()
            workingOnChatGPT = false
        }
        if generationUsesChatGPT { generation?.cancel() }
        chatGPTModels = []
        chatGPTConnection = .signedOut
        do { try await chatGPT.disconnect() }
        catch { report(error) }
    }

    private var generationUsesChatGPT = false

    private func loadChatGPTModels() async throws {
        guard let chatGPT, let chatGPTProvider else { return }
        let token = try await chatGPT.accessToken()
        chatGPTModels = try await chatGPTProvider.availableModels(token)
        if usesChatGPTPlan && !billingMismatch && draftModel.isEmpty, let first = chatGPTModels.first {
            selectModel(provider: .openAI, id: first.id)
        }
    }

    private func updateChatGPTConnection() {
        chatGPTConnection = chatGPT?.connection ?? .verificationRequired
        chatGPTAccount = chatGPT?.accountLabel
        if chatGPTConnection != .connected { chatGPTModels = [] }
    }

    private func handleChatGPTError(_ error: Error) {
        if (error as? ChatGPTPlanError) == .signInRequired {
            do { try chatGPT?.requireReauthorization() }
            catch { report(error); return }
        }
        updateChatGPTConnection()
        report(error)
    }

    func stop() { generation?.cancel() }
    func checkpoint() { flushPartial?(); if pendingDraftSave != nil { persistDraft() } }

    var retryablePhotoReply: UUID? {
        guard canRequestGeneration, messages.count >= 2, let reply = messages.last, reply.role == .assistant,
              reply.status == .failed || reply.status == .stopped || reply.status == .interrupted else { return nil }
        guard reply.openAIBilling != .chatGPTPlan || usesChatGPTPlan else { return nil }
        let user = messages[messages.count - 2]
        guard user.role == .user, !user.attachments.isEmpty else { return nil }
        return reply.hybridRoute == .vps ? nil : reply.id
    }

    func send(retryingPhotoReply retryID: UUID? = nil) {
        guard generation == nil, !incompatibleFiles, documents.isEmpty || canAttachVPSDocuments else { return }
        if let retryID, retryID != retryablePhotoReply { return }
        if let officialDestination { startHandoff(officialDestination); return }
        if usesVPS { sendToVPS(); return }
        do {
            guard !billingMismatch else { throw ChatGPTPlanError.billingMismatch }
            let plan = usesChatGPTPlan
            guard !plan || canUseChatGPTPlan else { throw ChatGPTPlanError.signInRequired }
            guard let model else { throw ProviderError.noModel }
            let adapter: any AIProvider
            let key: String?
            if case .custom = draftHybridRoute {
                guard let config = draftCustomProvider, config.enabled, let id = config.credentialID,
                      let secrets = try customCredentials.customSecrets(id) else { throw CustomProviderError.unavailable }
                adapter = customAdapter(config, secrets)
                key = secrets.key
            } else {
                guard let native = plan ? chatGPTProvider : providers[draftProvider] else { throw ProviderError.noModel }
                adapter = native
                key = plan ? nil : try credentials.key(for: draftProvider)
            }
            if !plan && key == nil { throw CredentialError.missing }
            if retryID != nil, let conversation = activeConversation, var assistant = messages.last {
                let user = messages[messages.count - 2]
                if user.sentFiles?.contains(where: { $0.mimeType != nil }) == true {
                    errorMessage = "To retry, attach the original file again. Its contents are not stored in chat history."
                    return
                }
                let staged = try user.attachments.filter(\.isImage).map {
                    StagedImage(attachment: $0, data: try Data(contentsOf: repository.url(for: $0)))
                }
                let request = try buildRequest(model: model, conversation: conversation, input: user.text,
                                               history: Array(messages.dropLast(2)), staged: staged)
                if assistant.provider != conversation.provider || assistant.model != conversation.model ||
                    assistant.hybridRoute != conversation.hybridRoute || assistant.openAIBilling != conversation.openAIBilling {
                    assistant.text = ""
                }
                assistant.provider = conversation.provider
                assistant.model = conversation.model
                assistant.hybridRoute = conversation.hybridRoute
                assistant.providerName = conversation.providerName
                assistant.openAIBilling = conversation.openAIBilling
                assistant.status = .generating
                assistant.generationError = nil
                assistant.metadata = model.isImageGenerationModel ? ["creatingMedia": "true"] : [:]
                try repository.saveMessage(assistant, in: conversation.id)
                messages[messages.count - 1] = assistant
                beginGeneration(adapter, key: key, plan: plan, request: request, conversation: conversation, assistant: assistant)
                return
            }
            let input = preparedDraftText
            guard !input.isEmpty || (!images.isEmpty && !requiresImagePrompt) || !providerFiles.isEmpty else { return }
            var conversation = activeConversation ?? Conversation(
                title: draftTitle, provider: draftProvider, model: draftModel,
                projectID: draftProject, settings: conversationSettings,
                openAIBilling: draftHybridRoute == nil && draftProvider == .openAI ? draftOpenAIBilling : nil,
                hybridRoute: draftHybridRoute, providerName: draftCustomProvider?.name
            )
            let sentAt = Date()
            conversation.modified = sentAt
            let user = userMessage(input: input, in: conversation)
            var request = try buildRequest(model: model, conversation: conversation, input: input,
                                           history: messages, staged: images, stagedFiles: providerFiles)
            request.generateFiles = generateFiles && canGenerateFiles
            let assistant = Message(
                role: .assistant, text: "", date: sentAt.addingTimeInterval(0.001), status: .generating,
                provider: draftProvider, model: draftModel,
                metadata: request.generateFiles || model.isImageGenerationModel ? ["creatingMedia": "true"] : [:],
                openAIBilling: conversation.openAIBilling, hybridRoute: draftHybridRoute, providerName: draftCustomProvider?.name
            )
            try repository.saveTurn(conversation, user: user, assistant: assistant, images: images)
            clearSentDraft()
            activeConversation = conversation
            messages.append(contentsOf: [user, assistant])
            beginGeneration(adapter, key: key, plan: plan, request: request, conversation: conversation, assistant: assistant)
            rememberConversation(conversation.id)
            try refresh()
        } catch { report(error) }
    }

    private func beginGeneration(
        _ adapter: any AIProvider, key: String?, plan: Bool, request: ChatRequest,
        conversation: Conversation, assistant: Message
    ) {
        activeGeneration = conversation.id
        generationUsesChatGPT = plan
        response.reset(for: assistant.id)
        let agent = agentEnabled && !request.model.isImageGenerationModel && !request.generateFiles
        agentEnabled = false
        generation = Task { await run(adapter, agent: agent, key: key, plan: plan, request: request, conversation: conversation, assistant: assistant) }
    }

    private func run(
        _ adapter: any AIProvider, agent: Bool, key: String?, plan: Bool, request: ChatRequest,
        conversation: Conversation, assistant: Message
    ) async {
        var result = assistant
        var media = ReplyMedia()
        var receivedText = false
        let clock = ContinuousClock()
        var lastSaved = clock.now
        var lastRendered = clock.now
        var storageError: Error?
        flushPartial = {
            do { try self.repository.saveMessage(result, in: conversation.id) }
            catch { storageError = error; self.generation?.cancel() }
        }
        defer {
            agentStep = nil
            flushPartial = nil
            generation = nil
            activeGeneration = nil
            generationUsesChatGPT = false
        }
        let emit: (GenerationEvent) -> Void = { event in
            switch event {
            case .text(let delta):
                if !receivedText {
                    result.text = ""
                    receivedText = true
                }
                result.text += delta
                if self.response.visibleText.isEmpty || lastRendered.duration(to: clock.now) >= .milliseconds(50) {
                    self.response.update(result.text)
                    lastRendered = clock.now
                }
                if lastSaved.duration(to: clock.now) >= .milliseconds(750) {
                    self.checkpoint()
                    lastSaved = clock.now
                }
            case .media(let item): media.append(item)
            case .metadata(let name, let value): result.metadata[name] = value
            case .completed: result.status = .complete
            }
        }
        do {
            let credential: String
            if plan {
                planDiagnostics?.begin(model: request.model.id)
                guard let chatGPT else { throw ChatGPTPlanError.signInRequired }
                credential = try await chatGPT.accessToken()
            } else {
                guard let key else { throw CredentialError.missing }
                credential = key
            }
            try Task.checkCancellation()
            let stream = plan || (conversation.settings.streaming && request.model.streaming)
            var finalRequest = request
            if agent {
                agentStep = "1/2 · Preparing task"
                finalRequest = try await AgentRuntime.prepare(request, provider: adapter, key: credential, stream: stream)
                agentStep = "2/2 · Creating result"
                result.metadata["agent"] = "2"
            }
            if stream {
                try await adapter.streamMessage(finalRequest, key: credential, emit: emit)
            } else {
                try await adapter.sendMessage(finalRequest, key: credential, emit: emit)
            }
            if result.status == .generating { throw ProviderError.interrupted }
            if !receivedText { result.text = "" }
            if result.text.isEmpty && media.items.isEmpty && !media.exceedsLimit { throw ProviderError.invalidResponse }
        } catch is CancellationError {
            result.status = storageError == nil ? .stopped : .failed
            if storageError != nil { result.generationError = "Could not save this response." }
        } catch {
            result.status = .failed
            result.generationError = (error as? ProviderError)?.errorDescription
                ?? (error as? OpenAIStreamError)?.errorDescription
                ?? "The provider could not complete this request."
            if plan {
                handleChatGPTError(error)
                planErrorDiagnostics = planDiagnostics?.summary
            }
        }
        if let storageError { report(storageError) }
        await finishReply(result, media: media, in: conversation.id)
    }

    private func finishReply(_ message: Message, media: ReplyMedia, in id: UUID) async {
        // Don't checkpoint a terminal status until the bytes and their metadata are durable.
        flushPartial = nil
        var result = message
        result.metadata.removeValue(forKey: "creatingMedia")
        response.update(result.text)
        do {
            result = try await repository.saveReply(result, in: id, media: result.status == .complete ? media : ReplyMedia())
        } catch {
            if error is CancellationError {
                result.status = .stopped
            } else {
                result.status = .failed
                result.generationError = media.exceedsLimit ? WorkspaceError.fileTooLarge.localizedDescription : "Could not save this response."
            }
            do { try repository.saveMessage(result, in: id) }
            catch { report(error) }
        }
        if activeConversation?.id == id, let index = messages.firstIndex(where: { $0.id == result.id }) {
            messages[index] = result
        }
    }

    private func chatInstructions(_ conversation: Conversation) -> [String] {
        [
            projects.first(where: { $0.id == conversation.projectID })?.instructions ?? "",
            systemPromptPresets.first { $0.id == conversation.settings.systemPromptPresetID }?.prompt ?? "",
            conversation.settings.instructions
        ]
    }

    func vpsInstructions(for conversation: Conversation) -> String {
        chatInstructions(conversation)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    private func buildRequest(
        model: AIModel, conversation: Conversation, input: String, history: [Message], staged: [StagedImage],
        stagedFiles: [ProviderInputFile] = []
    ) throws -> ChatRequest {
        var instructions = chatInstructions(conversation)
        if !model.isImageGenerationModel { instructions.append(ChatPlot.guidance(input)) }
        var turns: [ChatRequest.Turn] = []
        var imageBytes = staged.reduce(0) { $0 + $1.data.count }
        guard imageBytes <= ImagePreparation.maximumRequestImages else { throw WorkspaceError.fileTooLarge }
        for message in history {
            if message.role == .system {
                instructions.append(message.text)
                continue
            }
            var attachments: [Data] = []
            // Generated output is local to this reply, never another provider's JPEG input.
            for attachment in message.attachments where message.role == .user && attachment.isImage {
                imageBytes += attachment.bytes
                guard imageBytes <= ImagePreparation.maximumRequestImages else { throw WorkspaceError.fileTooLarge }
                attachments.append(try Data(contentsOf: repository.url(for: attachment)))
            }
            if !message.text.isEmpty || !attachments.isEmpty {
                turns.append(.init(role: message.role, text: message.text, images: attachments))
            }
        }
        turns.append(.init(role: .user, text: input, images: staged.map(\.data), files: stagedFiles))
        return ChatRequest(
            model: model,
            instructions: instructions.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n"),
            turns: turns,
            maximumOutput: min(max(16, conversation.settings.maximumOutput), model.outputLimit ?? 32768)
        )
    }

    private func refresh() throws {
        conversations = try repository.conversations()
        projects = try repository.projects()
        if let id = activeConversation?.id {
            activeConversation = conversations.first { $0.id == id }
        }
    }

    private func modelID(for provider: ProviderID, preferred: String) -> String {
        let catalog = catalog(for: provider)
        return catalog.first(where: { $0.id == preferred })?.id
            ?? catalog.first(where: { !$0.isImageGenerationModel })?.id ?? ""
    }

    private func clearSentDraft() {
        pendingDraftSave?.cancel()
        pendingDraftSave = nil
        repository.removeDraft(for: activeConversation?.id ?? draftProject)
        restoringDraft = true
        draft = ""
        images = []
        documents = []
        providerFiles = []
        textFiles = []
        generateFiles = false
        restoringDraft = false
    }

    private func scheduleDraftSave() {
        guard draftPersistenceReady, !restoringDraft else { return }
        pendingDraftSave?.cancel()
        pendingDraftSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.persistDraft()
        }
    }

    @discardableResult
    private func persistDraft() -> Bool {
        guard draftPersistenceReady, !restoringDraft else { return true }
        do {
            pendingDraftSave?.cancel()
            pendingDraftSave = nil
            let id = activeConversation?.id ?? draftProject
            if draft.isEmpty && images.isEmpty { repository.removeDraft(for: id) }
            else { try repository.saveDraft(draft, images: images, for: id) }
            return true
        } catch { report(error); return false }
    }

    private func rememberConversation(_ id: UUID?) {
        let project = id == nil ? draftProject : nil
        guard preferences.lastConversationID != id || preferences.lastDraftProject != project else { return }
        var updated = preferences
        updated.lastConversationID = id
        updated.lastDraftProject = project
        do {
            try repository.save(updated)
            preferences = updated
        } catch { report(error) }
    }

    private func makeTitle(_ input: String) -> String {
        let words = input.split(whereSeparator: \.isWhitespace).prefix(9).joined(separator: " ")
        return words.isEmpty ? "Image conversation" : String(words.prefix(66))
    }
}

extension WorkspaceModel {
    func savedCustomSecrets(_ config: CustomProvider) throws -> CustomProviderSecrets? {
        guard let id = config.credentialID else { return nil }
        return try customCredentials.customSecrets(id)
    }

    func saveCustomProvider(_ config: CustomProvider, secrets: CustomProviderSecrets) throws {
        var value = try config.validated()
        let secrets = try secrets.validated()
        let old = customProviders.first { $0.id == value.id }
        let oldSecrets = try old.flatMap { try savedCustomSecrets($0) }
        let changedSecrets = oldSecrets != secrets || old?.baseURL != value.baseURL
        let credentialID = changedSecrets ? UUID() : old?.credentialID ?? UUID()
        if changedSecrets { try customCredentials.saveCustomSecrets(secrets, id: credentialID) }
        value.credentialID = credentialID
        var updated = customProviders
        if let index = updated.firstIndex(where: { $0.id == value.id }) { updated[index] = value }
        else { updated.append(value) }
        do { try repository.saveCustomProviders(updated) }
        catch {
            if changedSecrets { try? customCredentials.removeCustomSecrets(credentialID) }
            throw error
        }
        customProviders = updated
        if let oldID = old?.credentialID, oldID != credentialID { try customCredentials.removeCustomSecrets(oldID) }
    }

    func toggleCustomProvider(_ id: UUID) throws {
        var updated = customProviders
        guard let index = updated.firstIndex(where: { $0.id == id }) else { return }
        updated[index].enabled.toggle()
        try repository.saveCustomProviders(updated)
        customProviders = updated
    }

    func deleteCustomProvider(_ id: UUID) throws {
        guard let value = customProviders.first(where: { $0.id == id }) else { return }
        let remaining = customProviders.filter { $0.id != id }
        if let credentialID = value.credentialID { try customCredentials.removeCustomSecrets(credentialID) }
        try repository.saveCustomProviders(remaining)
        customProviders = remaining
    }

    func testCustomProvider(_ config: CustomProvider, secrets: CustomProviderSecrets, generation: Bool) async throws -> [AIModel] {
        let value = try config.validated(requireModels: generation)
        let secrets = try secrets.validated()
        let adapter = customAdapter(value, secrets)
        if !generation { return try await adapter.availableModels(secrets.key) }
        guard let selected = value.models.first(where: { $0.id == value.defaultModel }) else { throw CustomProviderError.models }
        let request = ChatRequest(model: selected.choice, instructions: "", turns: [.init(role: .user, text: "Reply with OK.", images: [])], maximumOutput: 32)
        try await adapter.streamMessage(request, key: secrets.key) { _ in }
        return []
    }

    private func customAdapter(_ config: CustomProvider, _ secrets: CustomProviderSecrets) -> CustomChatProvider {
        CustomChatProvider(configuration: config, headers: secrets.headers, transport: customTransport)
    }

    var pendingHandoff: HandoffPresentation? {
        guard let conversation = activeConversation, let session = conversation.pendingHandoff, session.destination != .gemini else { return nil }
        return HandoffPresentation(conversationID: conversation.id, session: session)
    }

    func sendTextToVPS() {
        guard usesVPS, canSend else { return }
        sendToVPS(allowText: true)
    }

    private func sendToVPS(allowText: Bool = false) {
        do {
            guard let config = try VPSConnection.load() else { throw VPSFailure.setup }
            let input = preparedDraftText
            if !allowText && draftProvider == .openAI && PlotImage.needsGenerator(draft) {
                chooseImageGenerator = true
                return
            }
            let documents = self.documents
            guard !input.isEmpty || !images.isEmpty || !documents.isEmpty else { return }
            guard documents.isEmpty || (canAttachVPSDocuments && VPSDocument.fits(documents, images: images.map(\.data))) else { throw VPSFailure.invalid }
            var chat = activeConversation ?? Conversation(title: draftTitle, provider: draftProvider,
                model: draftModel, projectID: draftProject, settings: conversationSettings, hybridRoute: .vps)
            chat.modified = Date()
            let user = userMessage(input: input, in: chat)
            var assistant = Message(role: .assistant, text: "", date: chat.modified.addingTimeInterval(0.001),
                                    status: .generating, provider: draftProvider, model: chat.model, hybridRoute: .vps)
            if !ChatPlot.guidance(draft).isEmpty && PlotImage.requested(draft) {
                assistant.metadata["plotPNG"] = "true"
                assistant.metadata["creatingMedia"] = "true"
            }
            let turn = ChatRequest.Turn(role: .user, text: input, images: images.map(\.data))
            try repository.saveTurn(chat, user: user, assistant: assistant, images: images)
            clearSentDraft()
            activeConversation = chat
            messages.append(contentsOf: [user, assistant])
            rememberConversation(chat.id)
            followVPS(VPSClient(config), chat: chat, assistant: assistant, turn: turn, documents: documents)
            try refresh()
        } catch { report(error) }
    }

    func canResumeVPS(_ id: UUID) -> Bool {
        guard generation == nil, activeConversation != nil, vpsConfigured,
              let last = messages.last, last.id == id else { return false }
        return last.role == .assistant && last.hybridRoute == .vps && last.status == .interrupted
    }

    func resumeVPS(messageID: UUID? = nil) {
        guard let chat = activeConversation, var last = messages.last,
              messageID == nil || messageID == last.id, canResumeVPS(last.id),
              let config = try? VPSConnection.load() else { return }
        last.status = .generating
        last.generationError = nil
        messages[messages.count - 1] = last
        followVPS(VPSClient(config), chat: chat, assistant: last, turn: nil)
    }

    private func followVPS(_ client: VPSClient, chat: Conversation, assistant: Message, turn: ChatRequest.Turn?, documents: [VPSDocument] = []) {
        activeGeneration = chat.id
        response.reset(for: assistant.id)
        var result = assistant
        flushPartial = {
            do { try self.repository.saveMessage(result, in: chat.id) }
            catch { self.report(error) }
        }
        generation = Task {
            defer { flushPartial = nil; generation = nil; activeGeneration = nil }
            var media = ReplyMedia()
            do {
                let finalText = try await client.run(id: assistant.id, conversation: chat, turn: turn,
                                                     instructions: [vpsInstructions(for: chat), ChatPlot.guidance(turn?.text ?? "")].filter { !$0.isEmpty }.joined(separator: "\n\n"), documents: documents, media: { media.append($0) }) { text in
                    guard text != result.text else { return }
                    result.text = text
                    self.response.update(text)
                    self.checkpoint()
                }
                result.text = finalText
                if assistant.metadata["plotPNG"] == "true" {
                    try PlotImage.attach(to: &media, text: finalText)
                }
                result.status = .complete
            } catch is CancellationError {
                result.status = .stopped
                Task { _ = try? await client.call("jobs/" + assistant.id.uuidString, method: "DELETE") }
            } catch {
                let failure = error as? VPSFailure
                let resumable = failure?.canCheckExistingTask == true
                result.status = resumable ? .interrupted : .failed
                result.generationError = error.localizedDescription
            }
            await finishReply(result, media: media, in: chat.id)
        }
    }

    private func startHandoff(_ destination: ExternalDestination) {
        let input = preparedDraftText
        guard !input.isEmpty else { return }
        do {
            if let pendingHandoff { displayedHandoff = pendingHandoff; return }
            var conversation = activeConversation ?? Conversation(title: draftTitle, provider: destination.provider,
                model: destination.rawValue, projectID: draftProject, settings: conversationSettings, hybridRoute: .official(destination))
            let session = PendingHandoff(destination: destination, prompt: input)
            conversation.modified = Date()
            conversation.pendingHandoff = session
            let prompt = userMessage(input: input, in: conversation)
            try repository.saveTurn(conversation, user: prompt, assistant: nil, images: images)
            clearSentDraft()
            activeConversation = conversation
            messages.append(prompt)
            displayedHandoff = HandoffPresentation(conversationID: conversation.id, session: session)
            rememberConversation(conversation.id)
            try refresh()
        } catch { report(error) }
    }

    func finishHandoff(_ presentation: HandoffPresentation, response: String?, model actualModel: String) throws {
        let destination = presentation.session.destination
        let name = actualModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let reply = try response.map { text in
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.utf8.count <= 1_000_000, name.utf8.count <= 240 else { throw HandoffError.invalidResponse }
            return Message(role: .assistant, text: text, provider: destination.provider,
                           model: name.isEmpty ? nil : name, hybridRoute: .official(destination))
        }
        try repository.finishHandoff(presentation.id, in: presentation.conversationID, response: reply)
        if displayedHandoff?.id == presentation.id { displayedHandoff = nil }
        if activeConversation?.id == presentation.conversationID {
            messages = try repository.messages(in: presentation.conversationID)
        }
        try refresh()
    }
}

@MainActor
final class LiveResponse: ObservableObject {
    @Published private(set) var visibleText = ""
    let snapshots = CurrentValueSubject<String, Never>("")

    private(set) var messageID: UUID?

    func reset(for id: UUID) {
        messageID = id
        update("")
    }
    func update(_ text: String) {
        if visibleText != text {
            visibleText = text
            snapshots.send(text)
        }
    }
}
