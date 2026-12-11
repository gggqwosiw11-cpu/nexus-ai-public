import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum AttachmentSource: Equatable { case photos, camera, files }

struct GlassComposer: View {
    @ObservedObject var model: WorkspaceModel
    var focused: FocusState<Bool>.Binding
    @Binding var attachmentSource: AttachmentSource?
    let openAttachments: () -> Void
    let chooseModel: () -> Void
    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var autoSendCapture = false
    @State private var loadingPhotos = false
    @State private var selectedImage: StagedImage?
    @State private var showFiles = false
    @State private var attachmentDraft: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: style.metric(4)) {
            inputSurface
            if let pending = model.pendingHandoff {
                GlassActionRow(title: "Resume official app session", symbol: "arrow.uturn.backward") { model.displayedHandoff = pending }
                    .lineLimit(1)
                    .padding(.horizontal, style.metric(12))
            }
        }
        .padding(.bottom, style.metric(4))
        .background {
            GlassSurface(material: .clear, radius: style.panelRadius,
                         reflectionStrength: focused.wrappedValue ? 0.70 : 0.42)
                .animation(reduceMotion ? nil : GlassTokens.motion, value: focused.wrappedValue)
        }
        .animation(reduceMotion ? nil : GlassTokens.motion, value: model.images.count)
        .animation(reduceMotion ? nil : GlassTokens.motion, value: model.draft.filter(\.isNewline).count)
        .onChange(of: attachmentSource) { source in
            guard let source else { return }
            startAttachment(source)
            attachmentSource = nil
        }
        .fullScreenCover(isPresented: $showPhotos) {
            AttachmentPhotoPicker(limit: ImagePreparation.maximumCount - model.images.count, allPhotos: true) { images in
                attach(images)
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            importImageFile(result)
        }
        .fullScreenCover(isPresented: $showCamera) {
            AttachmentCamera(autoSend: autoSendCapture) { photo in
                guard let session = attachmentDraft else { return }
                model.acceptCameraPhoto(photo, session: session, autoSend: autoSendCapture)
            }
        }
        .sheet(item: $selectedImage) { image in
            GlassSheet(title: Text(image.attachment.name)) {
                if let uiImage = UIImage(data: image.data) {
                    Image(uiImage: uiImage).resizable().scaledToFit()
                        .padding(style.gutter)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var billingLabel: Text {
        if model.officialDestination != nil { return Text("Subscription / Official App") }
        if case .custom = model.draftHybridRoute {
            return model.draftCustomProvider?.enabled == true ? Text("Custom API · API billing") : Text("Custom API unavailable")
        }
        if model.billingMismatch {
            return model.usesChatGPTPlan ? Text("ChatGPT plan · select an API model")
                : Text("OpenAI API key · select a plan model")
        }
        if model.usesChatGPTPlan {
            return model.canUseChatGPTPlan ? Text("Using ChatGPT plan") : Text("ChatGPT plan unavailable")
        }
        switch model.draftProvider {
        case .openAI: return Text("OpenAI API key · API billing")
        case .anthropic: return Text("Anthropic API key")
        case .gemini: return Text("Gemini API key")
        }
    }

    private var inputSurface: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !model.images.isEmpty { thumbnails }
            if !model.images.isEmpty && model.officialDestination != nil {
                Text("Attached images stay in Nexus AI.")
                    .workspaceFont(.caption2).foregroundStyle(style.secondary).padding(.horizontal, 12).padding(.top, 8)
            }
            TextField("Message", text: $model.draft, prompt: Text("Message").foregroundColor(style.secondary.opacity(0.9)), axis: .vertical)
                .textFieldStyle(.plain)
                .workspaceFont(.body)
                .lineLimit(1...(textSize.isAccessibilitySize && focused.wrappedValue ? 2 : 5))
                .submitLabel(.return)
                .focused(focused)
                .accessibilityIdentifier("messageInput")
                .padding(.horizontal, style.metric(16))
                .padding(.top, style.metric(10))
                .padding(.bottom, style.metric(4))
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: style.metric(4)) {
                    modelControl
                    composerActions(includesModel: false)
                }
                .padding(.horizontal, style.metric(8))
            } else {
                composerActions(includesModel: true)
                    .padding(.horizontal, style.metric(8))
            }
        }
    }

    private func composerActions(includesModel: Bool) -> some View {
        HStack(spacing: style.metric(4)) {
            attachmentPicker
            if includesModel { modelControl }
            Spacer(minLength: 0)
            if loadingPhotos { ProgressView().controlSize(.small).accessibilityLabel("Preparing images") }
            sendControl
        }
    }

    private var modelControl: some View {
        Button(action: chooseModel) {
            HStack(spacing: style.metric(6)) {
                ProviderBadge(provider: model.draftProvider, custom: model.draftCustomProvider != nil, compact: true)
                    .fixedSize()
                Text("\(shortProvider) · \(selectedModel)")
                    .workspaceFont(.footnote, weight: .semibold)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("composerModelName")
                Image(systemName: "chevron.down")
                    .font(.system(size: style.textSize(10, minimum: 10), weight: .semibold))
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, style.metric(8))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassPress())
        .accessibilityIdentifier("modelSelector")
        .accessibilityLabel(Text("\(model.draftProviderName), \(selectedModel)"))
        .accessibilityHint(billingLabel)
        .disabled(model.activeGeneration != nil)
    }

    private var shortProvider: String {
        model.draftProvider == .anthropic && model.draftCustomProvider == nil ? "Claude" : model.draftProviderName
    }

    private var selectedModel: Text {
        if model.officialDestination != nil { return Text("Official App") }
        if let selected = model.model { return Text(selected.name) }
        return Text("Select model")
    }

    private var attachmentPicker: some View {
        Button(action: openAttachments) {
            Image(systemName: "plus")
                .font(.system(size: style.metric(14), weight: .semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(GlassPress())
        .accessibilityLabel("Attach images")
        .disabled(model.images.count >= ImagePreparation.maximumCount || loadingPhotos)
    }

    @ViewBuilder private var sendControl: some View {
        if model.activeGeneration != nil { sendButton(generating: true) }
        else { sendButton(generating: false).keyboardShortcut(.return, modifiers: .command) }
    }

    private func sendButton(generating: Bool) -> some View {
        return GlassIconButton(
            symbol: generating ? "stop.fill" : "arrow.up",
            label: generating ? "Stop generation" : "Send message",
            filled: generating || model.canSend,
            quiet: true
        ) {
            if generating { model.stop() }
            else {
                if model.officialDestination != nil { focused.wrappedValue = false }
                if model.preferences.haptics { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
                model.send()
            }
        }
        .disabled(!generating && (!model.canSend || loadingPhotos))
    }

    private func startAttachment(_ source: AttachmentSource) {
        focused.wrappedValue = false
        attachmentDraft = model.draftSessionID
        switch source {
        case .photos: showPhotos = true
        case .camera:
            autoSendCapture = model.preferences.autoSendPhotos == true
            showCamera = true
        case .files: showFiles = true
        }
    }

    private func attach(_ images: [StagedImage]) {
        guard model.draftSessionID == attachmentDraft else { return }
        for image in images { model.addImage(image) }
    }

    private func importImageFile(_ result: Result<[URL], Error>) {
        guard let target = attachmentDraft else { return }
        loadingPhotos = true
        Task {
            defer { loadingPhotos = false }
            do {
                guard let url = try result.get().first else { return }
                let data = try await Task.detached(priority: .userInitiated) { try ImagePreparation.readSelectedFile(url) }.value
                guard model.draftSessionID == target else { return }
                model.addImage(try ImagePreparation.prepare(data, name: url.lastPathComponent))
            } catch { if model.draftSessionID == target { model.report(error) } }
        }
    }

    private var thumbnails: some View {
        ScrollView(.horizontal) {
            HStack(spacing: max(4, style.metric(8))) {
                ForEach(model.images) { image in
                    ZStack(alignment: .topTrailing) {
                        Button { selectedImage = image } label: {
                            if let photo = UIImage(data: image.data) {
                                Image(uiImage: photo).resizable().scaledToFit()
                                    .frame(width: max(64, style.metric(82)), height: max(56, style.metric(66)))
                                    .background(style.elevated)
                                    .clipShape(RoundedRectangle(cornerRadius: max(5, style.metric(8))))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Preview image")
                        Button { model.removeImage(image.id) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(.ultraThinMaterial, in: Circle())
                                .environment(\.colorScheme, .dark)
                                .padding(3)
                                .frame(width: 44, height: 44, alignment: .topTrailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove image")
                    }
                }
            }
            .padding([.top, .horizontal], max(5, style.metric(10)))
        }
        .scrollIndicators(.hidden)
    }
}
