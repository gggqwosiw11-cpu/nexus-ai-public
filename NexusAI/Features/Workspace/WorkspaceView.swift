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
                    .frame(width: geometry.size.width, height: geometry.size.height)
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

                if let draft = attachmentPanelDraft {
                    AttachmentOverlayView(
                        limit: ImagePreparation.maximumCount - model.images.count,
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
                    .zIndex(1)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .clipped()
            .coordinateSpace(name: "workspaceViewport")
            .simultaneousGesture(drawerGesture(width: drawerWidth))
        }
        .animation(reduceMotion ? nil : GlassTokens.motion, value: attachmentPanelDraft != nil)
        .transaction { if reduceMotion { $0.animation = nil } }
        .background { GlassBackground() }
        .foregroundStyle(style.text)
        .tint(style.text)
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
            composerFocused = false
            attachmentPanelDraft = nil
        }
        .onChange(of: model.displayedHandoff?.id) { if $0 != nil { composerFocused = false } }
        .task {
            if model.openAIBilling == .chatGPTPlan { await model.refreshChatGPTModels() }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { model.checkpoint() }
        }
    }

    private var chatLayout: some View {
        VStack(spacing: 0) {
            VStack(spacing: style.metric(6)) {
                header
                if composerFocused && showComposerScale {
                    GlassPanel(material: .clear) {
                        InterfaceScaleControl(model: model).padding(.horizontal, style.metric(14)).padding(.top, style.metric(8))
                    }
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, style.gutter)
            .padding(.top, style.metric(5))
            .padding(.bottom, style.metric(8))

            Group {
                if model.messages.isEmpty {
                    emptyState.background { TranscriptKeyboardTarget(dismiss: dismissKeyboard) }
                } else {
                    TranscriptView(model: model, dismissKeyboard: dismissKeyboard)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            GlassComposer(model: model, focused: $composerFocused, attachmentSource: $attachmentSource, openAttachments: {
                composerFocused = false
                attachmentPanelDraft = model.draftSessionID
            })
            .padding(.horizontal, style.gutter)
            .padding(.top, style.metric(5))
            .padding(.bottom, style.metric(4))
            .opacity(attachmentPanelDraft == nil ? 1 : 0)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: style.metric(6)) {
            GlassNavigationBar(title: Text(model.activeConversation?.title ?? "Nexus AI")) {
                Color.clear.frame(width: style.control, height: style.control).accessibilityHidden(true)
            } trailing: {
                HStack(spacing: style.metric(5)) {
                    if composerFocused {
                        GlassIconButton(symbol: "textformat.size", label: "Interface Scale", filled: showComposerScale) {
                            withAnimation(reduceMotion ? nil : GlassTokens.motion) { showComposerScale.toggle() }
                        }
                        .accessibilityIdentifier("composerScale")
                    }
                    GlassIconButton(symbol: "slider.horizontal.3", label: "Chat settings") {
                        composerFocused = false
                        sheet = .generation
                    }
                    .accessibilityIdentifier("chatSettings")
                    GlassIconButton(symbol: "square.and.pencil", label: "New conversation") { model.newConversation() }
                }
            }

            HStack(spacing: style.metric(4)) {
                GlassIconButton(symbol: "sidebar.left", label: "Open workspace") { toggleDrawer(true) }
                    .accessibilityIdentifier("openWorkspace")
                    .accessibilityFocused($voiceOverFocus, equals: .toolbar)
                HeaderModelSelector(model: model) {
                    dismissKeyboard()
                    sheet = .models
                }
                .frame(maxWidth: 250, alignment: .leading)
            }
        }
    }

    private var emptyState: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 18) {
                VStack(spacing: 19) {
                    GlassPanel(material: .clear, radius: style.panelRadius) {
                        NexusMark(size: 48)
                            .frame(width: 87, height: 87)
                    }
                    Text("Start a conversation")
                        .tracking(-0.9)
                        .workspaceFont(.largeTitle, weight: .medium)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                }
                if !model.connectedKeys.contains(model.draftProvider) {
                    GlassButton(title: "Connect a provider", symbol: "link") { sheet = .settings }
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
        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.88)) {
            showDrawer = value
        }
        if model.preferences.haptics { UISelectionFeedbackGenerator().selectionChanged() }
    }
}
