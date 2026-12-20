import Foundation

enum CommentExportParser {
    static func matchingEntries(
        in discussion: FetchedDiscussion,
        for author: YouTubeAuthor,
        resolvedChannelID: String? = nil
    ) -> [CommentEntry] {
        discussion.entries.filter {
            author.matches(
                authorHandle: $0.authorHandle,
                authorChannelID: $0.authorChannelID,
                resolvedChannelID: resolvedChannelID
            )
        }
    }

    static func parseLiveChat(
        _ data: Data,
        title: String,
        videoID: String
    ) throws -> FetchedDiscussion {
        var entries: [CommentEntry] = []

        for line in data.split(whereSeparator: { $0 == 10 }) {
            let lineData = Data(line)
            guard !lineData.isEmpty else { continue }

            guard let object = try JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                throw CommentExportError.malformedSource("A live chat record was not a JSON object.")
            }

            guard let replayAction = object["replayChatItemAction"] as? [String: Any],
                  let actions = replayAction["actions"] as? [[String: Any]] else {
                continue
            }

            for action in actions {
                guard let addItem = action["addChatItemAction"] as? [String: Any],
                      let item = addItem["item"] as? [String: Any] else {
                    continue
                }

                let renderer = item["liveChatTextMessageRenderer"] as? [String: Any]
                    ?? item["liveChatPaidMessageRenderer"] as? [String: Any]
                guard let renderer else { continue }

                let authorHandle = stringValue(renderer["authorName"])
                let authorChannelID = stringValue(renderer["authorExternalChannelId"])
                guard let message = renderer["message"] as? [String: Any],
                      let text = textFromMessage(message),
                      !text.isEmpty else {
                    continue
                }
                guard let id = stringValue(renderer["id"]),
                      let offset = int64Value(object["videoOffsetTimeMsec"]),
                      authorHandle != nil || authorChannelID != nil else {
                    throw CommentExportError.malformedSource("A live chat message is missing its identity or video offset.")
                }

                entries.append(
                    CommentEntry(
                        id: id,
                        parentID: nil,
                        authorHandle: authorHandle,
                        authorChannelID: authorChannelID,
                        text: text,
                        publishedAt: nil,
                        videoOffsetTimeMsec: offset,
                        parentText: nil
                    )
                )
            }
        }

        let sortedEntries = entries.enumerated()
            .sorted { lhs, rhs in
                let leftOffset = lhs.element.videoOffsetTimeMsec ?? .max
                let rightOffset = rhs.element.videoOffsetTimeMsec ?? .max
                return leftOffset == rightOffset ? lhs.offset < rhs.offset : leftOffset < rightOffset
            }
            .map(\.element)

