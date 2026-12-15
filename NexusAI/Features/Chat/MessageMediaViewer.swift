import ImageIO
import Photos
import QuickLook
import SwiftUI
import UIKit

private enum MessageMediaFiles {
    static func image(at url: URL, maxPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    static func shareCopy(for item: Attachment, from source: URL) throws -> URL {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("NexusMediaExports", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let old = try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.contentModificationDateKey])
        for url in old ?? [] {
            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date < Date().addingTimeInterval(-48 * 60 * 60) { try? fm.removeItem(at: url) }
        }
        let directory = staging.appendingPathComponent(item.id.uuidString, isDirectory: true)
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let cleanName = item.name.components(separatedBy: unsafe).joined(separator: "_")
        let proposed = (cleanName as NSString).deletingPathExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let stem = proposed.isEmpty ? "Attachment" : String(proposed.prefix(48))
        let ext = source.pathExtension
        let target = directory.appendingPathComponent(stem + (ext.isEmpty ? "" : "." + ext), isDirectory: false)
        if fm.fileExists(atPath: target.path) { return target }
        // Completed writes become visible atomically. An overlapping open can
        // reuse this immutable attachment's existing share copy.
        let scratch = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        let copy = scratch.appendingPathComponent(target.lastPathComponent, isDirectory: false)
        try fm.copyItem(at: source, to: copy)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: copy.path)
        do { try fm.moveItem(at: scratch, to: directory) }
        catch {
            guard fm.fileExists(atPath: target.path) else { throw error }
        }
        return target
    }
}

struct MessageImageThumbnail: View {
    let url: URL
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    let onReady: () -> Void
    @Environment(\.workspaceStyle) private var style
    @State private var image: UIImage?
    @State private var unavailable = false

    var body: some View {
        Group {
            if let image {
                let ratio = min(maxWidth / max(1, image.size.width), maxHeight / max(1, image.size.height))
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(width: max(1, image.size.width * ratio), height: max(1, image.size.height * ratio))
            } else {
                Group {
                    if unavailable {
                        Image(systemName: "photo.badge.exclamationmark").accessibilityLabel("Image unavailable")
                    } else {
                        ProgressView().accessibilityLabel("Loading image")
                    }
                }
                .frame(width: min(maxWidth, 120), height: min(maxHeight, 92))
                .background(style.elevated)
            }
        }
        .clipShape(GlassContour(radius: style.controlRadius))
        .task(id: url) {
            image = nil
            unavailable = false
            let bytesURL = url
            let result = await Task.detached(priority: .utility) {
                MessageMediaFiles.image(at: bytesURL, maxPixels: 1200)
            }.value
            guard !Task.isCancelled else { return }
            image = result
            unavailable = result == nil
            onReady()
        }
    }
}

struct MessageMediaViewer: View {
    let item: Attachment
    let source: URL

    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceStyle) private var style
    @State private var exportURL: URL?
    @State private var image: UIImage?
    @State private var finished = false
    @State private var saving = false
    @State private var status: String?

    var body: some View {
        NavigationStack {
            Group {
                if item.isImage, let image {
                    GeometryReader { area in
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: area.size.width, height: area.size.height)
                    }
                    .padding(style.gutter)
                    .accessibilityLabel(Text(item.name))
                } else if !item.isImage, let exportURL {
                    if QLPreviewController.canPreview(exportURL as NSURL) {
                        NativeMediaPreview(url: exportURL)
                    } else {
                        ScrollView {
                            VStack(spacing: style.metric(12)) {
                                ChatFileCard(name: item.name, bytes: item.bytes)
                                Text("A preview isn’t available for this file. You can still share it or save it to Files.")
                                    .workspaceFont(.body).foregroundStyle(style.secondary)
                            }
                            .frame(maxWidth: 420)
                            .padding(style.gutter)
                            .frame(maxWidth: .infinity)
                        }
                    }
                } else if finished {
                    Label("Attachment unavailable", systemImage: "exclamationmark.triangle")
                        .workspaceFont(.body)
                } else {
                    ProgressView("Opening attachment")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(style.panel)
            .foregroundStyle(style.text)
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    if let exportURL {
                        ShareLink(item: exportURL) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Share or save attachment")
                        .accessibilityIdentifier("shareMedia")
                    }
                    if item.isImage && image != nil {
                        Button { saveToPhotos() } label: {
                            if saving { ProgressView() } else { Image(systemName: "arrow.down.to.line") }
                        }
                        .disabled(saving)
                        .accessibilityLabel("Save to Photos")
                    }
                }
            }
        }
        .alert("Save to Photos", isPresented: Binding(get: { status != nil }, set: { if !$0 { status = nil } })) {
            Button("OK") { status = nil }
        } message: { Text(status ?? "") }
        .task {
            let item = item
            let source = source
            let result = await Task.detached(priority: .userInitiated) {
                (try? MessageMediaFiles.shareCopy(for: item, from: source),
                 item.isImage ? MessageMediaFiles.image(at: source, maxPixels: 3072) : nil)
            }.value
            guard !Task.isCancelled else { return }
            exportURL = result.0
            image = result.1
            finished = true
        }
    }

    private func saveToPhotos() {
        saving = true
        Task {
            defer { saving = false }
            let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard permission == .authorized || permission == .limited else {
                status = "Allow Nexus AI to add photos in iOS Settings, then try again."
                return
            }
            do {
                let source = source
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, fileURL: source, options: nil)
                }
                status = "Image saved."
            } catch {
                status = error.localizedDescription
            }
        }
    }
}

private struct NativeMediaPreview: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) { }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
