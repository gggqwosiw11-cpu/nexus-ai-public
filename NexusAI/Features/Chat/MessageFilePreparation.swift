import Foundation
import PDFKit

enum MessageFilePreparation {
    enum FileError: LocalizedError {
        case noText
        var errorDescription: String? { "Choose a PDF with selectable text or a UTF-8 text file." }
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
