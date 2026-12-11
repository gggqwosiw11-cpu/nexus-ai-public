import Photos
import SwiftUI
import UIKit

struct AttachmentOverlayView: View {
    let limit: Int
    let close: () -> Void
    let open: (AttachmentSource) -> Void
    let finished: ([StagedImage]) -> Void

    @Environment(\.workspaceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @StateObject private var library = AttachmentPhotoLibrary(fetchLimit: 4)
    @State private var selection: [String] = []
    @State private var work: Task<Void, Never>?
    @State private var error: String?
    @State private var requestingAccess = false

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width - 6, 540)
            let padding: CGFloat = width < 360 ? 14 : 18
            let thumbnailWidth = max(1, (width - 2 * padding - 24) / 4)
            ZStack(alignment: .bottom) {
                Button(action: close) { Color.black.opacity(0.10).ignoresSafeArea() }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss attachment panel")
                    .accessibilityHidden(true)
                GlassPanel(material: .clear, radius: 34) {
                    ViewThatFits(in: .vertical) {
                        panel(thumbnailWidth).fixedSize(horizontal: false, vertical: true)
                        ScrollView { panel(thumbnailWidth) }.scrollIndicators(.hidden)
                    }
                    .padding(.horizontal, padding)
                    .padding(.bottom, 20)
                }
                .background {
                    Color.clear.contentShape(GlassContour(radius: 34)).onTapGesture {}
                }
                .frame(width: width)
                .frame(maxHeight: geometry.size.height, alignment: .bottom)
                .padding(.bottom, 4)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .accessibilityIdentifier("attachmentPanel")
                .accessibilityAction(.escape, close)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .transition(reduceMotion ? .identity : .offset(y: 24).combined(with: .opacity))
        .task { library.reload() }
        .onChange(of: scenePhase) { if $0 == .active { library.reload() } }
        .onDisappear { work?.cancel() }
    }

    private func panel(_ side: CGFloat) -> some View {
        VStack(spacing: 0) {
            Button(action: close) {
                Capsule().fill(style.secondary.opacity(0.7)).frame(width: 54, height: 5)
                    .frame(width: 72, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close attachment panel")
            .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded {
                if $0.translation.height > 32 { close() }
            })

            recentPhotos(side)
                .padding(.bottom, 18)
            VStack(spacing: 10) {
                row("Сделать фото", symbol: "camera", identifier: "attachmentCamera") { open(.camera) }
                row("Открыть галерею", symbol: "photo.on.rectangle", identifier: "attachmentGallery") { open(.photos) }
                row("Добавить файл", symbol: "folder", identifier: "attachmentFiles") { open(.files) }
            }
            .disabled(work != nil)
            if let error {
                Text(error).workspaceFont(.footnote).padding(.top, 8)
            }
            if !selection.isEmpty {
                GlassButton(title: "Add Photos (\(selection.count))", symbol: "checkmark", prominent: true, action: confirm)
                    .accessibilityIdentifier("confirmRecentPhotos")
                    .disabled(work != nil)
                    .padding(.top, 12)
            }
        }
        .overlay(alignment: .topTrailing) {
            if work != nil { ProgressView().accessibilityLabel("Preparing images").padding(12) }
        }
    }

    @ViewBuilder private func recentPhotos(_ side: CGFloat) -> some View {
        if library.status == .notDetermined {
            if requestingAccess {
                ProgressView().accessibilityLabel("Requesting photo access").frame(minHeight: 44)
            } else {
                Button("Allow photos") {
                    requestingAccess = true
                    Task {
                        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                        library.reload()
                        requestingAccess = false
                    }
                }
                .frame(minHeight: 44)
            }
        } else if !library.hasAccess {
            VStack(spacing: 4) {
                Text("Allow photo access to see your recent photos.").workspaceFont(.footnote)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }.frame(minHeight: 44)
            }
            .multilineTextAlignment(.center)
        } else if let assets = library.assets, assets.count > 0 {
            HStack(spacing: 8) {
                ForEach(0..<assets.count, id: \.self) { index in
                    let asset = assets.object(at: index)
                    let order = selection.firstIndex(of: asset.localIdentifier)
                    Button {
                        error = nil
                        if let order { selection.remove(at: order) }
                        else if selection.count < limit { selection.append(asset.localIdentifier) }
                        else { error = "You can add up to \(limit) photos." }
                    } label: {
                        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                        AttachmentThumbnail(asset: asset, manager: library.manager, side: side,
                                            height: min(154, max(104, side * 1.65)))
                            .id(asset.localIdentifier)
                            .clipShape(shape)
                            .overlay { shape.strokeBorder(style.text.opacity(order == nil ? 0.12 : 0.85)) }
                            .overlay(alignment: .topTrailing) {
                                if let order {
                                    Text("\(order + 1)").font(.caption.bold()).foregroundStyle(.white)
                                        .padding(6).background(.black.opacity(0.82), in: Circle()).padding(5)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(shape)
                    }
                    .buttonStyle(GlassPress())
                    .accessibilityLabel("Recent photo \(index + 1)")
                    .accessibilityValue(order.map { "Selection \($0 + 1)" } ?? "")
                    .accessibilityAddTraits(order == nil ? [] : .isSelected)
                    .disabled(work != nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("No accessible photos").workspaceFont(.footnote).frame(minHeight: 44)
        }
    }

    private func row(_ title: LocalizedStringKey, symbol: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.system(size: 22)).frame(width: 30).accessibilityHidden(true)
                Text(title).workspaceFont(.body, weight: .medium).compactControlLabel()
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .frame(minHeight: 70)
            .background { GlassPanel(material: .clear, radius: 24) { Color.clear } }
            .contentShape(GlassContour(radius: 24))
        }
        .buttonStyle(GlassPress())
        .accessibilityIdentifier(identifier)
    }

    private func confirm() {
        let selected = selection
        error = nil
        work = Task {
            defer { work = nil }
            do {
                let images = try await library.prepare(selected)
                try Task.checkCancellation()
                finished(images)
            } catch is CancellationError {
            } catch {
                self.error = "Couldn’t add these photos. Check photo access and try again."
            }
        }
    }
}
