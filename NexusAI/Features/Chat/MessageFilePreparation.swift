import Foundation
import PDFKit
import UIKit
import UniformTypeIdentifiers

enum MessageFilePreparation {
    enum FileError: LocalizedError {
        case noText, unsupported
        var errorDescription: String? {
            switch self {
            case .noText: return "This file has no readable text. Choose a text file or a PDF with selectable text."
            case .unsupported: return "This file format cannot be attached to the selected provider. Try a text file, PDF, or image."
            }
        }
    }

    static func text(_ data: Data, filename: String) throws -> String {
        let content: String
        if filename.lowercased().hasSuffix(".pdf") {
            guard let pdf = PDFDocument(data: data), !pdf.isLocked else { throw FileError.noText }
            guard pdf.pageCount <= 100 else { throw WorkspaceError.fileTooLarge }
            content = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        } else if filename.lowercased().hasSuffix(".rtf"),
                  let decoded = try? NSAttributedString(data: data,
                    options: [.documentType: NSAttributedString.DocumentType.rtf],
                    documentAttributes: nil).string { content = decoded }
        else if let decoded = String(data: data, encoding: .utf8) { content = decoded }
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
    case image(StagedImage), document(VPSDocument), provider(ProviderInputFile), text(ComposerTextFile)
}

extension MessageFilePreparation {
    static func canSendOriginal(_ ext: String, provider: ProviderID, viaVPS: Bool) -> Bool {
        if viaVPS { return provider == .openAI && VPSDocument.extensions.contains(ext) }
        switch provider {
        case .openAI:
            return ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx"].contains(ext)
        case .gemini:
            return ["pdf", "mp3", "wav", "aac", "flac", "ogg", "m4a", "mp4", "mpeg", "webm", "mov"].contains(ext)
        case .anthropic: return false
        }
    }

    static func contentTypes(sendOriginal: Bool) -> [UTType] {
        // Let Files show any local document. Preparation below either extracts
        // text, prepares an image, or reports the provider's actual limitation.
        [.item]
    }

    static func prepare(_ url: URL, sendOriginal: Bool, provider: ProviderID = .openAI, viaVPS: Bool = false) throws -> PreparedComposerFile {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        let original = sendOriginal && canSendOriginal(ext, provider: provider, viaVPS: viaVPS)
        let bytes = try ImagePreparation.readSelectedFile(url, maxBytes: original ?
                                                         VPSDocument.maximumBytes : ImagePreparation.maximumInput)
        if original, viaVPS { return .document(try VPSDocument(name: name, data: bytes)) }
        // iOS providers don't always supply an accurate extension. Verify actual image bytes.
        if ext != "pdf", let image = try? ImagePreparation.prepare(bytes, name: name) { return .image(image) }
        if original {
            guard let mime = UTType(filenameExtension: ext)?.preferredMIMEType else { throw FileError.unsupported }
            return .provider(try ProviderInputFile(name: name, mimeType: mime, data: bytes))
        }
        if let type = UTType(filenameExtension: ext),
           type.conforms(to: .archive) || type.conforms(to: .movie) || type.conforms(to: .audio) {
            throw FileError.unsupported
        }
        return .text(ComposerTextFile(name: name, text: try text(bytes, filename: name), bytes: bytes.count))
    }
}
