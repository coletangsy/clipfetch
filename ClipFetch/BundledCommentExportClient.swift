import Foundation

@MainActor
final class BundledCommentExportClient: CommentExportClient {
    private struct TranslationContext {
        let entries: [CommentEntry]
        let source: DiscussionSource
        let author: YouTubeAuthor
        let result: CommentExportResult
        var translations: [String: String]?
    }

    private let fetcher: YTDLPCommentFetcher
    private let writer: CommentExportWriter
    private let credentialStore: any CredentialStore
    private let session: URLSession
    private var retryContext: TranslationContext?
    private var activeTranslator: OpenRouterTranslationClient?
    private var isFetching = false

    init(
        fetcher: YTDLPCommentFetcher = YTDLPCommentFetcher(),
        downloadsURL: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0],
        credentialStore: any CredentialStore = KeychainCredentialStore(),
        session: URLSession = .shared
    ) {
        self.fetcher = fetcher
        writer = CommentExportWriter(downloadsURL: downloadsURL)
        self.credentialStore = credentialStore
        self.session = session
    }

    var hasTranslationKey: Bool {
        guard let value = credentialStore.value() else { return false }
        return !value.isEmpty
    }

    func start(
        _ request: CommentExportRequest,
        onProgress: @escaping @Sendable (CommentExportProgress) -> Void
    ) async throws -> CommentExportResult {
        discardRetry()
        let apiKey = request.translate ? credentialStore.value() : nil
        guard !request.translate || !(apiKey?.isEmpty ?? true) else {
            throw CommentExportError.missingOpenRouterKey
        }
        let discussion: FetchedDiscussion
        let resolvedChannelID: String?
        do {
            isFetching = true
            defer { isFetching = false }
            discussion = try await fetcher.fetch(request, onProgress: onProgress)
            if request.source == .liveChatReplay, case .handle = request.author {
                guard let channelID = try await fetcher.resolveChannelID(for: request.author) else {
                    throw CommentExportError.authorNotFound(request.author)
                }
                resolvedChannelID = channelID
            } else {
                resolvedChannelID = nil
            }
        } catch is CancellationError {
            throw CommentExportError.cancelled(nil)
        }

        onProgress(CommentExportProgress(stage: .filtering, matchedCount: nil))
        let entries = CommentExportParser.matchingEntries(
            in: discussion,
            for: request.author,
            resolvedChannelID: resolvedChannelID
        )
        guard !entries.isEmpty else {
            throw CommentExportError.authorNotFound(request.author)
        }

        onProgress(CommentExportProgress(stage: .saving, matchedCount: entries.count))
        let original = try writer.saveOriginal(
            entries,
            source: request.source,
            title: discussion.title,
            videoID: discussion.videoID,
            author: request.author
        )
        guard request.translate else { return original }

        let context = TranslationContext(entries: entries, source: request.source, author: request.author, result: original)
        return try await finishTranslation(context, apiKey: apiKey, onProgress: onProgress)
    }

    func retryTranslation(
        onProgress: @escaping @Sendable (CommentExportProgress) -> Void
    ) async throws -> CommentExportResult {
        guard let context = retryContext else {
            throw CommentExportError.noTranslationToRetry
        }
        let key = context.translations == nil ? credentialStore.value() : nil
        return try await finishTranslation(context, apiKey: key, onProgress: onProgress)
    }

    private func finishTranslation(
        _ context: TranslationContext,
        apiKey: String?,
        onProgress: @escaping @Sendable (CommentExportProgress) -> Void
    ) async throws -> CommentExportResult {
        let translations: [String: String]
        if let cached = context.translations {
            translations = cached
        } else {
            guard let apiKey, !apiKey.isEmpty else {
                throw CommentExportError.translationFailed(context.result, CommentExportError.missingOpenRouterKey.localizedDescription)
            }
            let translator = OpenRouterTranslationClient(apiKey: apiKey, session: session)
            activeTranslator = translator
            defer { activeTranslator = nil }
            do {
                translations = try await translator.translate(context.entries, onProgress: onProgress)
            } catch is CancellationError {
                discardRetry()
                throw CommentExportError.cancelled(context.result)
            } catch {
                retryContext = context
                throw CommentExportError.translationFailed(context.result, error.localizedDescription)
            }
        }

        onProgress(CommentExportProgress(stage: .saving, matchedCount: context.entries.count))
        do {
            let result = try writer.saveTranslated(
                context.entries,
                source: context.source,
                author: context.author,
                translations: translations,
                alongside: context.result
            )
            discardRetry()
            return result
        } catch {
            retryContext = context
            retryContext?.translations = translations
            throw CommentExportError.translatedSaveFailed(context.result, (error as? CommentExportError)?.diagnostics ?? error.localizedDescription)
        }
    }

    func discardRetry() {
        retryContext = nil
    }

    func cancel() {
        if isFetching {
            fetcher.cancel()
        }
        activeTranslator?.cancel()
    }
}
