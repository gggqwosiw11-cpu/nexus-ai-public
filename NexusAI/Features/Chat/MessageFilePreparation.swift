import Foundation
import PDFKit
import UniformTypeIdentifiers

enum MessageFilePreparation {
    enum FileError: LocalizedError {
        case noText, unsupported
        var errorDescription: String? {
            switch self {
            case .noText: return "Choose a PDF with selectable text or a UTF-8 text file."
            case .unsupported: return "Choose an image, PDF, DOCX, TXT, Markdown, or CSV file."
            }
        }
    }

    static func text(_ data: Data, filename: String) throws -> String {
        let content: String
        if filename.lowercased().hasSuffix(".pdf") {
            guard let pdf = PDFDocument(data: data), !pdf.isLocked else { throw FileError.noText }
            guard pdf.pageCount <= 100 else { throw WorkspaceError.fileTooLarge }
            content = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        } else if let decoded = String(data: data, encoding: .utf8) { content = decoded }
        else { throw FileError.noText }
        guard !content.contains("\0"), !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FileError.noText
        }
        guard content.utf8.count <= 100_000 else { throw WorkspaceError.fileTooLarge }
        return content
    }
}

struct ComposerTextFile: Identifiable {
    let id = UUID()
    let name: String
    let text: String
    var bytes: Int? = nil
    var prompt: String { "[File: \(name)]\n\(text)" }
}

enum PreparedComposerFile {
    case image(StagedImage), document(VPSDocument), text(ComposerTextFile)
}

extension MessageFilePreparation {
    static func contentTypes(sendOriginal: Bool) -> [UTType] {
        let types: [UTType] = [.image, .pdf, .plainText, .commaSeparatedText,
                              UTType(filenameExtension: "md") ?? .plainText]
        if sendOriginal {
            return types + [UTType(filenameExtension: "docx") ??
                UTType(importedAs: "org.openxmlformats.wordprocessingml.document")]
        }
        return types + [.text, .sourceCode, .json]
    }

    static func prepare(_ url: URL, sendOriginal: Bool) throws -> PreparedComposerFile {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        let original = sendOriginal && VPSDocument.extensions.contains(ext)
        let bytes = try ImagePreparation.readSelectedFile(url, maxBytes: original ?
                                                         VPSDocument.maximumBytes : ImagePreparation.maximumInput)
        if original { return .document(try VPSDocument(name: name, data: bytes)) }
        // iOS providers don't always supply an accurate extension. Verify actual image bytes.
        if ext != "pdf", let image = try? ImagePreparation.prepare(bytes, name: name) { return .image(image) }
        if sendOriginal { throw FileError.unsupported }
        return .text(ComposerTextFile(name: name, text: try text(bytes, filename: name), bytes: bytes.count))
    }
}
