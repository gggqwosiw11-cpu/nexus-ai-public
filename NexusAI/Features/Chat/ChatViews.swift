import Combine
import SwiftUI
import SwiftStreamingMarkdown
import UIKit

struct TranscriptView: View {
    @ObservedObject var model: WorkspaceModel
    let dismissKeyboard: () -> Void
    @Environment(\.workspaceStyle) private var style
    @State private var following = true
    @State private var viewportHeight: CGFloat = 0

    var body: some View {
        ScrollViewReader { reader in
            GeometryReader { viewport in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: style.metric(16)) {
                        ForEach(model.messages) { message in
                            MessageView(
                                model: model, message: message, url: model.repository.url,
                                availableWidth: max(0, viewport.size.width - style.gutter * 2),
                                response: model.response,
                                isGenerating: model.activeGeneration == model.activeConversation?.id && message.status == .generating
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let reply = model.retryablePhotoReply {
                            GlassButton(title: "Retry photo message", symbol: "arrow.clockwise") {
                                model.send(retryingPhotoReply: reply)
                            }
                        }
                        Color.clear.frame(height: 1)
                            .id("end")
                            .background {
                                GeometryReader { geometry in
                                    Color.clear.preference(key: TranscriptEnd.self, value: geometry.frame(in: .named("transcript")).maxY)
                                }
                            }
                    }
                    .frame(width: max(0, viewport.size.width - style.gutter * 2), alignment: .leading)
                    .padding(.horizontal, style.gutter)
                    .padding(.top, style.metric(14))
                    .padding(.bottom, style.metric(5))
                    .frame(minHeight: viewport.size.height, alignment: .top)
                    .background { TranscriptKeyboardTarget(dismiss: dismissKeyboard) }
                }
                .coordinateSpace(name: "transcript")
                .accessibilityIdentifier("transcriptViewport")
                .background {
                    GeometryReader { geometry in
                        Color.clear
                            .onAppear { viewportHeight = geometry.size.height; reader.scrollTo("end", anchor: .bottom) }
                            .onChange(of: geometry.size.height) { height in
                                viewportHeight = height
                                if following { reader.scrollTo("end", anchor: .bottom) }
                            }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { value in
                    if value.translation.height > 15 { following = false }
                })
                .onPreferenceChange(TranscriptEnd.self) { offset in
                    if let offset, offset <= viewportHeight + 20 { following = true }
                }
                .onReceive(model.response.$visibleText) { _ in
                    if following && model.activeGeneration == model.activeConversation?.id {
                        DispatchQueue.main.async { if following { reader.scrollTo("end", anchor: .bottom) } }
                    }
                }
                .onChange(of: model.messages.count) { _ in
                    if following {
                        DispatchQueue.main.async { reader.scrollTo("end", anchor: .bottom) }
                    }
                }
                .onChange(of: model.activeGeneration) { _ in
                    if following {
                        DispatchQueue.main.async { if following { reader.scrollTo("end", anchor: .bottom) } }
                    }
                }
                .onChange(of: model.activeConversation?.id) { _ in
                    following = true
                    DispatchQueue.main.async { reader.scrollTo("end", anchor: .bottom) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !following {
                        GlassIconButton(symbol: "arrow.down", label: "Jump to latest message") {
                            following = true
                            reader.scrollTo("end", anchor: .bottom)
                        }
                        .background { GlassSurface(material: .clear, radius: style.control / 2) }
                        .padding(12)
                    }
                }
            }
        }
    }
}

struct TranscriptKeyboardTarget: View {
    let dismiss: () -> Void

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(perform: dismiss)
            .accessibilityHidden(true)
    }
}

private struct TranscriptEnd: PreferenceKey {
    static var defaultValue: CGFloat? { nil }
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

private struct MessageView: View {
    let model: WorkspaceModel
    @State private var artifact: Artifact?
    let message: Message
    let url: (Attachment) -> URL
    let availableWidth: CGFloat
    let response: LiveResponse
    let isGenerating: Bool
    @Environment(\.workspaceStyle) private var style
    @ScaledMetric(relativeTo: .body) private var markdownScale: CGFloat = 1
    @State private var preview: Attachment?
    @State private var showActions = false

