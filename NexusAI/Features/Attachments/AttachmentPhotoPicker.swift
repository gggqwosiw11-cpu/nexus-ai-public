import Photos
import PhotosUI
import SwiftUI
import UIKit

struct AttachmentPhotoPicker: View {
    let limit: Int
    let finished: ([StagedImage]) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.workspaceStyle) private var style
    @Environment(\.openURL) private var openURL
    @StateObject private var library = AttachmentPhotoLibrary()
    @State private var allPhotos = false
    @State private var selection: [String] = []
    @State private var preview: UIImage?
    @State private var work: Task<Void, Never>?
    @State private var error: String?

    init(limit: Int, allPhotos: Bool = false, finished: @escaping ([StagedImage]) -> Void) {
        self.limit = limit
        self.finished = finished
        _allPhotos = State(initialValue: allPhotos)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                GlassIconButton(symbol: "chevron.left", label: "Close photos") { dismiss() }
                Text(allPhotos ? "All Photos" : "Recent Photos").workspaceFont(.headline)
                    .compactControlLabel()
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if library.status == .limited {
                    Button("Manage access", action: manageAccess).compactControlLabel().frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 16)

            if let preview {
                Image(uiImage: preview).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Selected photo preview")
                Button("Back to photos") { self.preview = nil }.compactControlLabel().frame(minHeight: 44)
            } else {
                content
            }
            if let error { Text(error).workspaceFont(.footnote).padding(.horizontal, 16) }
            if library.hasAccess {
                ViewThatFits(in: .horizontal) {
                    HStack { scopeButton; Spacer(); confirmButton }
                    VStack(alignment: .leading) { scopeButton; confirmButton }
                }
                .padding(12)
                .background { GlassCardSurface(radius: 24) }
                .padding(.horizontal, 12)
            }
        }
        .padding(.vertical, 8)
        .foregroundStyle(style.text)
        .background(style.background.ignoresSafeArea())
        .task {
            if library.status == .notDetermined { _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
            library.reload()
        }
        .onChange(of: scenePhase) { if $0 == .active { library.reload() } }
        .onChange(of: library.revision) { _ in
            let visible = PHAsset.fetchAssets(withLocalIdentifiers: selection, options: nil)
            let identifiers = Set((0..<visible.count).map { visible.object(at: $0).localIdentifier })
            selection.removeAll { !identifiers.contains($0) }
        }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private var content: some View {
        if library.status == .notDetermined {
            ProgressView().frame(maxHeight: .infinity)
        } else if !library.hasAccess {
            VStack(spacing: 12) {
                Text("Allow photo access in Settings to browse your library.")
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }.frame(minHeight: 44)
            }
            .multilineTextAlignment(.center).padding(24).frame(maxHeight: .infinity)
        } else if library.assets == nil {
            ProgressView().frame(maxHeight: .infinity)
        } else if let assets = library.assets, assets.count > 0 {
            GeometryReader { geometry in
                let columns = max(3, Int(geometry.size.width / 130))
                let side = (geometry.size.width - 4 * CGFloat(columns - 1)) / CGFloat(columns)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
                        ForEach(0..<(allPhotos ? assets.count : min(60, assets.count)), id: \.self) { index in
                            let asset = assets.object(at: index)
                            let order = selection.firstIndex(of: asset.localIdentifier)
                            Button {
                                toggle(asset.localIdentifier)
                            } label: {
                                AttachmentThumbnail(asset: asset, manager: library.manager, side: side)
                                    .id(asset.localIdentifier)
                                    .overlay(alignment: .topTrailing) {
                                        if let order {
                                            Text("\(order + 1)").font(.caption.bold()).foregroundStyle(.white)
                                                .padding(7).background(.black.opacity(0.82), in: Circle()).padding(6)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Photo \(index + 1)")
                            .accessibilityValue(order.map { "Selection \($0 + 1)" } ?? "")
                            .accessibilityAddTraits(order == nil ? [] : .isSelected)
                            .accessibilityAction(named: Text("Preview photo")) { loadPreview(asset) }
                            .contextMenu { Button("Preview photo") { loadPreview(asset) } }
                            .disabled(work != nil)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 22))
            }
            .padding(.horizontal, 12)
        } else {
            Text("No photos available").frame(maxHeight: .infinity)
        }
    }

    private var scopeButton: some View {
        Button(allPhotos ? "Recent Photos" : "All Photos") {
            allPhotos.toggle()
            preview = nil
        }
        .compactControlLabel()
        .frame(minHeight: 44)
        .disabled(work != nil)
    }

    private var confirmButton: some View {
        Button(action: confirm) {
            Group {
                if work != nil { ProgressView().tint(style.background).accessibilityLabel("Loading photos") }
                else { Text(selection.isEmpty ? "Add Photos" : "Add Photos (\(selection.count))").compactControlLabel() }
            }
            .workspaceFont(.subheadline, weight: .semibold)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .foregroundStyle(style.background)
            .background(style.text, in: Capsule())
        }
        .buttonStyle(GlassPress())
        .disabled(selection.isEmpty || work != nil)
    }

    private func toggle(_ id: String) {
        error = nil
        if let index = selection.firstIndex(of: id) { selection.remove(at: index) }
        else if selection.count < limit { selection.append(id) }
        else { error = "You can add up to \(limit) photos." }
    }

    private func manageAccess() {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }.flatMap(\.windows)
        guard var controller = windows.first(where: \.isKeyWindow)?.rootViewController else { return }
        while let presented = controller.presentedViewController { controller = presented }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller) { _ in
            Task { @MainActor in library.reload() }
        }
    }

    private func loadPreview(_ asset: PHAsset) {
        guard work == nil else { return }
        error = nil
        work = Task {
            defer { work = nil }
            do {
                let image = try await library.load(asset)
                try Task.checkCancellation()
                preview = image
            } catch is CancellationError {
            } catch { self.error = "Couldn’t load this photo. Try again when it’s available." }
        }
    }

    private func confirm() {
        let selected = selection
        error = nil
        work = Task {
            defer { work = nil }
            do {
                let prepared = try await library.prepare(selected)
                finished(prepared)
                dismiss()
            } catch is CancellationError {
            } catch { self.error = "Couldn’t add the selected photos. Check photo access and try again." }
        }
    }
}

