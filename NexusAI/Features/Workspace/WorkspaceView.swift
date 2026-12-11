import SwiftUI
import UIKit

struct WorkspaceView: View {
    @ObservedObject var model: WorkspaceModel
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @State private var showDrawer = false
    @State private var sheet: WorkspaceSheet?
    @State private var showComposerScale = false
    @State private var attachmentPanelDraft: UUID?
    @State private var attachmentSource: AttachmentSource?
    @FocusState private var composerFocused: Bool
    @AccessibilityFocusState private var voiceOverFocus: WorkspaceFocus?
    @Environment(\.dynamicTypeSize) private var textSize
    private var drawerFraction: CGFloat { textSize.isAccessibilitySize ? 0.84 : 0.56 }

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
        ZStack(alignment: .leading) {
            chatLayout
                .blur(radius: showDrawer && !reduceTransparency ? 0.6 : 0)
                .accessibilityHidden(showDrawer || attachmentPanelDraft != nil)
                .allowsHitTesting(!showDrawer && attachmentPanelDraft == nil)
            if !showDrawer && attachmentPanelDraft == nil {
                Color.clear
                    .frame(width: 14)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 24).onEnded {
                        if $0.translation.width > 40, abs($0.translation.height) < 70 { toggleDrawer(true) }
                    })
                    .accessibilityHidden(true)
            }
            if showDrawer {
                GeometryReader { geometry in
                    Button { toggleDrawer(false) } label: {
                        Rectangle().fill(.black.opacity(style.dark ? 0.38 : 0.19))
                            .frame(width: geometry.size.width * (1 - drawerFraction))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                            .ignoresSafeArea(edges: .vertical)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss workspace")
                    .accessibilityIdentifier("workspaceScrim")
                }
                .transition(reduceMotion ? .identity : .opacity)
                GeometryReader { geometry in
                    GlassDrawer(model: model, close: { toggleDrawer(false) }, settings: {
                        toggleDrawer(false)
                        sheet = .settings
                    })
                    .frame(width: geometry.size.width * drawerFraction)
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { toggleDrawer(false) }
                    .accessibilityFocused($voiceOverFocus, equals: .drawer)
                    .accessibilityIdentifier("workspaceDrawer")
                    .onAppear { voiceOverFocus = .drawer }
                }
                .transition(reduceMotion ? .identity : .move(edge: .leading))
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
        .animation(reduceMotion ? nil : GlassTokens.motion, value: attachmentPanelDraft != nil)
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
            }) {
                composerFocused = false
                sheet = .models
            }
            .padding(.horizontal, style.gutter)
            .padding(.top, style.metric(5))
            .padding(.bottom, style.metric(4))
            .opacity(attachmentPanelDraft == nil ? 1 : 0)
        }
    }

    private var header: some View {
        GlassNavigationBar(title: Text(model.activeConversation?.title ?? "Nexus AI")) {
            GlassIconButton(symbol: "sidebar.left", label: "Open workspace") { toggleDrawer(true) }
                .accessibilityIdentifier("openWorkspace")
                .accessibilityFocused($voiceOverFocus, equals: .toolbar)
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

    private func toggleDrawer(_ value: Bool) {
        composerFocused = false
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) { showDrawer = value }
        if !value { voiceOverFocus = .toolbar }
        if model.preferences.haptics { UISelectionFeedbackGenerator().selectionChanged() }
    }
}
