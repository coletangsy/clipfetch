import Combine
import Foundation

@MainActor
final class CommentExport: ObservableObject {
    enum Retry: Equatable {
        case export
        case translation(CommentExportResult)
        case save(CommentExportResult)
    }

    enum State: Equatable {
        case urlEntry
        case exporting(CommentExportProgress)
        case completed(CommentExportResult)
        case failed(message: String, diagnostics: String?, retry: Retry)
        case cancelled(CommentExportResult?)
    }

    @Published private(set) var sourceURL = ""
    @Published private(set) var discussionSource = DiscussionSource.liveChatReplay
    @Published private(set) var author = ""
    @Published private(set) var translate = true
    @Published private(set) var state = State.urlEntry {
        didSet {
            switch state {
            case .urlEntry, .cancelled:
                client.discardRetry()
            default:
                break
            }
        }
    }

    private let client: any CommentExportClient
    private let operation: ActiveOperation
    private var activeRequest = UUID()
    private var lastRequest: CommentExportRequest?
    private var cancellationRequested = false

    init(
        client: any CommentExportClient,
        operation: ActiveOperation
    ) {
        self.client = client
        self.operation = operation
    }

    convenience init(client: any CommentExportClient) {
        self.init(client: client, operation: ActiveOperation())
    }

    convenience init(operation: ActiveOperation) {
        self.init(client: BundledCommentExportClient(), operation: operation)
    }

    convenience init() {
        self.init(client: BundledCommentExportClient(), operation: ActiveOperation())
    }

    var canStart: Bool {
        guard !operation.isActive,
              let sourceURL = SourceURL.parse(sourceURL),
              Self.isYouTube(sourceURL),
              YouTubeAuthor(author) != nil else {
            return false
        }
        return !translate || client.hasTranslationKey
    }

    var validationMessage: String? {
        guard !sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let url = SourceURL.parse(sourceURL) else {
            return "Enter an http(s) Source URL."
        }
        guard Self.isYouTube(url) else {
            return "Comments & Live Chat supports YouTube URLs only."
        }
        guard YouTubeAuthor(author) != nil else {
            return "Enter one @handle or UC… external channel ID."
        }
        guard !translate || client.hasTranslationKey else {
            return "Add an OpenRouter API key in Settings or turn off translation."
        }
        return nil
    }

    func updateSourceURL(_ value: String) {
        guard !operation.isActive, sourceURL != value else { return }
        sourceURL = value
        state = .urlEntry
    }

    func selectDiscussionSource(_ value: DiscussionSource) {
        guard !operation.isActive else { return }
        discussionSource = value
    }

    func updateAuthor(_ value: String) {
        guard !operation.isActive else { return }
        author = value
        state = .urlEntry
    }

    func setTranslate(_ value: Bool) {
        guard !operation.isActive else { return }
        translate = value
        state = .urlEntry
    }