final class AttachmentPhotoLibrary: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    let manager = PHCachingImageManager()
    @Published private(set) var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published private(set) var assets: PHFetchResult<PHAsset>?
    @Published private(set) var revision = 0
    private var observing = false
    private let fetchLimit: Int

    init(fetchLimit: Int = 0) {
        self.fetchLimit = fetchLimit
        super.init()
    }

    var hasAccess: Bool { status == .authorized || status == .limited }

    func reload() {
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if hasAccess {
            if !observing {
                PHPhotoLibrary.shared().register(self)
                observing = true
            }
            let options = PHFetchOptions()
            options.fetchLimit = fetchLimit
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            assets = PHAsset.fetchAssets(with: .image, options: options)
        } else {
            assets = nil
        }
        revision += 1
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        DispatchQueue.main.async { [weak self] in self?.reload() }
    }

    deinit {
        if observing { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
    }

    func load(_ asset: PHAsset) async throws -> UIImage {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        return try await withCheckedThrowingContinuation { continuation in
            manager.requestImage(for: asset, targetSize: CGSize(width: 1600, height: 1600),
                                 contentMode: .aspectFit, options: options) { image, info in
                if info?[PHImageResultIsDegradedKey] as? Bool == true { return }
                if let image { continuation.resume(returning: image) }
                else { continuation.resume(throwing: WorkspaceError.invalidImage) }
            }
        }
    }

    func prepare(_ identifiers: [String]) async throws -> [StagedImage] {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        let byID = Dictionary(uniqueKeysWithValues: (0..<assets.count).map {
            let asset = assets.object(at: $0)
            return (asset.localIdentifier, asset)
        })
        var prepared: [StagedImage] = []
        for id in identifiers {
            try Task.checkCancellation()
            guard let asset = byID[id] else { throw WorkspaceError.invalidImage }
            let photo = try await load(asset)
            try Task.checkCancellation()
            prepared.append(try ImagePreparation.prepare(photo, name: "Photo"))
        }
        return prepared
    }
}

struct AttachmentThumbnail: View {
    let asset: PHAsset
    let manager: PHCachingImageManager
    let side: CGFloat
    var height: CGFloat? = nil
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var request: PHImageRequestID?

    var body: some View {
        Color.secondary.opacity(0.14)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: side, height: height ?? side)
                        .clipped()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: side, height: height ?? side)
            .clipped()
            .onAppear {
                guard image == nil else { return }
                let size = CGSize(width: side * displayScale, height: (height ?? side) * displayScale)
                let options = PHImageRequestOptions()
                options.deliveryMode = .opportunistic
                options.resizeMode = .fast
                request = manager.requestImage(for: asset, targetSize: size,
                                               contentMode: .aspectFill, options: options) { image, _ in
                    if let image { DispatchQueue.main.async { self.image = image } }
                }
            }
            .onDisappear {
                if let request { manager.cancelImageRequest(request) }
                request = nil
            }
    }
}
