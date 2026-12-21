import SwiftUI
import UIKit


enum AttachmentSource: Equatable { case photos, camera, files, createFiles }

struct GlassComposer: View {
    @ObservedObject var model: WorkspaceModel
    var focused: FocusState<Bool>.Binding
    @Binding var attachmentSource: AttachmentSource?
    let openAttachments: () -> Void
    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var showPhotos = false
    @State private var cameraSession: AttachmentCameraSession?
    @State private var autoSendCapture = false
    @State private var loadingPhotos = false
    @State private var selectedImage: StagedImage?
    @State private var confirmFileGeneration = false
    private struct FileSelectionLimit: LocalizedError {
        var errorDescription: String? { "Choose up to eight files at a time." }
    }

    private struct FileImport: Identifiable {
        let id = UUID()
        let draft: UUID
        let sendOriginal: Bool
        let provider: ProviderID
        let viaVPS: Bool
    }
    @State private var fileImport: FileImport?
    @State private var importingFile = false
    @State private var attachmentDraft: UUID?
    @StateObject private var dictation = VoiceDictation()

    var body: some View {
        VStack(alignment: .leading, spacing: style.metric(4)) {
            inputSurface
            if let pending = model.pendingHandoff {
                GlassActionRow(title: "Resume official app session", symbol: "arrow.uturn.backward") { model.displayedHandoff = pending }
                    .lineLimit(1)
                    .padding(.horizontal, style.metric(12))
            }
        }
        .background {
            GlassSurface(material: .frosted, radius: style.panelRadius,
                         reflectionStrength: focused.wrappedValue ? 1.0 : 0.82)
                .animation(reduceMotion ? nil : GlassTokens.contentMotion, value: focused.wrappedValue)
        }
        .onDisappear { dictation.cancel() }
        .onChange(of: model.activeGeneration) { if $0 != nil { dictation.cancel() } }
        .onChange(of: model.draftSessionID) { _ in dictation.cancel() }
        .onChange(of: scenePhase) { phase in if phase == .background { dictation.cancel() } }
        .alert("Dictation unavailable", isPresented: Binding(
            get: { dictation.error != nil }, set: { if !$0 { dictation.dismissError() } }
        )) {
            Button("OK") { dictation.dismissError() }
        } message: { Text(dictation.error ?? "") }
        .confirmationDialog("Create files with your API provider?", isPresented: $confirmFileGeneration, titleVisibility: .visible) {
            Button("Enable for next message") { if model.canGenerateFiles { model.generateFiles = true } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This enables code execution for the next request. Your selected provider may charge for it separately. It does not use ChatGPT Plus.")
        }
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
        .sheet(item: $fileImport) { request in
            ComposerFilePicker(contentTypes: MessageFilePreparation.contentTypes(sendOriginal: request.sendOriginal)) { urls in
                if !urls.isEmpty { importFiles(urls, request: request) }
                fileImport = nil
            }
        }
        .fullScreenCover(item: $cameraSession) { camera in
            AttachmentCamera(autoSend: autoSendCapture, finished: { photo in
                guard let session = attachmentDraft else { return }
                model.acceptCameraPhoto(photo, session: session, autoSend: autoSendCapture)
            }, camera: camera)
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

    private var inputSurface: some View {
        VStack(alignment: .leading, spacing: 0) {
            if (model.canGenerateFiles && model.generateFiles) || !model.images.isEmpty || !model.documents.isEmpty || !model.providerFiles.isEmpty || !model.textFiles.isEmpty {
                attachmentStrip
                    .transition(reduceMotion ? .identity : .opacity)
            }
            if model.incompatibleFiles {
                Text("Choose a compatible API model or remove the original files.")
                    .workspaceFont(.caption2).padding(.horizontal, style.metric(14))
            }
            if !model.documents.isEmpty && !model.canAttachVPSDocuments {
                Text("Choose ChatGPT · VPS or remove the attached files.")
                    .workspaceFont(.caption2).padding(.horizontal, style.metric(14))
            }
            if !model.images.isEmpty && model.officialDestination != nil {
                Text("Attached images stay in Nexus AI.")
                    .workspaceFont(.caption2).foregroundStyle(style.secondary)
                    .padding(.horizontal, style.metric(14)).padding(.top, style.metric(5))
            }
            HStack(spacing: style.metric(7)) {
                attachmentPicker
                Rectangle()
                    .fill(style.text.opacity(style.dark ? 0.20 : 0.17))
                    .frame(width: 1, height: style.metric(28))
                    .accessibilityHidden(true)
                TextField("Message", text: $model.draft, prompt: Text("Message").foregroundColor(style.secondary.opacity(0.9)), axis: .vertical)
                    .textFieldStyle(.plain)
                    .workspaceFont(.body)
                    .lineLimit(1...(textSize.isAccessibilitySize && focused.wrappedValue ? 2 : 5))
                    .submitLabel(.return)
                    .focused(focused)
                    .accessibilityIdentifier("messageInput")
                    .frame(minHeight: style.control, alignment: .center)
                if model.activeGeneration == nil {
                    Button {
                        if dictation.isRecording { dictation.stop() }
                        else {
                            let prefix = model.draft
                            let session = model.draftSessionID
                            var lastDictation = prefix
                            dictation.start { transcript in
                                guard model.draftSessionID == session else { return }
                                guard model.draft == lastDictation else { dictation.cancel(); return }
                                lastDictation = prefix + (prefix.isEmpty ? "" : " ") + transcript
                                model.draft = lastDictation
                            }
                        }
                    } label: {
                        Image(systemName: dictation.isRecording ? "stop.circle.fill" : "mic")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(dictation.isRecording ? Color.red : style.text)
                            .frame(width: style.control, height: style.control)
                    }
                    .disabled(model.activeGeneration != nil || loadingPhotos)
                    .accessibilityLabel(dictation.isRecording ? "Stop dictation" : "Start dictation")
                }
                sendControl
            }
            .padding(.horizontal, style.metric(4))
            .padding(.vertical, style.metric(4))
        }
        .animation(reduceMotion || model.activeGeneration != nil ? nil : GlassTokens.panelMotion, value: model.images.count)
    }

    private var attachmentPicker: some View {
        Button(action: { dictation.cancel(); openAttachments() }) {
            ZStack {
                GlassCardSurface(radius: style.metric(16))
                    .frame(width: style.metric(32), height: style.metric(32))
                if importingFile { ProgressView().controlSize(.small).accessibilityLabel("Importing file") } else if loadingPhotos {
                    ProgressView().controlSize(.small).accessibilityLabel("Preparing images")
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: style.textSize(15, minimum: 13), weight: .semibold))
                        .foregroundStyle(style.text)
                }
            }
            .frame(width: style.control, height: style.control)
            .contentShape(Circle())
        }
        .buttonStyle(GlassPress())
        .accessibilityLabel(importingFile ? "Importing file" : loadingPhotos ? "Preparing images" : "Attach photos or files")
        .accessibilityIdentifier("Attach images")
        .disabled(importingFile || loadingPhotos)
        .animation(reduceMotion ? nil : GlassTokens.panelMotion, value: loadingPhotos)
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
            visualDiameter: style.metric(32)
        ) {
            if generating { model.stop() }
            else {
                guard model.canSend, !loadingPhotos, !importingFile else { return }
                dictation.cancel()
                focused.wrappedValue = false
                if model.preferences.haptics { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
                model.send()
            }
        }
        .disabled(!generating && (!model.canSend || loadingPhotos || importingFile))
    }

    private func startAttachment(_ source: AttachmentSource) {
        focused.wrappedValue = false
        attachmentDraft = model.draftSessionID
        switch source {
        case .photos: showPhotos = true
        case .camera:
            autoSendCapture = model.preferences.autoSendPhotos == true
            let camera = AttachmentCameraSession()
            camera.prepareForPresentation()
            cameraSession = camera
        case .createFiles:
            guard model.canGenerateFiles, model.activeGeneration == nil else { return }
            if model.generateFiles { model.generateFiles = false }
            else { confirmFileGeneration = true }
        case .files:
            fileImport = FileImport(draft: model.draftSessionID, sendOriginal: model.canAttachOriginalFiles,
                                    provider: model.draftProvider, viaVPS: model.usesVPS)
        }
    }

    private func attach(_ images: [StagedImage]) {
        guard model.draftSessionID == attachmentDraft else { return }
        for image in images { model.addImage(image) }
    }

    private func importFiles(_ urls: [URL], request: FileImport) {
        guard model.draftSessionID == request.draft else { return }
        let selection = Array(urls.prefix(8))
        importingFile = true
        Task {
            defer { importingFile = false }
            var firstError: Error? = urls.count > selection.count ? FileSelectionLimit() : nil
            for url in selection {
                guard model.draftSessionID == request.draft, !Task.isCancelled else { return }
                do {
                    let staged = try await Task.detached(priority: .userInitiated) {
                        try MessageFilePreparation.prepare(url, sendOriginal: request.sendOriginal,
                                                           provider: request.provider, viaVPS: request.viaVPS)
                    }.value
                    guard model.draftSessionID == request.draft, !Task.isCancelled else { return }
                    switch staged {
                    case .image(let image): model.addImage(image)
                    case .document(let doc):
                        guard model.canAttachVPSDocuments else { throw VPSFailure.invalid }
                        model.addDocument(doc)
                    case .provider(let file): model.addProviderFile(file)
                    case .text(let doc): model.addTextFile(doc)
                    }
                } catch {
                    if firstError == nil { firstError = error }
                }
            }
            if let firstError, model.draftSessionID == request.draft { model.report(firstError) }
        }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: max(4, style.metric(8))) {
                if model.canGenerateFiles && model.generateFiles { fileGenerationButton }
                ForEach(model.images) { image in
                    stagedPhoto(image)
                }
                ForEach(model.documents) { document in
                    ChatFileCard(name: document.name, bytes: document.data.count,
                                 remove: { model.removeDocument(document.id) })
                        .frame(width: max(190, style.metric(220)))
                        .accessibilityIdentifier("composerFileCard")
                }
                ForEach(model.providerFiles) { file in
                    ChatFileCard(name: file.name, bytes: file.data.count, note: "Original",
                                 remove: { model.removeProviderFile(file.id) })
                        .frame(width: max(190, style.metric(220)))
                        .accessibilityIdentifier("composerFileCard")
                }
                ForEach(model.textFiles) { document in
                    ChatFileCard(name: document.name, bytes: document.bytes, note: "Text only",
                                 remove: { model.removeTextFile(document.id) })
                        .frame(width: max(190, style.metric(220)))
                        .accessibilityIdentifier("composerFileCard")
                }
            }
            .padding([.top, .horizontal], max(5, style.metric(10)))
        }
        .scrollIndicators(.hidden)
    }

    private var fileGenerationButton: some View {
        Button {
            model.generateFiles = false
        } label: {
            Label("Create files: On", systemImage: "xmark.circle")
                .workspaceFont(.caption, weight: .semibold)
                .foregroundStyle(style.linkText)
                .lineLimit(1)
                .padding(.horizontal, style.metric(11))
                .frame(minHeight: 44)
                .background { GlassCardSurface(radius: style.controlRadius, selected: true) }
                .contentShape(Rectangle())
        }
        .buttonStyle(GlassPress())
        .disabled(model.activeGeneration != nil)
        .accessibilityHint("Turns off file creation for the next message.")
    }

    private func stagedPhoto(_ image: StagedImage) -> some View {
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
