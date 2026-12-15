import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

extension AIModel {
    var isImageGenerationModel: Bool {
        switch provider {
        case .openAI: return id.hasPrefix("gpt-image-")
        case .gemini: return id.hasPrefix("gemini-") && (id.contains("-image") || id.contains("-nano-banana"))
        case .anthropic: return false
        }
    }
}

/// A verified output, never a URL, provider credential or caller-controlled disk path.
struct GeneratedMedia: Equatable {
    static let maximumBytes = 8 * 1024 * 1024
    static let maximumTotalBytes = 16 * 1024 * 1024
    static let maximumCount = 8
    let name: String
    let mimeType: String
    let data: Data
    var isImage: Bool { mimeType.hasPrefix("image/") }

    private static let extensions = [
        "image/png": "png", "image/jpeg": "jpg", "image/webp": "webp", "image/heic": "heic",
        "image/heif": "heif", "image/gif": "gif", "application/pdf": "pdf",
        "application/zip": "zip", "text/plain": "txt", "text/csv": "csv",
        "text/markdown": "md", "application/json": "json",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx"
    ]

    init(name: String, mimeType: String, data: Data) throws {
        guard !data.isEmpty, name.utf8.count <= 4096, mimeType.utf8.count <= 256 else { throw ProviderError.invalidMedia }
        guard data.count <= Self.maximumBytes else { throw ProviderError.mediaTooLarge }
        let leaf = (name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        var type = mimeType.lowercased().components(separatedBy: ";")[0].trimmingCharacters(in: .whitespaces)
        if type == "application/octet-stream" || type.isEmpty {
            let ext = (leaf as NSString).pathExtension.lowercased()
            type = Self.extensions.first { $0.value == ext }?.key ?? (ext == "jpeg" ? "image/jpeg" : "")
        }
        if type == "image/jpg" { type = "image/jpeg" }
        if type == "text/html" { type = "text/plain" }
        if type.hasPrefix("image/") || type.isEmpty {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let identifier = CGImageSourceGetType(source),
                  let actual = UTType(identifier as String)?.preferredMIMEType,
                  actual.hasPrefix("image/"), Self.extensions[actual] != nil,
                  type == actual || type.isEmpty || type == "image/*",
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int,
                  let height = info[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= 8192, height <= 8192, width * height <= 24_000_000,
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
            else { throw ProviderError.invalidMedia }
            type = actual
        } else if type == "application/pdf" {
            guard data.starts(with: "%PDF-".utf8), let provider = CGDataProvider(data: data as CFData), CGPDFDocument(provider) != nil else {
                throw ProviderError.invalidMedia
            }
        } else if type.hasPrefix("text/") || type == "application/json" {
            guard !data.contains(0), String(data: data, encoding: .utf8) != nil else { throw ProviderError.invalidMedia }
        } else {
            guard Self.extensions[type] != nil, data.starts(with: [0x50, 0x4b, 0x03, 0x04]) else {
                throw ProviderError.invalidMedia
            }
        }
        guard let ext = Self.extensions[type] else { throw ProviderError.invalidMedia }
        let forbidden = CharacterSet.controlCharacters.union(.illegalCharacters)
            .union(CharacterSet(charactersIn: ":/\\\u{202a}\u{202b}\u{202c}\u{202d}\u{202e}\u{2066}\u{2067}\u{2068}\u{2069}"))
        let stem = (leaf as NSString).deletingPathExtension.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var title = ""
        for character in stem.prefix(100) {
            guard title.utf8.count + character.utf8.count <= 180 else { break }
            title.append(character)
        }
        self.name = (title.isEmpty ? "Generated" : title) + "." + ext
        self.mimeType = type
        self.data = data
    }
}

/// Accumulate only structured provider outputs. Endpoints in prose/Markdown are never fetched.
struct MediaBatch {
    private enum Source {
        case base64(String)
        case download(URLRequest)
    }
    private var items: [(name: String, type: String, source: Source)] = []
    private var encodedBytes = 0
    var isEmpty: Bool { items.isEmpty }

    mutating func add(_ value: String, name: String = "", type: String = "",
                      origin: URL? = nil, isImage: Bool = false) throws {
        guard items.count < GeneratedMedia.maximumCount else { throw ProviderError.mediaTooLarge }
        var mime = type
        var filename = name
        var encoded = value
        if value.hasPrefix("data:") {
            guard let comma = value.prefix(150).firstIndex(of: ",") else { throw ProviderError.invalidMedia }
            let header = value[..<comma].dropFirst(5)
            guard header.hasSuffix(";base64") else { throw ProviderError.invalidMedia }
            mime = String(header.dropLast(7))
            encoded = String(value[value.index(after: comma)...])
        } else if value.prefix(8).lowercased() == "https://" {
            guard value.utf8.count <= 8192, let origin, let url = URL(string: value),
                  url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, url.fragment == nil,
                  let host = url.host?.lowercased(), host == origin.host?.lowercased(),
                  (url.port ?? 443) == (origin.port ?? 443) else { throw ProviderError.mediaOrigin }
            // Same-origin HTTPS only. Never copy a chat API key, custom header or cookie.
            if filename.isEmpty { filename = "Generated." + url.pathExtension }
            if isImage { mime = "image/*" }
            try download(URLRequest(url: url), name: filename, type: mime)
            return
        }
        if isImage {
            guard mime.isEmpty || mime.lowercased().hasPrefix("image/") else { throw ProviderError.invalidMedia }
            mime = "image/*"
        }
        guard !encoded.isEmpty else { throw ProviderError.invalidMedia }
        guard encoded.utf8.count <= ((GeneratedMedia.maximumBytes + 2) / 3) * 4 else {
            throw ProviderError.mediaTooLarge
        }
        encodedBytes += encoded.utf8.count
        guard encodedBytes <= (GeneratedMedia.maximumTotalBytes / 3 + GeneratedMedia.maximumCount) * 4 else {
            throw ProviderError.mediaTooLarge
        }
        items.append((filename, mime, .base64(encoded)))
    }

    mutating func download(_ request: URLRequest, name: String, type: String) throws {
        guard items.count < GeneratedMedia.maximumCount else { throw ProviderError.mediaTooLarge }
        items.append((name, type, .download(request)))
    }

    func resolve(using transport: ProviderTransport) async throws -> [GeneratedMedia] {
        var media: [GeneratedMedia] = []
        var remaining = GeneratedMedia.maximumTotalBytes
        for item in items {
            try Task.checkCancellation()
            let data: Data
            switch item.source {
            case .base64(let base64):
                guard let decoded = Data(base64Encoded: base64) else { throw ProviderError.invalidMedia }
                data = decoded
            case .download(let request):
                data = try await transport.binary(request, maximumBytes: min(remaining, GeneratedMedia.maximumBytes))
            }
            guard data.count <= remaining else { throw ProviderError.mediaTooLarge }
            remaining -= data.count
            media.append(try GeneratedMedia(name: item.name, mimeType: item.type, data: data))
        }
        try Task.checkCancellation()
        return media
    }

    @MainActor
    func finish(using transport: ProviderTransport, emit: (GenerationEvent) -> Void) async throws {
        for item in try await resolve(using: transport) { emit(.media(item)) }
        emit(.completed)
    }

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 200 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
}
