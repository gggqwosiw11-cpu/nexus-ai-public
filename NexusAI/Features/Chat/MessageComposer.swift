import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct GlassComposer: View {
    @ObservedObject var model: WorkspaceModel
    var focused: FocusState<Bool>.Binding
    let chooseModel: () -> Void
    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var photos: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showCamera = false
    @State private var loadingPhotos = false
    @State private var selectedImage: StagedImage?
    @State private var showFiles = false
    @State private var attachmentDraft: UUID?

    var body: some View {
        GlassPanel(material: focused.wrappedValue ? .frosted : .clear, radius: style.panelRadius) {
            VStack(alignment: .leading, spacing: style.metric(3)) {
                inputSurface
                if let pending = model.pendingHandoff {
                    GlassActionRow(title: "Resume official app session", symbol: "arrow.uturn.backward") { model.displayedHandoff = pending }
                        .padding(.horizontal, style.metric(13))
                }
            }
            .padding(.bottom, style.metric(7))
        }
        .overlay {
            GlassContour(radius: style.panelRadius)
                .strokeBorder(style.text.opacity(focused.wrappedValue ? 0.26 : 0), lineWidth: 1)
                .allowsHitTesting(false)
                .animation(reduceMotion ? nil : GlassTokens.motion, value: focused.wrappedValue)
        }
        .animation(reduceMotion ? nil : GlassTokens.motion, value: model.images.count)
        .photosPicker(
            isPresented: $showPhotos, selection: $photos,
            maxSelectionCount: max(1, ImagePreparation.maximumCount - model.images.count),
            selectionBehavior: .ordered, matching: .images
        )
        .onChange(of: photos) { selection in
            guard !selection.isEmpty else { return }
            let target = attachmentDraft
            loadingPhotos = true
            Task {
                defer { loadingPhotos = false; photos = [] }
                for item in selection {
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else { throw WorkspaceError.invalidImage }
                        guard model.draftSessionID == target else { return }
                        model.addImage(try ImagePreparation.prepare(data, name: "Photo"))
                    } catch { if model.draftSessionID == target { model.report(error) } }
                }
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            importImageFile(result)
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                showCamera = false
                if let image, model.draftSessionID == attachmentDraft {
                    do { model.addImage(try ImagePreparation.prepare(image, name: "Camera photo")) }
                    catch { model.report(error) }
                }
            }
            .ignoresSafeArea()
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
            } else if !model.images.isEmpty && model.model?.vision != true {
                Text("Remove the images or choose a model with vision.")
                    .workspaceFont(.caption2).foregroundStyle(style.secondary).padding(.horizontal, 12).padding(.top, 8)
            } else if model.omitsHistoricalImages {
                Text("Earlier images will be omitted for this model.")
                    .workspaceFont(.caption2).foregroundStyle(style.secondary).padding(.horizontal, 12).padding(.top, 8)
            }
            TextField("Message", text: $model.draft, prompt: Text("Message").foregroundColor(style.secondary), axis: .vertical)
                .textFieldStyle(.plain)
                .workspaceFont(.body)
                .lineLimit(1...(textSize.isAccessibilitySize && focused.wrappedValue ? 2 : 5))
                .submitLabel(.return)
                .focused(focused)
                .accessibilityIdentifier("messageInput")
                .padding(.horizontal, style.metric(16))
                .padding(.vertical, style.metric(11))
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: style.metric(4)) {
                    modelControl
                    composerActions(includesModel: false)
                }
                .padding(.horizontal, style.metric(8))
                .padding(.bottom, style.metric(5))
            } else {
                composerActions(includesModel: true)
                    .padding(.horizontal, style.metric(8))
                    .padding(.bottom, style.metric(5))
            }
        }
    }

    private func composerActions(includesModel: Bool) -> some View {
        HStack(spacing: style.metric(7)) {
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
                Image(systemName: "chevron.up.chevron.down").workspaceFont(.caption2, weight: .semibold)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: style.metric(2)) {
                    Text(model.draftProviderName).workspaceFont(.caption2, weight: .medium).foregroundStyle(style.secondary)
                    if model.officialDestination != nil { Text("Official App").lineLimit(1) }
                    else if let selected = model.model { Text(selected.name).lineLimit(2) }
                    else { Text("Select model").lineLimit(1) }
                }
                .workspaceFont(.caption, weight: .semibold)
            }
            .padding(.horizontal, style.metric(10))
            .frame(minHeight: style.control)
            .background { GlassCardSurface(radius: style.control / 2) }
            .contentShape(Capsule())
        }
        .buttonStyle(GlassPress())
        .accessibilityIdentifier("modelSelector")
        .accessibilityHint(billingLabel)
        .disabled(model.activeGeneration != nil)
    }

    private var attachmentPicker: some View {
        Menu {
            Button { startAttachment(.camera) } label: { Label("Camera", systemImage: "camera") }
                .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
            Button { startAttachment(.photos) } label: { Label("Photos", systemImage: "photo.on.rectangle") }
            Button { startAttachment(.files) } label: { Label("Files", systemImage: "folder") }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: style.metric(16), weight: .semibold))
                .frame(width: style.control, height: style.control)
                .foregroundStyle(style.text)
                .background { GlassCardSurface(radius: style.control / 2) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Attach images")
        .disabled(model.model?.vision != true || model.images.count >= ImagePreparation.maximumCount || loadingPhotos)
    }

    @ViewBuilder private var sendControl: some View {
        if model.activeGeneration != nil { sendButton(generating: true) }
        else { sendButton(generating: false).keyboardShortcut(.return, modifiers: .command) }
    }

    private func sendButton(generating: Bool) -> some View {
        return GlassIconButton(
            symbol: generating ? "stop.fill" : "arrow.up",
            label: generating ? "Stop generation" : "Send message",
            filled: generating || model.canSend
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

    private enum AttachmentSource { case photos, camera, files }

    private func startAttachment(_ source: AttachmentSource) {
        focused.wrappedValue = false
        attachmentDraft = model.draftSessionID
        switch source {
        case .photos: showPhotos = true
        case .camera: openCamera()
        case .files: showFiles = true
        }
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
            HStack(spacing: 8) {
                ForEach(model.images) { image in
                    ZStack(alignment: .topTrailing) {
                        Button { selectedImage = image } label: {
                            if let photo = UIImage(data: image.data) {
                                Image(uiImage: photo).resizable().scaledToFill().frame(width: 82, height: 66).clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Preview image")
                        Button { model.removeImage(image.id) } label: {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black)
                                .frame(width: 44, height: 44, alignment: .topTrailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove image")
                    }
                }
            }
            .padding([.top, .horizontal], 10)
        }
        .scrollIndicators(.hidden)
    }

    private func openCamera() {
        let target = attachmentDraft
        Task {
            let allowed: Bool
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: allowed = true
            case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
            default: allowed = false
            }
            guard target == model.draftSessionID, model.model?.vision == true else { return }
            if allowed { showCamera = true }
            else { model.errorMessage = "Allow camera access in iOS Settings to take a photo." }
        }
    }
}

private struct CameraPicker: UIViewControllerRepresentable {
    let finished: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.mediaTypes = [UTType.image.identifier]
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private let finished: (UIImage?) -> Void
        init(finished: @escaping (UIImage?) -> Void) { self.finished = finished }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finished(nil) }
        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) { finished(info[.originalImage] as? UIImage) }
    }
}
