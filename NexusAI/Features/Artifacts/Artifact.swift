import Foundation

struct Artifact: Identifiable {
    enum Kind: String {
        case html = "HTML", svg = "SVG", mermaid = "Mermaid", chart = "Chart"
        case code = "Code", markdown = "Markdown", document = "Document"

        init(language: String) {
            switch language {
            case "html", "htm": self = .html
            case "svg": self = .svg
            case "mermaid", "mmd": self = .mermaid
            case "chart": self = .chart
            case "md", "markdown": self = .markdown
            case "document", "text", "txt", "plaintext": self = .document
            default: self = .code
            }
        }

        var symbol: String {
            switch self {
            case .html: return "globe"
            case .svg: return "square.on.circle"
            case .mermaid: return "flowchart"
            case .chart: return "chart.bar"
            case .code: return "chevron.left.forwardslash.chevron.right"
            case .markdown: return "text.alignleft"
            case .document: return "doc.text"
            }
        }
    }

    let conversationID: UUID
    let messageID: UUID
    let index: Int
    let title: String
    let language: String
    let source: String
    var kind: Kind { Kind(language: language) }
    var id: String { "\(messageID)-\(index)" }
    var label: String { kind == .code && !language.isEmpty ? language : kind.rawValue }

    static func extract(_ message: Message, in conversation: Conversation) -> [Artifact] {
        guard message.role == .assistant, message.status == .complete, !message.text.isEmpty else { return [] }
        var items: [Artifact] = []
        func append(_ language: String, _ text: String) {
            let index = items.count
            let title = index == 0 ? conversation.title : "\(conversation.title) · \(index + 1)"
            items.append(Artifact(conversationID: conversation.id, messageID: message.id, index: index,
                                  title: title, language: language,
                                  source: message.artifactEdits?[String(index)] ?? text))
        }
        var fence = ""
        var language = ""
        var lines: [String] = []
        for line in message.text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isEmpty {
                guard let marker = trimmed.first, marker == "~" || marker == "\u{60}",
                      trimmed.prefix(while: { $0 == marker }).count >= 3 else { continue }
                fence = String(trimmed.prefix { $0 == marker })
                language = String(trimmed.dropFirst(fence.count).split(whereSeparator: \.isWhitespace).first ?? "").lowercased()
            } else if trimmed.hasPrefix(fence) && trimmed.allSatisfy({ $0 == fence.first }) {
                if !lines.isEmpty { append(language, lines.joined(separator: "\n")) }
                lines.removeAll()
                fence = ""
            } else {
                lines.append(line)
            }
        }
        if items.isEmpty {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let type = text.hasPrefix("<svg") ? "svg" : text.hasPrefix("<html") || text.hasPrefix("<!doctype html") ? "html" : "md"
            append(type, message.text)
        }
        return items
    }
}

struct ArtifactPoint: Decodable, Equatable {
    let label: String
    let value: Double

    static func parse(_ source: String) -> [Self]? {
        guard let data = try? JSONDecoder().decode([Self].self, from: Data(source.utf8)),
              (1...200).contains(data.count), data.allSatisfy({ !$0.label.isEmpty && $0.value.isFinite }) else { return nil }
        return data
    }
}