    var body: some View {
        Group {
            if message.role == .user { userContent }
            else { messageContent.padding(style.metric(4)).frame(maxWidth: .infinity, alignment: .leading) }
        }
            .accessibilityAction(named: Text("Copy message")) { copyMessage() }
            .fullScreenCover(item: $artifact) { ArtifactEditor(item: $0, model: model) }
            .sheet(isPresented: $showActions) {
                GlassContextMenu(title: Text("Message options")) {
                    if !message.text.isEmpty {
                        GlassActionRow(title: "Copy message", symbol: "doc.on.doc") {
                            copyMessage()
                            showActions = false
                        }
                    }
                    if message.provider != nil {
                        if !message.text.isEmpty { GlassDivider() }
                        VStack(alignment: .leading, spacing: style.metric(4)) {
                            Text(providerName).workspaceFont(.subheadline, weight: .semibold)
                            if let model = message.model { Text(model).workspaceFont(.caption, design: .monospaced) }
                            if let routeLabel { routeLabel.workspaceFont(.caption) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(style.secondary)
                        .padding(.vertical, style.metric(9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .sheet(item: $preview) { item in
                GlassSheet(title: Text(item.name)) {
                    attachmentImage(item)
                        .padding(style.gutter)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
    }

    private var userContent: some View {
        let inset = max(6, style.metric(9))
        let radius = max(10, style.metric(15))
        let photoWidth = max(1, min(480, availableWidth) - style.control - style.metric(28) - inset * 2)
        return HStack(alignment: .bottom, spacing: style.metric(4)) {
            Spacer(minLength: style.metric(24))
            VStack(alignment: .leading, spacing: max(5, style.metric(7))) {
                if !message.attachments.isEmpty {
                    UserMessageAttachments(attachments: message.attachments, availableWidth: photoWidth, url: url) {
                        preview = $0
                    }
                }
                if !message.text.isEmpty {
                    Text(message.text).workspaceFont(.body).lineSpacing(style.metric(3))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(inset)
            .background { GlassCardSurface(radius: radius, selected: true) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("You")
            .accessibilityIdentifier("userMessageBubble")
            GlassIconButton(symbol: "ellipsis", label: "Message options", quiet: true) { showActions = true }
        }
        .frame(maxWidth: 480, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var messageContent: some View {
        VStack(alignment: .leading, spacing: style.metric(9)) {
            HStack(spacing: style.metric(7)) {
                Text(message.role == .system ? "System" : "Assistant")
                    .workspaceFont(.caption, weight: .semibold)
                    .foregroundStyle(style.secondary)
                Spacer(minLength: 0)
                if !isGenerating && (!message.text.isEmpty || message.provider != nil) {
                    GlassIconButton(symbol: "ellipsis", label: "Message options", quiet: true) { showActions = true }
                        .accessibilityIdentifier("assistantMessageOptions")
                }
            }
            if !message.attachments.isEmpty { attachmentsView }
            if isGenerating {
                LiveMessage(response: response)
            } else if !message.text.isEmpty {
                if message.role == .assistant {
                    if let chat = model.activeConversation {
                        ForEach(Artifact.extract(message, in: chat)) { item in
                            Button { artifact = item } label: {
                                Label("Open \(item.label) · \(item.index + 1)", systemImage: item.kind.symbol)
                                    .workspaceFont(.subheadline, weight: .medium)
                                    .padding(.horizontal, 12).frame(minHeight: 44)
                                    .background { GlassCardSurface(selected: false) }
                            }.buttonStyle(GlassPress())
                        }
                    }
                    MarkdownView(text: message.text, config: workspaceMarkdown(style, textScale: markdownScale))
                        .id(style.dark)
                        .safeMessageLinks()
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(message.text).workspaceFont(.body).lineSpacing(style.metric(3))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !isGenerating && message.status != .complete {
                VStack(alignment: .leading, spacing: style.metric(4)) {
                    Text(statusTitle).workspaceFont(.caption, weight: .semibold)
                    if let error = message.generationError {
                        Text(error).workspaceFont(.footnote).textSelection(.enabled)
                            .accessibilityIdentifier("messageError")
                    }
                }
                .foregroundStyle(style.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var attachmentsView: some View {
        ScrollView(.horizontal) {
            HStack {
                ForEach(message.attachments) { item in
                    Button { preview = item } label: {
                        attachmentImage(item).frame(width: style.metric(92), height: style.metric(74))
                            .background(style.elevated)
                            .clipShape(GlassContour(radius: style.controlRadius))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(item.name))
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var providerName: String {
        if case .official(let destination) = message.hybridRoute { return destination.name }
        if let name = message.providerName { return name }
        switch message.provider {
        case .openAI: return "ChatGPT"
        case .anthropic: return "Claude"
        case .gemini: return "Gemini"
        case nil: return "Assistant"
        }
    }

    private var routeLabel: Text? {
        guard message.role == .assistant || message.provider != nil else { return nil }
        switch message.hybridRoute {
        case .official: return message.role == .assistant ? Text("Externally generated · Official App") : Text("Official App")
        case .custom: return Text("Custom API · API billing")
        case .vps:
            let provider = message.provider == .openAI ? "ChatGPT" : "Gemini"
            return Text("\(provider) · VPS")
        case nil:
            if message.provider == .openAI { return message.openAIBilling == .chatGPTPlan ? Text("ChatGPT plan") : Text("ChatGPT · API") }
            return message.provider == nil ? nil : Text("Native API · API billing")
        }
    }

    private func copyMessage() {
        if !message.text.isEmpty { UIPasteboard.general.string = message.text }
    }

    private var statusTitle: LocalizedStringKey {
        switch message.status {
        case .stopped: return "Stopped"
        case .failed: return "Generation failed"
        case .interrupted, .generating: return "Interrupted"
        case .complete: return ""
        }
    }

    @ViewBuilder
    private func attachmentImage(_ item: Attachment) -> some View {
        if let image = UIImage(contentsOfFile: url(item).path) {
            Image(uiImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: "photo.badge.exclamationmark")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(style.elevated)
                .accessibilityLabel("Image unavailable")
        }
    }
}

private struct LiveMessage: View {
    @ObservedObject var response: LiveResponse
    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var markdownScale: CGFloat = 1

    var body: some View {
        if response.visibleText.isEmpty {
            HStack(spacing: 9) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text("Waiting for response").workspaceFont(.caption).foregroundStyle(style.secondary)
            }
        } else {
            StreamedMarkdownView(
                source: MarkdownUpdates(snapshots: response.snapshots),
                config: workspaceMarkdown(style, textScale: markdownScale, animate: !reduceMotion)
            )
                .id(style.dark)
                .safeMessageLinks()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

func workspaceMarkdown(_ style: WorkspaceStyle, textScale: CGFloat, animate: Bool = false) -> MarkdownRenderConfig {
    func metric(_ value: CGFloat) -> CGFloat { style.metric(value) * textScale }
    func font(_ value: UIFont) -> UIFont {
        value.withSize(style.textSize(value.pointSize, minimum: 13) * textScale)
    }
    func fonts(_ value: TextFonts) -> TextFonts {
        TextFonts(normal: font(value.normal), italic: value.italic.map(font), bold: value.bold.map(font),
                  boldItalic: value.boldItalic.map(font), preferredLetterSpacing: value.preferredLetterSpacing.map(metric),
                  preferredLineHeight: value.preferredLineHeight.map(metric))
    }
    func textStyle(_ value: MarkdownRenderConfig.MarkdownTextStyle) -> MarkdownRenderConfig.MarkdownTextStyle {
        // The renderer also uses the paragraph color for inline and display math attachments.
        .init(textFonts: fonts(value.textFonts), textColor: style.text)
    }
    let heading = MarkdownRenderConfig.defaultHeadingStyle
    let inline = MarkdownRenderConfig.defaultInlineStyle
    let table = MarkdownRenderConfig.defaultTableStyle
    let code = CodeBlockConfig.default
    let accent = style.linkText
    let divider = style.secondary.opacity(0.55)
    return MarkdownRenderConfig(
        shouldAnimateText: animate,
        blockQuoteStyle: textStyle(MarkdownRenderConfig.defaultBlockQuoteStyle),
        headingStyle: .init(h1Font: fonts(heading.h1Font), h2Font: fonts(heading.h2Font), h3Font: fonts(heading.h3Font),
                            h4Font: fonts(heading.h4Font), h5Font: fonts(heading.h5Font), h6Font: fonts(heading.h6Font),
                            textColor: style.text),
        orderedListStyle: textStyle(MarkdownRenderConfig.defaultOrderedListStyle),
        paragraphStyle: textStyle(MarkdownRenderConfig.defaultParagraphStyle),
        tableStyle: .init(textFonts: fonts(table.textFonts), headerTextColor: style.text,
                          regularTextColor: style.text, headerBackgroundColor: style.elevated,
                          borderColor: divider, actionButtonColor: accent),
        inlineStyle: .init(boldTextColor: style.text, linkTextFont: font(inline.linkTextFont), linkTextColor: accent,
                           linkUnderlineStyle: inline.linkUnderlineStyle, codeTextFont: font(inline.codeTextFont), codeTextColor: style.text,
                           codeBackgroundColor: style.elevated, codeUnderlineColor: style.secondary),
        codeBlockConfig: CodeBlockConfig(theme: .a11y, backgroundColor: style.panel, foregroundColor: style.text,
                                         codeTextFonts: fonts(code.codeTextFonts), chromeTextFonts: fonts(code.chromeTextFonts)),
        blockSpacing: style.metric(16),
        thematicBreakColor: divider
    )
}

private struct MarkdownUpdates: StreamedMarkdownSource {
    let snapshots: CurrentValueSubject<String, Never>

    var text: AsyncStream<String> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let subscription = snapshots.sink { continuation.yield($0) }
            continuation.onTermination = { _ in subscription.cancel() }
        }
    }
}

extension View {
    func safeMessageLinks() -> some View {
        environment(\.openURL, OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return .discarded }
            return .systemAction
        })
    }
}
