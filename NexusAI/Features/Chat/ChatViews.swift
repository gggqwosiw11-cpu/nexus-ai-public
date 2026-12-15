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
                                message: message, url: model.repository.url,
                                availableWidth: max(0, viewport.size.width - style.gutter * 2),
                                response: model.response,
                                isGenerating: model.activeGeneration == model.activeConversation?.id && message.status == .generating,
                                checkVPSTask: model.canResumeVPS(message.id) ? {
                                    model.resumeVPS(messageID: message.id)
                                } : nil,
                                mediaLayoutChanged: {
                                    guard following, message.id == model.messages.last?.id else { return }
                                    DispatchQueue.main.async { if following { reader.scrollTo("end", anchor: .bottom) } }
                                }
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
    let message: Message
    let url: (Attachment) -> URL
    let availableWidth: CGFloat
    let response: LiveResponse
    let isGenerating: Bool
    let checkVPSTask: (() -> Void)?
    let mediaLayoutChanged: () -> Void
    @Environment(\.workspaceStyle) private var style
    @ScaledMetric(relativeTo: .body) private var markdownScale: CGFloat = 1
    @State private var preview: Attachment?
    @State private var imagePreview: Attachment?

    var body: some View {
        Group {
            if message.role == .user { userContent }
            else { messageContent.padding(style.metric(4)).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .accessibilityActions {
            if !message.displayText.isEmpty {
                Button("Copy message") { UIPasteboard.general.string = message.displayText }
            }
        }
        .sheet(item: $preview) { item in
            MessageMediaViewer(item: item, source: url(item))
        }
        .fullScreenCover(item: $imagePreview) { item in
            MessageMediaViewer(item: item, source: url(item))
        }
    }

    private var userContent: some View {
        let inset = max(6, style.metric(9))
        let radius = max(10, style.metric(15))
        let photoWidth = max(1, min(480, availableWidth) - style.metric(24) - inset * 2)
        return HStack(alignment: .bottom, spacing: 0) {
            Spacer(minLength: style.metric(24))
            VStack(alignment: .leading, spacing: max(5, style.metric(7))) {
                if !message.attachments.isEmpty {
                    UserMessageAttachments(attachments: message.attachments, availableWidth: photoWidth, url: url) {
                        imagePreview = $0
                    }
                }
                ForEach(message.sentFiles ?? []) { file in
                    ChatFileCard(name: file.name, bytes: file.bytes)
                        .frame(width: min(photoWidth, 264))
                        .accessibilityIdentifier("messageFileCard")
                }
                if !message.displayText.isEmpty {
                    Text(message.displayText).workspaceFont(.body).lineSpacing(style.metric(3))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .padding(inset)
            .background { GlassCardSurface(radius: radius, selected: true) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("You")
            .accessibilityIdentifier("userMessageBubble")
        }
        .frame(maxWidth: 480, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var messageContent: some View {
        VStack(alignment: .leading, spacing: style.metric(9)) {
            Text(message.role == .system ? "System" : "Assistant")
                .workspaceFont(.caption, weight: .semibold)
                .foregroundStyle(style.secondary)
            if isGenerating {
                LiveMessage(response: response, creatingMedia: message.metadata["creatingMedia"] == "true")
            } else if !message.text.isEmpty {
                if message.role == .assistant {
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
            if !message.attachments.isEmpty { attachmentsView }
            if !isGenerating && message.status != .complete {
                VStack(alignment: .leading, spacing: style.metric(4)) {
                    Text(statusTitle).workspaceFont(.caption, weight: .semibold)
                    if let error = message.generationError {
                        Text(error).workspaceFont(.footnote).textSelection(.enabled)
                            .accessibilityIdentifier("messageError")
                    }
                    if let checkVPSTask {
                        GlassButton(title: "Check VPS task", symbol: "arrow.clockwise", action: checkVPSTask)
                            .accessibilityIdentifier("checkVPSTask")
                    }
                }
                .foregroundStyle(style.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var attachmentsView: some View {
        VStack(alignment: .leading, spacing: style.metric(8)) {
            ForEach(message.attachments) { item in
                if item.isImage {
                    Button { imagePreview = item } label: {
                        MessageImageThumbnail(url: url(item), maxWidth: max(1, availableWidth - style.metric(8)),
                                              maxHeight: style.metric(420), onReady: mediaLayoutChanged)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(GlassPress())
                    .accessibilityLabel(Text(item.name))
                    .accessibilityHint("Opens full-screen image viewer")
                    .accessibilityIdentifier("generatedImage")
                } else {
                    ChatFileCard(name: item.name, bytes: item.bytes, open: { preview = item })
                        .frame(width: max(1, min(availableWidth - style.metric(8), 320)))
                        .accessibilityIdentifier("generatedFileCard")
                }
            }
        }
    }

    private var statusTitle: LocalizedStringKey {
        switch message.status {
        case .stopped: return "Stopped"
        case .failed: return "Generation failed"
        case .interrupted, .generating: return "Interrupted"
        case .complete: return ""
        }
    }

}

private struct LiveMessage: View {
    @ObservedObject var response: LiveResponse
    let creatingMedia: Bool
    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var markdownScale: CGFloat = 1

    var body: some View {
        if response.visibleText.isEmpty {
            HStack(spacing: 9) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(creatingMedia ? "Generating attachment" : "Waiting for response")
                    .workspaceFont(.caption).foregroundStyle(style.secondary)
            }
        } else {
            StreamedMarkdownView(
                source: MarkdownUpdates(snapshots: response.snapshots),
                config: workspaceMarkdown(style, textScale: markdownScale, animate: !reduceMotion)
            )
                .id(style.dark)
                .safeMessageLinks()
                .frame(maxWidth: .infinity, alignment: .leading)
            if creatingMedia {
                ProgressView("Generating attachment")
                    .controlSize(.small)
                    .workspaceFont(.caption)
                    .foregroundStyle(style.secondary)
            }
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
