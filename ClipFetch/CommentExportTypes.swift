import Combine
import Foundation

@MainActor
final class ActiveOperation: ObservableObject {
    @Published private(set) var isActive = false

    func acquire() -> Bool {
        guard !isActive else { return false }
        isActive = true
        return true
    }

    func release() {
        isActive = false
    }
}

enum ClipFetchMode: String, CaseIterable, Identifiable, Sendable {
    case videoDownload
    case commentsAndLiveChat

    var id: Self { self }

    var title: String {
        switch self {
        case .videoDownload:
            "Video Download"
        case .commentsAndLiveChat:
            "Comments & Live Chat"
        }
    }
}

enum DiscussionSource: String, CaseIterable, Identifiable, Sendable {
    case liveChatReplay
    case videoComments

    var id: Self { self }

    var title: String {
        switch self {
        case .liveChatReplay:
            "Live Chat Replay"
        case .videoComments:
            "Video Comments"
        }
    }
}

enum YouTubeAuthor: Equatable, Hashable, Sendable {
    case handle(String)
    case channelID(String)

    init?(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        if value.hasPrefix("@") {
            let handle = String(value.dropFirst())
            guard !handle.isEmpty,
                  !handle.contains(where: { $0.isWhitespace || "/?#".contains($0) }) else {
                return nil
            }
            self = .handle(handle)
        } else {
            let channelID = value.dropFirst(2)
            guard value.hasPrefix("UC"),
                  !channelID.isEmpty,
                  channelID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
                return nil
            }
            self = .channelID(value)
        }
    }

    var displayName: String {
        switch self {
        case .handle(let handle):
            "@\(handle)"
        case .channelID(let channelID):
            channelID
        }
    }

    var fileComponent: String {
        switch self {
        case .handle(let handle):
            handle
        case .channelID(let channelID):
            channelID
        }
    }

    func matches(
        authorHandle: String?,
        authorChannelID: String?,
        resolvedChannelID: String? = nil
    ) -> Bool {
        switch self {
        case .handle(let expected):
            if let resolvedChannelID {
                return authorChannelID == resolvedChannelID
            }
            guard let authorHandle else { return false }
            return Self.normalizeHandle(authorHandle) == Self.normalizeHandle(expected)
        case .channelID(let expected):
            return authorChannelID == expected
        }
    }

    private static func normalizeHandle(_ handle: String) -> String {
        var normalized = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("@") {
            normalized.removeFirst()
        }
        return normalized.lowercased()
    }
}

struct CommentEntry: Equatable, Sendable {
    let id: String
    let parentID: String?
    let authorHandle: String?
    let authorChannelID: String?
    let text: String
    let publishedAt: Date?
    let videoOffsetTimeMsec: Int64?
    let parentText: String?

    var authorLabel: String {
        authorHandle ?? authorChannelID ?? "Unknown Author"
    }
}

struct FetchedDiscussion: Equatable, Sendable {
    let title: String
    let videoID: String
    let entries: [CommentEntry]
}

enum CommentExportStage: Equatable, Sendable {
    case fetching
    case filtering
    case translating(completed: Int, total: Int)
    case saving
    case cancelling
}

struct CommentExportProgress: Equatable, Sendable {
    let stage: CommentExportStage
    let matchedCount: Int?
}

struct CommentExportResult: Equatable, Sendable {
    let folderURL: URL
    let originalURL: URL
    let translatedURL: URL?
    let entryCount: Int
}

enum CommentExportError: LocalizedError, Equatable, Sendable {
    case bundledToolUnavailable
    case commandFailed(String)
    case activeLiveChat
    case sourceUnavailable
    case malformedSource(String)
    case authorNotFound(YouTubeAuthor)
    case saveFailed(String)
    case translatedSaveFailed(CommentExportResult, String)
    case missingOpenRouterKey
    case translationFailed(CommentExportResult, String)
    case cancelled(CommentExportResult?)
    case noTranslationToRetry

    var errorDescription: String? {
        switch self {
        case .bundledToolUnavailable:
            "Bundled yt-dlp is unavailable. Reinstall ClipFetch and try again."
        case .commandFailed:
            "ClipFetch couldn’t fetch this Discussion Source. Check that it is publicly available and try again."
        case .activeLiveChat:
            "Live Chat Replay is unavailable while the stream is active. Wait until it ends and try again."
        case .sourceUnavailable:
            "The selected Discussion Source is unavailable or comments are disabled."
        case .malformedSource:
            "ClipFetch received an unexpected Discussion Source response. Try again."
        case .authorNotFound(let author):
            "No entries by \(author.displayName) were found in the selected Discussion Source."
        case .translatedSaveFailed:
            "ClipFetch couldn’t save the translation. Check the folder and retry saving without using more credits."
        case .saveFailed:
            "ClipFetch couldn’t save the Comments and Live Chat Export to Downloads. Check the folder and try again."
        case .missingOpenRouterKey:
            "Add an OpenRouter API key in Settings before enabling translation."
        case .translationFailed:
            "OpenRouter translation failed. Original Entries were saved; Retry Translation to try again."
        case .cancelled:
            "Comments and Live Chat Export cancelled."
        case .noTranslationToRetry:
            "There is no translation available to retry in this app session."
        }
    }

    var diagnostics: String? {
        switch self {
        case .commandFailed(let diagnostics), .malformedSource(let diagnostics), .saveFailed(let diagnostics):
            diagnostics.isEmpty ? nil : diagnostics
        case .translationFailed(_, let diagnostics), .translatedSaveFailed(_, let diagnostics):
            diagnostics.isEmpty ? nil : diagnostics
        default:
            nil
        }
    }
}

struct CommentExportRequest: Equatable, Sendable {
    let sourceURL: URL
    let source: DiscussionSource
    let author: YouTubeAuthor
    let translate: Bool
}

enum TranslationError: LocalizedError, Sendable {
    case requestFailed(String)
    case httpStatus(Int, String)
    case malformedResponse(String)
    case invalidBatch(String)

    var errorDescription: String? {
        switch self {
        case .requestFailed(let message), .httpStatus(_, let message), .malformedResponse(let message), .invalidBatch(let message):
            message
        }
    }
}

@MainActor
protocol CommentExportClient {
    var hasTranslationKey: Bool { get }

    func start(
        _ request: CommentExportRequest,
        onProgress: @escaping @Sendable (CommentExportProgress) -> Void
    ) async throws -> CommentExportResult
    func retryTranslation(
        onProgress: @escaping @Sendable (CommentExportProgress) -> Void
    ) async throws -> CommentExportResult
    func discardRetry()
    func cancel()
}