        guard Set(sortedEntries.map(\.id)).count == sortedEntries.count else {
            throw CommentExportError.malformedSource("The live chat response contains duplicate entry IDs.")
        }
        return FetchedDiscussion(title: title, videoID: videoID, entries: sortedEntries)
    }

    static func parseVideoComments(_ data: Data) throws -> FetchedDiscussion {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = stringValue(root["title"]),
              let videoID = stringValue(root["id"]) else {
            throw CommentExportError.malformedSource("The comments response is missing video metadata.")
        }
        guard let rawComments = root["comments"] as? [[String: Any]] else {
            throw CommentExportError.sourceUnavailable
        }

        var entries: [CommentEntry] = []
        for comment in rawComments {
            guard let id = stringValue(comment["id"]),
                  let text = stringValue(comment["text"]),
                  let timestamp = dateValue(comment["timestamp"]) else {
                throw CommentExportError.malformedSource("A video comment is missing its identity, text, or timestamp.")
            }

            let authorHandle = handleFromURL(stringValue(comment["author_url"]))
                ?? stringValue(comment["author"]).flatMap { $0.hasPrefix("@") ? $0 : nil }
            let authorChannelID = stringValue(comment["author_id"])
            guard authorHandle != nil || authorChannelID != nil else {
                throw CommentExportError.malformedSource("A video comment is missing its author.")
            }

            entries.append(
                CommentEntry(
                    id: id,
                    parentID: stringValue(comment["parent_id"]) ?? stringValue(comment["parent"]),
                    authorHandle: authorHandle,
                    authorChannelID: authorChannelID,
                    text: text,
                    publishedAt: timestamp,
                    videoOffsetTimeMsec: nil,
                    parentText: nil
                )
            )
        }

        guard Set(entries.map(\.id)).count == entries.count else {
            throw CommentExportError.malformedSource("The comments response contains duplicate entry IDs.")
        }
        let parentTextByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.text) })
        let withParentContext = entries.map { entry in
            CommentEntry(
                id: entry.id,
                parentID: entry.parentID,
                authorHandle: entry.authorHandle,
                authorChannelID: entry.authorChannelID,
                text: entry.text,
                publishedAt: entry.publishedAt,
                videoOffsetTimeMsec: nil,
                parentText: entry.parentID.flatMap { parentTextByID[$0] }
            )
        }

        let sortedEntries = withParentContext.enumerated()
            .sorted { lhs, rhs in
                let leftDate = lhs.element.publishedAt ?? .distantPast
                let rightDate = rhs.element.publishedAt ?? .distantPast
                return leftDate == rightDate ? lhs.offset < rhs.offset : leftDate < rightDate
            }
            .map(\.element)

        return FetchedDiscussion(title: title, videoID: videoID, entries: sortedEntries)
    }

    static func rootObject(from data: Data) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CommentExportError.malformedSource("The yt-dlp response is not a JSON object.")
        }
        return root
    }

    static func isActiveLiveChat(in root: [String: Any]) -> Bool {
        if stringValue(root["live_status"]) == "is_live" || stringValue(root["live_status"]) == "is_upcoming" {
            return true
        }
        return boolValue(root["is_live"]) == true && boolValue(root["was_live"]) != true
    }

    static func channelID(in root: [String: Any]) -> String? {
        if let channelID = stringValue(root["channel_id"]) {
            return channelID
        }
        if let entries = root["entries"] as? [[String: Any]],
           let channelID = entries.compactMap({ stringValue($0["channel_id"]) }).first {
            return channelID
        }
        let id = stringValue(root["id"])
        return id?.hasPrefix("UC") == true ? id : nil
    }

    private static func textFromMessage(_ message: [String: Any]) -> String? {
        if let simpleText = stringValue(message["simpleText"]) {
            return simpleText
        }
        guard let runs = message["runs"] as? [[String: Any]] else { return nil }

        var text = ""
        for run in runs {
            if let runText = stringValue(run["text"]) {
                text += runText
            } else if let emoji = run["emoji"] as? [String: Any] {
                text += emojiText(emoji)
            }
        }
        return text
    }

    private static func emojiText(_ emoji: [String: Any]) -> String {
        if boolValue(emoji["isCustomEmoji"]) == true,
           let shortcut = (emoji["shortcuts"] as? [String])?.first {
            return shortcut
        }
        if let emojiID = stringValue(emoji["emojiId"]), !emojiID.contains("/") {
            return emojiID
        }
        if let shortcut = (emoji["shortcuts"] as? [String])?.first {
            return shortcut
        }
        if let accessibility = emoji["accessibility"] as? [String: Any],
           let accessibilityData = accessibility["accessibilityData"] as? [String: Any],
           let label = stringValue(accessibilityData["label"]) {
            return label
        }
        return stringValue(emoji["emojiId"]) ?? ""
    }

    private static func handleFromURL(_ value: String?) -> String? {
        guard let value,
              let url = URL(string: value) else { return nil }
        let path = url.pathComponents.last ?? ""
        return path.hasPrefix("@") ? path : nil
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let value = value as? String, !value.isEmpty {
            return value
        }
        if let value = value as? [String: Any],
           let simpleText = value["simpleText"] as? String,
           !simpleText.isEmpty {
            return simpleText
        }
        return nil
    }

    private static func int64Value(_ value: Any?) -> Int64? {
        if let value = value as? Int64 { return value }
        if let value = value as? NSNumber { return value.int64Value }
        if let value = value as? String { return Int64(value) }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        return nil
    }

    private static func dateValue(_ value: Any?) -> Date? {
        if let value = value as? NSNumber {
            let numericValue = value.doubleValue
            let seconds: TimeInterval
            if numericValue > 1_000_000_000_000_000 {
                seconds = numericValue / 1_000_000
            } else if numericValue > 1_000_000_000_000 {
                seconds = numericValue / 1_000
            } else {
                seconds = numericValue
            }
            return Date(timeIntervalSince1970: seconds)
        }
        if let value = value as? String {
            if let number = Double(value) {
                return dateValue(number)
            }
            return ISO8601DateFormatter().date(from: value)
        }
        return nil
    }
}
