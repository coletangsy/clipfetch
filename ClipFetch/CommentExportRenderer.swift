import Foundation

enum CommentEntryRenderer {
    static func renderOriginal(_ entries: [CommentEntry], source: DiscussionSource) -> String {
        render(entries, source: source) { $0.text }
    }

    static func renderTranslated(
        _ entries: [CommentEntry],
        source: DiscussionSource,
        translations: [String: String]
    ) throws -> String {
        guard entries.allSatisfy({ translations[$0.id] != nil }) else {
            throw CommentExportError.malformedSource("The translation response did not include every entry.")
        }
        return render(entries, source: source) { translations[$0.id]! }
    }

    private static func render(
        _ entries: [CommentEntry],
        source: DiscussionSource,
        text: (CommentEntry) -> String
    ) -> String {
        let lines = entries.map { entry in
            let timestamp: String
            switch source {
            case .liveChatReplay:
                let milliseconds = max(0, entry.videoOffsetTimeMsec ?? 0)
                let seconds = Int(milliseconds / 1_000)
                timestamp = String(format: "%d:%02d:%02d", seconds / 3_600, (seconds / 60) % 60, seconds % 60)
            case .videoComments:
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime]
                timestamp = formatter.string(from: entry.publishedAt ?? .distantPast)
            }
            return "[\(timestamp)] [\(entry.authorLabel)] \(text(entry))"
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n\n") + "\n"
    }
}
