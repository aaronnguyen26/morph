import AppKit
import Foundation
import PDFKit

public struct MorphChatAttachment: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case image
        case pdf
        case text
        case other
    }

    public let id: UUID
    public let fileName: String
    public let filePath: String
    public let fileSizeBytes: Int64
    public let kind: Kind

    public init(
        id: UUID = UUID(),
        fileName: String,
        filePath: String,
        fileSizeBytes: Int64,
        kind: Kind
    ) {
        self.id = id
        self.fileName = fileName
        self.filePath = filePath
        self.fileSizeBytes = fileSizeBytes
        self.kind = kind
    }
}

public struct MorphPendingAttachment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let url: URL
    public let fileName: String
    public let fileSizeBytes: Int64
    public let kind: MorphChatAttachment.Kind
    public let extractedText: String?

    public var chatAttachment: MorphChatAttachment {
        MorphChatAttachment(
            id: id,
            fileName: fileName,
            filePath: url.path,
            fileSizeBytes: fileSizeBytes,
            kind: kind
        )
    }

    public init(
        id: UUID = UUID(),
        url: URL,
        fileName: String,
        fileSizeBytes: Int64,
        kind: MorphChatAttachment.Kind,
        extractedText: String? = nil
    ) {
        self.id = id
        self.url = url
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
        self.kind = kind
        self.extractedText = extractedText
    }
}

public enum MorphAttachmentProcessor {
    public static let maxFileSizeBytes: Int64 = 25 * 1024 * 1024

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "webp", "gif"
    ]

    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "csv", "tsv", "json", "xml",
        "yaml", "yml", "swift", "py", "js", "ts", "tsx", "jsx",
        "html", "css", "sh", "log", "rtf", "toml", "ini", "sql"
    ]

    public static func validatedFileSize(
        at url: URL,
        maxBytes: Int64 = maxFileSizeBytes
    ) -> Int64? {
        guard maxBytes >= 0 else { return nil }
        let resolvedURL = url.resolvingSymlinksInPath()
        guard let values = try? resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true else {
            return nil
        }
        let fileSizeBytes: Int64
        if let size = values.fileSize {
            fileSizeBytes = Int64(size)
        } else if let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value {
            fileSizeBytes = size
        } else {
            return nil
        }
        guard fileSizeBytes >= 0, fileSizeBytes <= maxBytes else {
            return nil
        }
        return fileSizeBytes
    }

    public static func loadAttachment(
        from url: URL,
        maxExtractedCharacters: Int = 24_000
    ) -> MorphPendingAttachment {
        let id = UUID()
        let fileName = url.lastPathComponent
        guard let fileSizeBytes = validatedFileSize(at: url) else {
            return MorphPendingAttachment(
                id: id,
                url: url,
                fileName: fileName,
                fileSizeBytes: 0,
                kind: .other,
                extractedText: nil
            )
        }
        let kind = classifyKind(for: url)

        var resolvedURL = url
        var extractedText: String?

        switch kind {
        case .pdf:
            extractedText = extractPDFText(from: url, maxCharacters: maxExtractedCharacters)
        case .text:
            extractedText = extractText(from: url, maxCharacters: maxExtractedCharacters)
        case .image:
            resolvedURL = stageImageIfNeeded(from: url, id: id, fileName: fileName)
        case .other:
            break
        }

        return MorphPendingAttachment(
            id: id,
            url: resolvedURL,
            fileName: fileName,
            fileSizeBytes: fileSizeBytes,
            kind: kind,
            extractedText: extractedText
        )
    }

    public static func formatAttachmentsPromptContext(_ attachments: [MorphPendingAttachment]) -> String {
        guard !attachments.isEmpty else { return "" }
        return attachments.map { attachment in
            let formattedSize = formattedByteCount(attachment.fileSizeBytes)
            if let extractedText = attachment.extractedText, !extractedText.isEmpty {
                return "[Attached File: \(attachment.fileName) (\(formattedSize))]\n```text\n\(extractedText)\n```"
            }
            if attachment.kind == .image {
                return "[Attached Image: \(attachment.fileName) (\(formattedSize)) at file://\(attachment.url.path)]"
            }
            return "[Attached File: \(attachment.fileName) (\(formattedSize)) at \(attachment.url.path)]"
        }.joined(separator: "\n\n")
    }

    public static func formattedByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private static func classifyKind(for url: URL) -> MorphChatAttachment.Kind {
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) {
            return .image
        }
        if ext == "pdf" {
            return .pdf
        }
        if textExtensions.contains(ext) {
            return .text
        }
        return .other
    }

    private static func extractPDFText(from url: URL, maxCharacters: Int) -> String? {
        guard let document = PDFDocument(url: url) else { return nil }
        var pages: [String] = []
        pages.reserveCapacity(document.pageCount)
        for index in 0..<document.pageCount {
            guard let pageText = document.page(at: index)?.string else { continue }
            let trimmed = pageText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                pages.append(trimmed)
            }
        }
        guard !pages.isEmpty else { return nil }
        return truncate(pages.joined(separator: "\n\n"), maxCharacters: maxCharacters)
    }

    private static func extractText(from url: URL, maxCharacters: Int) -> String? {
        let raw: String?
        if url.pathExtension.lowercased() == "rtf" {
            raw = (try? NSAttributedString(
                url: url,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil
            ))?.string
        } else {
            raw = try? String(contentsOf: url, encoding: .utf8)
        }
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return truncate(trimmed, maxCharacters: maxCharacters)
    }

    private static func stageImageIfNeeded(from url: URL, id: UUID, fileName: String) -> URL {
        let nodeRoot = MorphMiniComputer.nodeHomeURL().standardizedFileURL
        let sourceURL = url.standardizedFileURL
        if sourceURL.path == nodeRoot.path || sourceURL.path.hasPrefix(nodeRoot.path + "/") {
            return url
        }

        let attachmentsDir = nodeRoot.appendingPathComponent("attachments", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
            let destinationURL = attachmentsDir.appendingPathComponent("\(id.uuidString)-\(fileName)")
            try FileManager.default.copyItem(at: url, to: destinationURL)
            return destinationURL
        } catch {
            return url
        }
    }

    private static func truncate(_ text: String, maxCharacters: Int) -> String {
        guard maxCharacters > 0 else { return "" }
        guard text.count > maxCharacters else { return text }
        return String(text.prefix(maxCharacters))
    }
}
