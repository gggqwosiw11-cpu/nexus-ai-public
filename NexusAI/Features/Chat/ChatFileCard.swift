import SwiftUI
import UniformTypeIdentifiers

struct ChatFileCard: View {
    let name: String
    var bytes: Int? = nil
    var note: String? = nil
    var open: (() -> Void)? = nil
    var remove: (() -> Void)? = nil

    @Environment(\.workspaceStyle) private var style

    private var fileExtension: String {
        (name as NSString).pathExtension
    }

    private var title: String {
        guard !fileExtension.isEmpty else { return name }
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty ? name : stem
    }

    private var detail: String {
        var items = [fileExtension.isEmpty ? "File" : String(fileExtension.prefix(12)).uppercased()]
        if let note { items.append(note) }
        if let bytes { items.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
        return items.joined(separator: " · ")
    }

    private var symbol: String {
        if let type = UTType(filenameExtension: fileExtension) {
            if type.conforms(to: .pdf) { return "doc.richtext" }
            if type.conforms(to: .spreadsheet) || fileExtension.lowercased() == "csv" { return "tablecells" }
            if type.conforms(to: .archive) { return "archivebox" }
            if type.conforms(to: .text) { return "doc.text" }
        }
        return "doc"
    }

    var body: some View {
        HStack(spacing: style.metric(3)) {
            if let open {
                Button(action: open) { contents }
                    .buttonStyle(GlassPress())
                    .accessibilityLabel(Text(name))
                    .accessibilityValue(Text(detail))
            } else {
                contents.accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(name))
                    .accessibilityValue(Text(detail))
            }
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(GlassPress())
                .accessibilityLabel("Remove file")
                .accessibilityValue(Text(name))
            }
        }
        .background { GlassCardSurface(radius: style.controlRadius) }
        .foregroundStyle(style.text)
        .accessibilityElement(children: .contain)
    }

    private var contents: some View {
        HStack(spacing: style.metric(9)) {
            Image(systemName: symbol)
                .font(.system(size: style.textSize(17, minimum: 15), weight: .medium))
                .frame(width: style.metric(25))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: style.metric(2)) {
                Text(title).workspaceFont(.subheadline, weight: .semibold)
                    .lineLimit(1).truncationMode(.middle)
                Text(detail).workspaceFont(.caption)
                    .foregroundStyle(style.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if open != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(style.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, style.metric(11))
        .padding(.trailing, style.metric(remove == nil ? 11 : 0))
        .padding(.vertical, style.metric(7))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
