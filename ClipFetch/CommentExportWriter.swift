import Foundation

struct CommentExportWriter {
    let downloadsURL: URL
    private let fileManager: FileManager

    init(downloadsURL: URL, fileManager: FileManager = .default) {
        self.downloadsURL = downloadsURL
        self.fileManager = fileManager
    }

    func saveOriginal(
        _ entries: [CommentEntry],
        source: DiscussionSource,
        title: String,
        videoID: String,
        author: YouTubeAuthor
    ) throws -> CommentExportResult {
        let folder = try createOutputFolder(title: title, videoID: videoID)
        let originalURL = folder.appendingPathComponent("\(sanitize(author.fileComponent)).original.txt")

        do {
            try Data(CommentEntryRenderer.renderOriginal(entries, source: source).utf8)
                .write(to: originalURL, options: .atomic)
            return CommentExportResult(
                folderURL: folder,
                originalURL: originalURL,
                translatedURL: nil,
                entryCount: entries.count
            )
        } catch {
            try? fileManager.removeItem(at: folder)
            throw CommentExportError.saveFailed(error.localizedDescription)
        }
    }

    func saveTranslated(
        _ entries: [CommentEntry],
        source: DiscussionSource,
        author: YouTubeAuthor,
        translations: [String: String],
        alongside result: CommentExportResult
    ) throws -> CommentExportResult {
        let translatedURL = result.folderURL
            .appendingPathComponent("\(sanitize(author.fileComponent)).zh-Hant.txt")
        let temporaryURL = result.folderURL
            .appendingPathComponent(".\(translatedURL.lastPathComponent).partial-\(UUID().uuidString)")

        do {
            let rendered = try CommentEntryRenderer.renderTranslated(entries, source: source, translations: translations)
            try Data(rendered.utf8).write(to: temporaryURL, options: .atomic)
            try fileManager.moveItem(at: temporaryURL, to: translatedURL)
            return CommentExportResult(
                folderURL: result.folderURL,
                originalURL: result.originalURL,
                translatedURL: translatedURL,
                entryCount: result.entryCount
            )
        } catch let error as CommentExportError {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw CommentExportError.saveFailed(error.localizedDescription)
        }
    }

    private func createOutputFolder(title: String, videoID: String) throws -> URL {
        do {
            try fileManager.createDirectory(at: downloadsURL, withIntermediateDirectories: true)
            let baseName = "\(sanitize(title)) [\(sanitize(videoID))]"
            var suffix = 1
            var folder = downloadsURL.appendingPathComponent(baseName, isDirectory: true)
            while fileManager.fileExists(atPath: folder.path) {
                suffix += 1
                folder = downloadsURL.appendingPathComponent("\(baseName) (\(suffix))", isDirectory: true)
            }
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
            return folder
        } catch {
            throw CommentExportError.saveFailed(error.localizedDescription)
        }
    }

    private func sanitize(_ value: String) -> String {
        let invalidCharacters = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:?%*|\"<>"))
        let sanitized = value.components(separatedBy: invalidCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitized.isEmpty, sanitized != ".", sanitized != ".." else {
            return "Untitled"
        }

        var result = ""
        for character in sanitized {
            let next = result + String(character)
            guard next.utf8.count <= 120 else { break }
            result = next
        }
        return result.isEmpty ? "Untitled" : result
    }
}
