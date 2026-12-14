import ImageIO
import UIKit

enum ImagePreparation {
    static let maximumInput = 30 * 1024 * 1024
    static let maximumImage = 2 * 1024 * 1024
    static let maximumCount = 4
    static let maximumRequestImages = 12 * 1024 * 1024

    static func readSelectedFile(_ url: URL, maxBytes: Int = maximumInput) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
            result = Result {
                let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard info.isRegularFile == true else { throw WorkspaceError.invalidImage }
                if let length = info.fileSize, length > maxBytes { throw WorkspaceError.fileTooLarge }
                let reader = try FileHandle(forReadingFrom: file)
                defer { try? reader.close() }
                let bytes = try reader.read(upToCount: maxBytes + 1) ?? Data()
                guard bytes.count <= maxBytes else { throw WorkspaceError.fileTooLarge }
                return bytes
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw WorkspaceError.invalidImage }
        return try result.get()
    }

    static func prepare(_ data: Data, name: String) throws -> StagedImage {
        guard data.count <= maximumInput else { throw WorkspaceError.fileTooLarge }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw WorkspaceError.invalidImage
        }
        return try encode(UIImage(cgImage: thumbnail), name: name)
    }

    static func prepare(_ image: UIImage, name: String) throws -> StagedImage {
        let scale = min(1, 1600 / max(image.size.width, image.size.height))
        let size = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return try encode(resized, name: name)
    }

    private static func encode(_ image: UIImage, name: String) throws -> StagedImage {
        for quality in [0.83, 0.65, 0.45, 0.25] as [CGFloat] {
            if let output = image.jpegData(compressionQuality: quality), output.count <= maximumImage {
                return StagedImage(
                    attachment: Attachment(name: String(name.prefix(120)), bytes: output.count),
                    data: output
                )
            }
        }
        throw WorkspaceError.fileTooLarge
    }
}