    func start() async {
        guard canStart,
              let sourceURL = SourceURL.parse(sourceURL),
              let author = YouTubeAuthor(author),
              operation.acquire() else {
            return
        }

        let request = CommentExportRequest(
            sourceURL: sourceURL,
            source: discussionSource,
            author: author,
            translate: translate
        )
        lastRequest = request
        let requestID = UUID()
        activeRequest = requestID
        cancellationRequested = false
        state = .exporting(CommentExportProgress(stage: .fetching, matchedCount: nil))

        do {
            let result = try await client.start(request) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.receive(progress, for: requestID)
                }
            }
            guard requestID == activeRequest else {
                operation.release()
                return
            }
            if cancellationRequested {
                operation.release()
                state = .cancelled(result)
                return
            }
            operation.release()
            state = .completed(result)
        } catch {
            guard requestID == activeRequest else {
                operation.release()
                return
            }
            if cancellationRequested {
                operation.release()
                state = .cancelled(cancelledResult(from: error))
                return
            }
            operation.release()
            handle(error)
        }
    }

    func retry() async {
        guard case let .failed(_, _, retry) = state else { return }
        if retry != .export {
            await retryTranslation()
            return
        }
        guard let lastRequest, !operation.isActive, operation.acquire() else { return }
        let requestID = UUID()
        activeRequest = requestID
        cancellationRequested = false
        state = .exporting(CommentExportProgress(stage: .fetching, matchedCount: nil))
        do {
            let result = try await client.start(lastRequest) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.receive(progress, for: requestID)
                }
            }
            guard requestID == activeRequest else {
                operation.release()
                return
            }
            if cancellationRequested {
                operation.release()
                state = .cancelled(result)
                return
            }
            operation.release()
            state = .completed(result)
        } catch {
            guard requestID == activeRequest else {
                operation.release()
                return
            }
            if cancellationRequested {
                operation.release()
                state = .cancelled(cancelledResult(from: error))
                return
            }
            operation.release()
            handle(error)
        }
    }

    func retryTranslation() async {
        let progress: CommentExportProgress
        switch state {
        case let .failed(_, _, .translation(result)):
            progress = CommentExportProgress(stage: .translating(completed: 0, total: result.entryCount), matchedCount: result.entryCount)
        case let .failed(_, _, .save(result)):
            progress = CommentExportProgress(stage: .saving, matchedCount: result.entryCount)
        default:
            return
        }
        guard operation.acquire() else { return }
        let requestID = UUID()
        activeRequest = requestID
        cancellationRequested = false
        state = .exporting(progress)
        do {
            let translated = try await client.retryTranslation { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.receive(progress, for: requestID)
                }
            }
            guard requestID == activeRequest else {
                operation.release()
                return
            }
            if cancellationRequested {
                operation.release()
                state = .cancelled(translated)
                return
            }
            operation.release()
            state = .completed(translated)
        } catch {
            guard requestID == activeRequest else {
                operation.release()
                return
            }
            if cancellationRequested {
                operation.release()
                state = .cancelled(cancelledResult(from: error))
                return
            }
            operation.release()
            handle(error)
        }
    }

    func cancel() {
        guard case let .exporting(progress) = state else { return }
        if case .cancelling = progress.stage { return }
        cancellationRequested = true
        state = .exporting(CommentExportProgress(stage: .cancelling, matchedCount: nil))
        client.cancel()
    }

    func showSourceURLEntry() {
        guard !operation.isActive else { return }
        state = .urlEntry
    }

    private func receive(_ progress: CommentExportProgress, for requestID: UUID) {
        guard requestID == activeRequest, case let .exporting(current) = state else { return }
        if case .cancelling = current.stage { return }
        if case .cancelling = progress.stage { return }
        state = .exporting(progress)
    }

    private func cancelledResult(from error: Error) -> CommentExportResult? {
        guard let error = error as? CommentExportError else { return nil }
        switch error {
        case .cancelled(let result):
            return result
        case .translationFailed(let result, _), .translatedSaveFailed(let result, _):
            return result
        default:
            return nil
        }
    }

    private func handle(_ error: Error) {
        if (error as? URLError)?.code == .cancelled {
            state = .cancelled(nil)
            return
        }
        guard let error = error as? CommentExportError else {
            state = .failed(message: "ClipFetch couldn’t export the selected Discussion Source. Try again.", diagnostics: error.localizedDescription, retry: .export)
            return
        }

        switch error {
        case .translatedSaveFailed(let result, _):
            state = .failed(
                message: error.localizedDescription,
                diagnostics: error.diagnostics,
                retry: .save(result)
            )
        case .translationFailed(let result, _):
            state = .failed(
                message: error.errorDescription ?? "OpenRouter translation failed.",
                diagnostics: error.diagnostics,
                retry: .translation(result)
            )
        case .cancelled(let result):
            state = .cancelled(result)
        default:
            state = .failed(
                message: error.errorDescription ?? "ClipFetch couldn’t export the selected Discussion Source.",
                diagnostics: error.diagnostics,
                retry: .export
            )
        }
    }

    private static func isYouTube(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be", "www.youtu.be"].contains(host)
    }
}
