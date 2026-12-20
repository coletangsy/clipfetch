import Foundation

struct YTDLPCommentFetcher: Sendable {
    private let executableURL: URL?
    private let jsRuntimeURL: URL?
    private let temporaryDirectory: URL
    private let processBox = ProcessBox()

    init(
        executableURL: URL? = Bundle.main.url(forResource: "yt-dlp", withExtension: nil),
        jsRuntimeURL: URL? = Bundle.main.url(forResource: "qjs", withExtension: nil),
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        self.executableURL = executableURL
        self.jsRuntimeURL = jsRuntimeURL
        self.temporaryDirectory = temporaryDirectory
    }

    func fetch(
        _ request: CommentExportRequest,
        onProgress: @escaping @Sendable (CommentExportProgress) -> Void
    ) async throws -> FetchedDiscussion {
        let executableURL = executableURL
        let jsRuntimeURL = jsRuntimeURL
        let temporaryDirectory = temporaryDirectory
        let processBox = processBox

        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try Self.fetchSynchronously(
                    request,
                    executableURL: executableURL,
                    jsRuntimeURL: jsRuntimeURL,
                    temporaryDirectory: temporaryDirectory,
                    processBox: processBox,
                    onProgress: onProgress
                )
            }.value
        } onCancel: {
            processBox.terminate()
        }
    }

    func cancel() {
        processBox.terminate()
    }

    func resolveChannelID(for author: YouTubeAuthor) async throws -> String? {
        guard case .handle = author else { return nil }

        let executableURL = executableURL
        let jsRuntimeURL = jsRuntimeURL
        let temporaryDirectory = temporaryDirectory
        let processBox = processBox
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try Self.resolveChannelIDSynchronously(
                    for: author,
                    executableURL: executableURL,
                    jsRuntimeURL: jsRuntimeURL,
                    temporaryDirectory: temporaryDirectory,
                    processBox: processBox
                )
            }.value
        } onCancel: {
            processBox.terminate()
        }
    }

    private static func fetchSynchronously(
        _ request: CommentExportRequest,
        executableURL: URL?,
        jsRuntimeURL: URL?,
        temporaryDirectory: URL,
        processBox: ProcessBox,
        onProgress: @escaping @Sendable (CommentExportProgress) -> Void
    ) throws -> FetchedDiscussion {
        guard let executableURL else {
            throw CommentExportError.bundledToolUnavailable
        }

        return try withTemporaryDirectory(temporaryDirectory) { operationDirectory in
            let fileManager = FileManager.default
            onProgress(CommentExportProgress(stage: .fetching, matchedCount: nil))
            var metadataArguments = commonArguments(jsRuntimeURL: jsRuntimeURL)
            if request.source == .videoComments {
                metadataArguments += [
                    "--write-comments",
                    "--extractor-args", "youtube:comment_sort=new;max_comments=all,all,all,all,all",
                ]
            }
            metadataArguments += ["--dump-single-json", request.sourceURL.absoluteString]
            let metadata = try runTool(
                executableURL: executableURL,
                arguments: metadataArguments,
                operationDirectory: operationDirectory,
                processBox: processBox
            )
            let root = try CommentExportParser.rootObject(from: metadata)
            guard let title = root["title"] as? String,
                  let videoID = root["id"] as? String,
                  !title.isEmpty,
                  !videoID.isEmpty else {
                throw CommentExportError.malformedSource("The yt-dlp response is missing the video title or ID.")
            }

            switch request.source {
            case .videoComments:
                return try CommentExportParser.parseVideoComments(metadata)
            case .liveChatReplay:
                if CommentExportParser.isActiveLiveChat(in: root) {
                    throw CommentExportError.activeLiveChat
                }

                var chatArguments = commonArguments(jsRuntimeURL: jsRuntimeURL)
                chatArguments += [
                    "--write-subs",
                    "--sub-langs", "live_chat",
                    "--sub-format", "json",
                    "--output", operationDirectory.appendingPathComponent("%(id)s.%(ext)s").path,
                    request.sourceURL.absoluteString,
                ]
                _ = try runTool(
                    executableURL: executableURL,
                    arguments: chatArguments,
                    operationDirectory: operationDirectory,
                    processBox: processBox
                )
                let files = try fileManager.contentsOfDirectory(
                    at: operationDirectory,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )
                guard let chatURL = files.first(where: { $0.lastPathComponent.hasSuffix(".live_chat.json") }) else {
                    throw CommentExportError.sourceUnavailable
                }
                do {
                    return try CommentExportParser.parseLiveChat(
                        Data(contentsOf: chatURL),
                        title: title,
                        videoID: videoID
                    )
                } catch let error as CommentExportError {
                    throw error
                } catch {
                    throw CommentExportError.malformedSource(error.localizedDescription)
                }
            }
        }
    }

    private static func resolveChannelIDSynchronously(
        for author: YouTubeAuthor,
        executableURL: URL?,
        jsRuntimeURL: URL?,
        temporaryDirectory: URL,
        processBox: ProcessBox
    ) throws -> String? {
        guard let executableURL else {
            throw CommentExportError.bundledToolUnavailable
        }
        guard case .handle = author else { return nil }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/\(author.displayName)/videos"
        guard let channelURL = components.url else {
            throw CommentExportError.malformedSource("The YouTube Author handle could not be resolved.")
        }

        return try withTemporaryDirectory(temporaryDirectory) { operationDirectory in
            var arguments = [
                "--ignore-config",
                "--skip-download",
                "--quiet",
                "--flat-playlist",
                "--playlist-end", "1",
                "--dump-single-json",
            ]
            if let jsRuntimeURL {
                arguments += ["--js-runtimes", "quickjs:\(jsRuntimeURL.path)"]
            }
            arguments.append(channelURL.absoluteString)

            let data = try runTool(
                executableURL: executableURL,
                arguments: arguments,
                operationDirectory: operationDirectory,
                processBox: processBox
            )
            return CommentExportParser.channelID(in: try CommentExportParser.rootObject(from: data))
        }
    }

    private static func withTemporaryDirectory<T>(
        _ temporaryDirectory: URL,
        operation: (URL) throws -> T
    ) throws -> T {
        let fileManager = FileManager.default
        let operationDirectory = temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: operationDirectory, withIntermediateDirectories: true)
        } catch {
            throw CommentExportError.commandFailed(error.localizedDescription)
        }
        defer { try? fileManager.removeItem(at: operationDirectory) }
        return try operation(operationDirectory)
    }

    private static func commonArguments(jsRuntimeURL: URL?) -> [String] {
        var arguments = ["--ignore-config", "--no-playlist", "--skip-download", "--quiet"]
        if let jsRuntimeURL {
            arguments += ["--js-runtimes", "quickjs:\(jsRuntimeURL.path)"]
        }
        return arguments
    }

    private static func runTool(
        executableURL: URL,
        arguments: [String],
        operationDirectory: URL,
        processBox: ProcessBox
    ) throws -> Data {
        let fileManager = FileManager.default
        let outputURL = operationDirectory.appendingPathComponent("stdout-\(UUID().uuidString).txt")
        let diagnosticsURL = operationDirectory.appendingPathComponent("stderr-\(UUID().uuidString).txt")
        guard fileManager.createFile(atPath: outputURL.path, contents: nil),
              fileManager.createFile(atPath: diagnosticsURL.path, contents: nil) else {
            throw CommentExportError.commandFailed("ClipFetch couldn’t prepare temporary data.")
        }
        defer {
            try? fileManager.removeItem(at: outputURL)
            try? fileManager.removeItem(at: diagnosticsURL)
            processBox.clear()
        }

        let outputHandle = try FileHandle(forWritingTo: outputURL)
        let diagnosticsHandle = try FileHandle(forWritingTo: diagnosticsURL)
        defer {
            try? outputHandle.close()
            try? diagnosticsHandle.close()
        }

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardOutput = outputHandle
        process.standardError = diagnosticsHandle
        guard processBox.set(process) else {
            throw CancellationError()
        }

        do {
            try process.run()
        } catch {
            throw CommentExportError.commandFailed(error.localizedDescription)
        }
        processBox.terminateIfRequested(process)
        process.waitUntilExit()
        try? outputHandle.close()
        try? diagnosticsHandle.close()

        let output = (try? Data(contentsOf: outputURL)) ?? Data()
        let diagnostics = (try? Data(contentsOf: diagnosticsURL)) ?? Data()
        if processBox.cancellationWasRequested() {
            throw CancellationError()
        }
        guard process.terminationStatus == 0 else {
            throw CommentExportError.commandFailed(String(decoding: diagnostics, as: UTF8.self))
        }
        return output
    }
}
