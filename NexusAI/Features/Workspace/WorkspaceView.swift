import SwiftUI
import UIKit

struct WorkspaceView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var showDrawer = false
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.34, dampingFraction: 0.88)))
    private var drawerDragOffset: CGFloat? = nil
    @State private var sheet: WorkspaceSheet?
    @State private var showComposerScale = false
    @State private var attachmentPanelDraft: UUID?
    @State private var attachmentSource: AttachmentSource?
    @FocusState private var composerFocused: Bool
    @AccessibilityFocusState private var voiceOverFocus: WorkspaceFocus?
    @Environment(\.dynamicTypeSize) private var textSize
    private var drawerFraction: CGFloat { textSize.isAccessibilitySize ? 0.84 : 0.56 }
    private var drawerProgress: CGFloat {
        min(max((drawerDragOffset ?? (showDrawer ? 1 : 0)), 0), 1)
    }

    private enum WorkspaceFocus: Hashable { case toolbar, drawer }

    private enum WorkspaceSheet: String, Identifiable {
        case settings, models, generation
        var id: String { rawValue }
    }

    private var colorScheme: ColorScheme? {
        switch model.preferences.appearance {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }

    private var style: WorkspaceStyle {
        WorkspaceStyle(dark: (colorScheme ?? systemScheme) == .dark, scale: CGFloat(model.preferences.effectiveInterfaceScale) / 100)
    }

    var body: some View {
        GeometryReader { geometry in
            let drawerWidth = geometry.size.width * drawerFraction
            ZStack(alignment: .leading) {
                GlassDrawer(model: model, isOpen: showDrawer, close: { toggleDrawer(false) }, settings: {
                    toggleDrawer(false)
                    sheet = .settings
                })
                .frame(width: drawerWidth)
                .offset(x: drawerWidth * (drawerProgress - 1))
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(drawerProgress > 0 ? .isModal : [])
                .accessibilityAction(.escape) { toggleDrawer(false) }
                .accessibilityFocused($voiceOverFocus, equals: .drawer)
                .accessibilityIdentifier("workspaceDrawer")
                .accessibilityHidden(drawerProgress == 0)
                .allowsHitTesting(drawerProgress > 0)

                chatLayout
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .offset(x: drawerWidth * drawerProgress)
                    .accessibilityHidden(showDrawer || drawerDragOffset != nil || attachmentPanelDraft != nil)
                    .allowsHitTesting(!showDrawer && attachmentPanelDraft == nil)

                if showDrawer {
                    Button { toggleDrawer(false) } label: {
                        Rectangle().fill(.black.opacity(0.001))
                            .frame(width: geometry.size.width - drawerWidth, height: geometry.size.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: geometry.size.width - drawerWidth, height: geometry.size.height, alignment: .leading)
                    .offset(x: drawerWidth)
                    .accessibilityLabel("Dismiss workspace")
                    .accessibilityIdentifier("workspaceScrim")
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .clipped()
            .coordinateSpace(name: "workspaceViewport")
            .simultaneousGesture(drawerGesture(width: drawerWidth))
            // The viewport clips the sliding chat horizontally and to its safe-area
            // layout. Keep both the drawer and attachment sheet glass outside it.
            .background(alignment: .leading) {
                GlassDrawerBackdrop()
                    .frame(width: drawerWidth)
                    .ignoresSafeArea(.container, edges: .vertical)
                    .offset(x: drawerWidth * (drawerProgress - 1))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay {
                if let draft = attachmentPanelDraft {
                    AttachmentOverlayView(
                        limit: ImagePreparation.maximumCount - model.images.count,
                        canGenerateFiles: model.canGenerateFiles && model.activeGeneration == nil,
                        generateFiles: model.generateFiles,
                        close: { attachmentPanelDraft = nil },
                        open: { source in
                            attachmentPanelDraft = nil
                            if model.draftSessionID == draft { attachmentSource = source }
                        },
                        finished: { images in
                            guard model.draftSessionID == draft else { return }
                            for image in images { model.addImage(image) }
                            attachmentPanelDraft = nil
                        }
                    )
                }
            }
        }
        .animation(reduceMotion ? nil : GlassTokens.panelMotion, value: attachmentPanelDraft != nil)
        .transaction { if reduceMotion { $0.animation = nil } }
        .background {
            GlassBackground()
                .overlay {
                    if style.dark {
                        LinearGradient(stops: [
                            .init(color: .black.opacity(0.34), location: 0),
                            .init(color: .black.opacity(0.42), location: 0.23),
                            .init(color: .clear, location: 0.48)
                        ], startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
        }
        .foregroundStyle(style.text)
        .tint(style.text)
        .confirmationDialog("ChatGPT · VPS возвращает только текст", isPresented: $model.chooseImageGenerator, titleVisibility: .visible) {
            Button("Переключить чат на Gemini · VPS") {
                model.selectModel(provider: .gemini, id: "auto", route: .vps)
            }
            Button("Выбрать модель через API") { sheet = .models }
            Button("Отправить как текст") { model.sendTextToVPS() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Выберите Gemini · VPS или API → Create or edit images. Черновик сохранён. После смены модели нажмите «Отправить». API оплачивается отдельно.")
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .settings: SettingsView(model: model)
            case .models: ModelSelector(model: model)
            case .generation: ConversationSettingsSheet(model: model)
            }
        }
        .sheet(item: $model.displayedHandoff) { ExternalHandoffView(model: model, presentation: $0) }
        .environment(\.workspaceStyle, style)
        .environment(\.colorScheme, colorScheme ?? systemScheme)
        .environment(\.locale, model.preferences.language == "system" ? .current : Locale(identifier: model.preferences.language))
        .preferredColorScheme(colorScheme)
        .workspaceErrors(model, enabled: sheet == nil && model.displayedHandoff == nil)
        .onChange(of: composerFocused) { if !$0 { showComposerScale = false } }
        .onChange(of: showDrawer) { isOpen in
            if isOpen { voiceOverFocus = .drawer }
            else { voiceOverFocus = .toolbar }
        }
        .onChange(of: model.draftSessionID) { _ in
            model.agentEnabled = false
            composerFocused = false
            attachmentPanelDraft = nil
        }
        .onChange(of: model.displayedHandoff?.id) { if $0 != nil { composerFocused = false } }
        .task {
            if model.openAIBilling == .chatGPTPlan { await model.refreshChatGPTModels() }
        }
        .task(id: model.activeConversation?.id) { model.resumeVPS() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { model.checkpoint() } else { model.resumeVPS() }
        }
    }

    private var chatLayout: some View {
        VStack(spacing: 0) {
            VStack(spacing: style.metric(8)) {
                header
                if composerFocused && showComposerScale {
                    GlassPanel(material: .clear) {
                        InterfaceScaleControl(model: model).padding(.horizontal, style.metric(14)).padding(.top, style.metric(8))
                    }
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, style.metric(12))
            .padding(.top, style.metric(5))
            .padding(.bottom, style.metric(8))

            Group {
                if model.messages.isEmpty {
                    emptyState
                        .background { TranscriptKeyboardTarget(dismiss: dismissKeyboard) }
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                } else {
                    TranscriptView(model: model, dismissKeyboard: dismissKeyboard,
                                   obscured: sheet != nil || showDrawer || attachmentPanelDraft != nil || scenePhase != .active)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
            .animation(reduceMotion ? nil : GlassTokens.contentMotion, value: model.messages.isEmpty)

            if let step = model.agentStep, model.activeGeneration == model.activeConversation?.id {
                Text(step).workspaceFont(.caption).foregroundStyle(style.secondary)
            } else if model.agentEnabled && model.officialDestination == nil && !model.usesVPS && model.model?.isImageGenerationModel != true && !model.generateFiles {
                Text("Agent · Next message uses two model requests").workspaceFont(.caption).foregroundStyle(style.secondary)
            }
            GlassComposer(model: model, focused: $composerFocused, attachmentSource: $attachmentSource, openAttachments: {
                composerFocused = false
                attachmentPanelDraft = model.draftSessionID
            })
            .padding(.horizontal, style.metric(12))
            .padding(.top, style.metric(5))
            .padding(.bottom, style.metric(4))
            .layoutPriority(1)
            .opacity(attachmentPanelDraft == nil ? 1 : 0)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: style.metric(8)) {
            ZStack {
                GlassSurface(material: .frosted, radius: style.panelRadius, reflectionStrength: 0.86)
                Text(model.activeConversation?.title ?? "Nexus AI")
                    .workspaceFont(.headline, weight: .semibold)
                    .compactControlLabel()
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, headerActionReservation)
                    .accessibilityAddTraits(.isHeader)

                HStack(spacing: style.metric(4)) {
                    GlassIconButton(symbol: "line.3.horizontal", label: "Open workspace",
                                    visualDiameter: style.metric(30)) { toggleDrawer(true) }
                        .accessibilityIdentifier("openWorkspace")
                        .accessibilityFocused($voiceOverFocus, equals: .toolbar)
                    if composerFocused {
                        GlassIconButton(symbol: "textformat.size", label: "Interface Scale", filled: showComposerScale,
                                        visualDiameter: style.metric(30)) {
                            withAnimation(reduceMotion ? nil : GlassTokens.panelMotion) { showComposerScale.toggle() }
                        }
                        .accessibilityIdentifier("composerScale")
                    }
                    Spacer(minLength: 0)
                    GlassIconButton(symbol: "slider.horizontal.3", label: "Chat settings",
                                    visualDiameter: style.metric(30)) {
                        dismissKeyboard()
                        sheet = .generation
                    }
                    .accessibilityIdentifier("chatSettings")
                    GlassIconButton(symbol: "square.and.pencil", label: "New conversation",
                                    visualDiameter: style.metric(30)) { model.newConversation() }
                }
                .padding(style.metric(4))
            }
            .frame(height: max(style.metric(52), style.control + style.metric(8)))

            HStack {
                HeaderModelSelector(model: model) {
                    dismissKeyboard()
                    sheet = .models
                }
                Spacer(minLength: 0)
                if model.officialDestination == nil && !model.usesVPS && model.model?.isImageGenerationModel != true && !model.generateFiles {
                    GlassIconButton(symbol: "wand.and.stars", label: "Agent mode", filled: model.agentEnabled, quiet: true) {
                        model.agentEnabled.toggle()
                    }
                    .disabled(model.activeGeneration != nil)
                    .accessibilityAddTraits(model.agentEnabled ? .isSelected : [])
                    .accessibilityIdentifier("agentMode")
                }
            }
            .padding(.leading, style.metric(2))
        }
    }

    private var headerActionReservation: CGFloat { 2 * style.control + style.metric(12) }

    private var emptyState: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: style.metric(14)) {
                VStack(spacing: style.metric(14)) {
                    NexusMark(size: style.metric(50))
                        .frame(width: style.metric(82), height: style.metric(82))
                        .background { GlassSurface(material: .clear, radius: style.metric(20)) }
                    Text("Start a conversation")
                        .tracking(-0.6)
                        .workspaceFont(.title2, weight: .semibold)
                        .compactControlLabel()
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                }
                if model.usesVPS ? !model.vpsConfigured : !model.connectedKeys.contains(model.draftProvider) {
                    Button { sheet = .settings } label: {
                        Label("Connect a provider", systemImage: "link")
                            .workspaceFont(.subheadline, weight: .semibold)
                            .compactControlLabel()
                            .padding(.horizontal, style.metric(16))
                            .frame(minHeight: style.metric(34))
                            .background { GlassCardSurface(radius: style.metric(22)) }
                            .frame(minHeight: 44)
                            .contentShape(GlassContour(radius: 24))
                    }
                    .buttonStyle(GlassPress())
                    .accessibilityIdentifier("connectProvider")
                }
            }
            .padding(.vertical, 12)
            Text("Start a conversation").workspaceFont(.headline).multilineTextAlignment(.center)
        }
        .padding(.horizontal, style.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func dismissKeyboard() {
        if composerFocused { composerFocused = false }
    }

    private func drawerGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .named("workspaceViewport"))
            .updating($drawerDragOffset) { value, progress, transaction in
                guard attachmentPanelDraft == nil, sheet == nil, model.displayedHandoff == nil,
                      !reduceMotion,
                      abs(value.translation.width) > abs(value.translation.height) * 1.25 else { return }
                let openingFromEdge = !showDrawer && value.startLocation.x <= 24 && value.translation.width > 0
                let closingFromChat = showDrawer && value.startLocation.x >= width && value.translation.width < 0
                guard openingFromEdge || closingFromChat else { return }
                let base: CGFloat = showDrawer ? 1 : 0
                progress = min(max(base + value.translation.width / max(width, 1), 0), 1)
                transaction.animation = nil
            }
            .onEnded { value in
                guard attachmentPanelDraft == nil, sheet == nil, model.displayedHandoff == nil,
                      abs(value.translation.width) > abs(value.translation.height) * 1.25 else { return }
                let openingFromEdge = !showDrawer && value.startLocation.x <= 24 && value.translation.width > 0
                let closingFromChat = showDrawer && value.startLocation.x >= width && value.translation.width < 0
                guard openingFromEdge || closingFromChat else { return }
                let base: CGFloat = showDrawer ? 1 : 0
                let projected = base + value.predictedEndTranslation.width / max(width, 1)
                let velocity = value.predictedEndTranslation.width - value.translation.width
                let shouldOpen = showDrawer
                    ? projected > 0.55 || (velocity > 65 && value.translation.width < -24)
                    : projected > 0.42 || (velocity > 65 && value.translation.width > 24)
                guard shouldOpen != showDrawer else { return }
                toggleDrawer(shouldOpen)
            }
    }

    private func toggleDrawer(_ value: Bool) {
        guard showDrawer != value else { return }
        if value { composerFocused = false }
        withAnimation(reduceMotion ? nil : GlassTokens.drawerMotion) {
            showDrawer = value
        }
        if model.preferences.haptics { UISelectionFeedbackGenerator().selectionChanged() }
    }
}
