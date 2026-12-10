import SwiftUI
import UIKit

struct UserMessageAttachments: View {
    let attachments: [Attachment]
    let availableWidth: CGFloat
    let url: (Attachment) -> URL
    let preview: (Attachment) -> Void
    @Environment(\.workspaceStyle) private var style

    var body: some View {
        let photos = attachments.map { (item: $0, image: UIImage(contentsOfFile: url($0).path)) }
        let multiple = photos.count > 1
        let widthLimit = min(availableWidth, max(96, style.metric(multiple ? 148 : 238)))
        let heightLimit = max(76, style.metric(multiple ? 130 : 218))
        let gap = max(4, style.metric(6))
        let sizes = photos.map { photo in
            let size = photo.image?.size ?? CGSize(width: 4, height: 3)
            let scale = min(widthLimit / max(1, size.width), heightLimit / max(1, size.height))
            return CGSize(width: size.width * scale, height: size.height * scale)
        }
        let rowWidth = sizes.reduce(0) { $0 + $1.width } + gap * CGFloat(max(0, photos.count - 1))
        let row = HStack(alignment: .top, spacing: gap) {
            ForEach(photos.indices, id: \.self) { index in
                let photo = photos[index]
                Button { preview(photo.item) } label: {
                    Group {
                        if let image = photo.image {
                            Image(uiImage: image).resizable().scaledToFit()
                        } else {
                            Image(systemName: "photo.badge.exclamationmark")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(style.elevated)
                        }
                    }
                    .frame(width: sizes[index].width, height: sizes[index].height)
                    .clipShape(GlassContour(radius: max(7, style.metric(10))))
                }
                .buttonStyle(GlassPress())
                .accessibilityLabel(Text(photo.image == nil ? "\(photo.item.name), image unavailable" : photo.item.name))
            }
        }
        if rowWidth > availableWidth {
            ScrollView(.horizontal) { row }
                .scrollIndicators(.hidden)
                .frame(width: availableWidth)
        } else {
            row
        }
    }
}
