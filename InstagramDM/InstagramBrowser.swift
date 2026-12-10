import Foundation

struct Conversation: Identifiable, Decodable, Equatable {
    let id: String
    let threadID: String?
    let name: String
    let preview: String
    let unread: Bool
    let scrollPosition: Double?
    let avatarURL: URL?
}

struct MessageAttachment: Identifiable, Decodable, Equatable {
    enum Kind: String, Decodable {
        case image, sticker, story, video, audio, reel, share, file
    }

    let id: String
    let kind: Kind
    let thumbnailURL: URL?
    let sourceURL: URL?
    let title: String?
    let requiresResolution: Bool

    func resolved(to url: URL) -> MessageAttachment {
        MessageAttachment(id: id, kind: kind, thumbnailURL: thumbnailURL,
                          sourceURL: url, title: title, requiresResolution: false)
    }
}

struct MessageReaction: Identifiable, Decodable, Equatable {
    let emoji: String
    let count: Int?
    let own: Bool

    var id: String { emoji }
    static let choices = ["❤️", "😂", "😮", "😢", "😡", "👍"]
}

struct StickerOption: Identifiable, Decodable {
    let id: String
    let title: String?
    let thumbnailURL: URL

    var displayTitle: String { title ?? AppLanguage.current.text("Sticker") }
}

struct MessageOption: Identifiable, Decodable, Equatable {
    let id: String
    let label: String
    let destructive: Bool
    let savesEdit: Bool?

    var displayLabel: String { savesEdit == true ? AppLanguage.current.text("Save") : label }
}

struct MessageOptionField: Identifiable, Decodable, Equatable {
    let id: String
    let label: String?
    let value: String
    let multiline: Bool
    let isSearch: Bool?

    var displayLabel: String { label ?? AppLanguage.current.text(isSearch == true ? "Search" : "Input") }
}

struct MessageOptions: Decodable, Equatable {
    let title: String?
    let options: [MessageOption]
    let fields: [MessageOptionField]
    let editingMessage: Bool?

    var displayTitle: String { title ?? AppLanguage.current.text(editingMessage == true ? "Edit Message" : "Message Options") }
}

struct MessageReference: Encodable {
    let id: String
    let itemID: String?
    let body: String
    let outgoing: Bool
    let assets: [String?]
    let previous: String?
    let next: String?

    init(_ message: Message, previous: Message?, next: Message?) {
        id = message.browserLocator
        itemID = message.itemID
        body = message.body
        outgoing = message.outgoing
        assets = message.attachments.map { ($0.thumbnailURL ?? $0.sourceURL)?.path }
        self.previous = previous?.browserLocator
        self.next = next?.browserLocator
    }
}

struct Message: Identifiable, Decodable, Equatable {
    enum Delivery: String, Decodable { case sending, unconfirmed }

    struct Quote: Decodable, Equatable {
        let author: String?
        let excerpt: String?
    }

    struct ReceiptMarker {
        let messageID: String
        let read: Bool
        let readers: [String]
    }

    private(set) var id: String
    private var browserID: String?
    private(set) var itemID: String?
    let body: String
    let attachments: [MessageAttachment]
    private(set) var readers: [String]
    private(set) var seen: Bool
    let author: String?
    private(set) var senderKey: String?
    let avatarURL: URL?
    let outgoing: Bool
    private(set) var receiptTimestampMs: Int64?
    private(set) var historyOffset: Double
    private var parsedReactions: [MessageReaction]?
    private(set) var delivery: Delivery?
    private(set) var quote: Quote?

    var browserLocator: String { browserID ?? id }
    var reactions: [MessageReaction] { parsedReactions ?? [] }

    mutating func updateReactions(_ reactions: [MessageReaction]) {
        parsedReactions = reactions
    }

    static func pending(body: String, attachments: [MessageAttachment], quote: Quote?) -> Message {
        Message(id: "outgoing:" + UUID().uuidString, itemID: nil, body: body, attachments: attachments,
                readers: [], seen: false, author: nil, avatarURL: nil, outgoing: true,
                historyOffset: 0, delivery: .sending, quote: quote)
    }

    mutating func keepIdentity(of pending: Message) {
        browserID = browserLocator
        id = pending.id
        quote = quote ?? pending.quote
    }

    mutating func markUnconfirmed() { delivery = .unconfirmed }
}

extension Message {
    func continuesSender(after previous: Message) -> Bool {
        guard outgoing == previous.outgoing else { return false }
        if outgoing { return true }
        if let senderKey, let priorKey = previous.senderKey { return senderKey == priorKey }
        guard let author, let previousAuthor = previous.author,
              author.caseInsensitiveCompare(previousAuthor) == .orderedSame else { return false }
        if let avatarURL, let priorAvatar = previous.avatarURL {
            return avatarURL.path == priorAvatar.path
        }
        return true
    }

    static func receiptMarker(in messages: [Message], networkReaders: [String: Set<String>],
                              web: WebReadReceiptContext?, realtimeWatermarks: [String: Int64]) -> ReceiptMarker? {
        let watermarks = (web?.watermarks ?? [:]).merging(realtimeWatermarks, uniquingKeysWith: max)
        var latestSent: Message?
        for message in messages.reversed() where message.outgoing && message.delivery == nil {
            if latestSent == nil { latestSent = message }
            var readers = Set(message.readers).union(message.itemID.flatMap { networkReaders[$0] } ?? [])
            var hasWatermark = false
            if let web, let timestamp = message.receiptTimestampMs {
                for (participant, watermark) in watermarks where participant != web.viewerID && watermark >= timestamp {
                    hasWatermark = true
                    if let name = web.names[participant] { readers.insert(name) }
                }
            }
            if message.seen || hasWatermark || !readers.isEmpty {
                return ReceiptMarker(messageID: message.id, read: true, readers: readers.sorted())
            }
        }
        return latestSent.map { ReceiptMarker(messageID: $0.id, read: false, readers: []) }
    }

    static func prependHistory(_ window: [Message], to cached: [Message]) -> [Message]? {
        join(window, before: cached, refreshMatched: false)
    }

    static func overlapsHistory(_ window: [Message], cached: [Message]) -> Bool {
        let locators = Set(cached.map(\.browserLocator))
        let items = Set(cached.compactMap(\.itemID))
        if window.contains(where: { locators.contains($0.browserLocator) || $0.itemID.map(items.contains) == true }) {
            return true
        }
        let counts = Dictionary(grouping: cached.compactMap(\.content), by: { $0 })
        let matches = Set(window.compactMap(\.content).filter { counts[$0]?.count == 1 })
        return matches.count >= 2
    }

    static func appendLatest(_ window: [Message], to cached: [Message]) -> [Message]? {
        var seen = Set<String>()
        let incoming = window.filter { seen.insert($0.id).inserted }
        guard !cached.isEmpty else { return incoming }
        guard let joined = join(Array(incoming.reversed()), before: Array(cached.reversed()),
                                refreshMatched: true) else { return nil }
        return Array(joined.reversed())
    }

    private struct Content: Hashable {
        let body: String
        let outgoing: Bool
        let author: String?
        let assets: [String]
    }

    private var content: Content? {
        let assets = attachments.compactMap { attachment -> String? in
            guard let path = (attachment.thumbnailURL ?? attachment.sourceURL)?.path, path.count > 1 else {
                return nil
            }
            return attachment.kind.rawValue + ":" + path
        }
        guard assets.count == attachments.count, !body.isEmpty || !assets.isEmpty else { return nil }
        return Content(body: body, outgoing: outgoing, author: author, assets: assets)
    }

    private static func join(_ window: [Message], before cached: [Message], refreshMatched: Bool) -> [Message]? {
        guard !window.isEmpty, !cached.isEmpty else { return nil }
        let cachedLocators = Dictionary(cached.indices.map { (cached[$0].browserLocator, $0) },
                                        uniquingKeysWith: { first, _ in first })
        let cachedItems = Dictionary(cached.indices.compactMap { index in
            cached[index].itemID.map { ($0, index) }
        }, uniquingKeysWith: { first, _ in first })
        func position(of message: Message) -> Int? {
            message.itemID.flatMap { cachedItems[$0] } ?? cachedLocators[message.browserLocator]
        }

        // An ordered overlap must include the edge being extended.
        let knownPositions = window.compactMap(position)
        guard zip(knownPositions, knownPositions.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        let firstKnown = window.firstIndex { position(of: $0) != nil } ?? window.count
        let windowContent = window.map(\.content)
        let edgeContent = cached.prefix(window.count).map(\.content)
        var best: (start: Int, length: Int, exact: Int)?
        var ambiguous = false
        for start in window.indices where start <= firstKnown {
            var length = 0
            var exact = 0
            var matchingContent = Set<Content>()
            for index in 0..<min(cached.count, window.count - start) {
                let incoming = window[start + index]
                let previous = cached[index]
                if let known = position(of: incoming) {
                    guard known == index else { break }
                    exact += 1
                } else if let candidate = windowContent[start + index], candidate == edgeContent[index],
                          incoming.itemID == nil || previous.itemID == nil {
                    matchingContent.insert(candidate)
                } else {
                    break
                }
                length += 1
            }
            // Repeated short replies alone cannot establish where a remounted window starts.
            guard length == min(cached.count, window.count - start),
                  exact > 0 || (length >= 3 && matchingContent.count >= 2) else { continue }
            if let previous = best {
                if (exact, length) < (previous.exact, previous.length) { continue }
                if (exact, length) == (previous.exact, previous.length) {
                    ambiguous = true
                    continue
                }
            }
            best = (start, length, exact)
            ambiguous = false
        }
        guard let best, !ambiguous else { return nil }

        var joined = Array(window.prefix(best.start)) + cached
        for index in 0..<best.length {
            let old = cached[index]
            let incoming = window[best.start + index]
            let exactMatch = incoming.browserLocator == old.browserLocator
                || (incoming.itemID != nil && incoming.itemID == old.itemID)
            var updated = refreshMatched ? incoming : old
            updated.browserID = incoming.browserLocator == old.id ? nil : incoming.browserLocator
            updated.id = old.id
            updated.itemID = incoming.itemID ?? (exactMatch ? old.itemID : nil)
            updated.receiptTimestampMs = incoming.receiptTimestampMs ?? (exactMatch ? old.receiptTimestampMs : nil)
            updated.historyOffset = incoming.historyOffset
            updated.quote = incoming.quote ?? old.quote
            updated.senderKey = incoming.senderKey ?? old.senderKey
            updated.seen = incoming.seen || (exactMatch && old.seen)
            updated.readers = Set(incoming.readers).union(exactMatch ? old.readers : []).sorted()
            joined[best.start + index] = updated
        }
        return joined
    }
}

struct Snapshot: Decodable, Equatable {
    let loginRequired: Bool
    let isDirect: Bool
    let inboxReady: Bool
    let threadReady: Bool
    let remoteTyping: Bool
    let thread: String?
    let title: String
    let threadAvatarURL: URL?
    let canSend: Bool
    let conversations: [Conversation]
    let inboxScrollTop: Double
    let inboxCanAdvance: Bool
    let messages: [Message]
    let historyOffset: Double
    let historyExtent: Double
    let webReceipts: WebReadReceiptContext?
}

struct NetworkStatus: Equatable {
    var responses = 0
    var incomingFrames = 0
    var readersByThread: [String: [String: Set<String>]] = [:]
    var webWatermarks: [String: [String: Int64]] = [:]
}

@MainActor
final class InstagramBrowser {
    static let origin = URL(string: "https://www.instagram.com")!
    private let devTools = DevTools()
    private let script: String
    private var generation = 0
    private var target: String?
    private var blankTarget: String?
    private var notificationSession: String?
    private var session: String?
    private var directResponses: Set<String> = []
    private enum SocketKind { case instagram, lightspeed }
    private var sockets: [String: [String: SocketKind]] = [:]
    private var receiptViewerID: String?
    private var resolvingVideo = false
    private var videoResponseURL: URL?
    private var mediaChooserNode: Int?
    private var stickerSearchWasSet = false
    private(set) var network = NetworkStatus()
    var onDisconnect: (() -> Void)?
    var onReadReceiptsChanged: (() -> Void)?

    init() throws {
        guard let source = Bundle.main.url(forResource: "DMPage", withExtension: "js") else {
            throw SessionError.unavailable("The DM page parser is missing from the app.")
        }
        script = try String(contentsOf: source, encoding: .utf8)
        devTools.onEvent = { [weak self] in self?.observe($0) }
        devTools.onDisconnect = { [weak self] in self?.onDisconnect?() }
    }

    func start(executable: URL, profile: URL) throws {
        try devTools.start(executable: executable, profile: profile)
    }

    func open(_ url: URL) async throws {
        suspend()
        let opening = generation
        guard let id = try await devTools.call("Target.createTarget", ["url": "about:blank"])["targetId"] as? String else {
            throw SessionError.disconnected
        }
        guard opening == generation else {
            devTools.post("Target.closeTarget", ["targetId": id])
            throw SessionError.paused
        }
        target = id
        do {
            guard let attached = try await devTools.call("Target.attachToTarget", [
                "targetId": id, "flatten": true
            ])["sessionId"] as? String else { throw SessionError.disconnected }
            guard opening == generation else { throw SessionError.paused }
            session = attached
            if blankTarget == nil {
                let targets = try await devTools.call("Target.getTargets")["targetInfos"] as? [Fields] ?? []
                guard opening == generation else { throw SessionError.paused }
                blankTarget = targets.first {
                    $0["type"] as? String == "page" && $0["url"] as? String == "about:blank"
                        && $0["targetId"] as? String != id
                }?["targetId"] as? String
                if blankTarget == nil {
                    let placeholder = try await devTools.call("Target.createTarget", ["url": "about:blank", "background": true])
                    guard opening == generation else { throw SessionError.paused }
                    blankTarget = placeholder["targetId"] as? String
                }
            }
            _ = try await command("Page.enable")
            _ = try await command("Network.enable", ["maxTotalBufferSize": 4_000_000, "maxResourceBufferSize": 600_000])
            try Task.checkCancellation()
            _ = try await devTools.call("Target.activateTarget", ["targetId": id])
            guard opening == generation else { throw SessionError.paused }
            let result = try await command("Page.navigate", ["url": url.absoluteString])
            if let error = result["errorText"] as? String { throw SessionError.protocolError(error) }
        } catch {
            if opening == generation { suspend() }
            throw error
        }
    }

    func suspend() {
        generation += 1
        if let target { devTools.post("Target.closeTarget", ["targetId": target]) }
        target = nil
        session = nil
        directResponses.removeAll()
        sockets = notificationSession.flatMap { id in sockets[id].map { [id: $0] } } ?? [:]
        network.responses = 0
        network.incomingFrames = 0
        network.readersByThread.removeAll()
    }

    func stop() async {
        suspend()
        await devTools.stop()
    }

    func importInstagramSession(_ cookies: [HTTPCookie]) async throws {
        let instagram = LoginSession.instagramCookies(from: cookies)
        guard LoginSession.containsSession(instagram) else {
            throw SessionError.unavailable("Could not find the Instagram session.")
        }
        let parameters = instagram.compactMap(LoginSession.chromiumCookie)
        guard parameters.count == instagram.count else {
            throw SessionError.unavailable("Could not verify the Instagram cookie scope.")
        }
        try await importInstagramCookies(parameters)
    }

    func importInstagramCookies(_ parameters: [Fields]) async throws {
        do {
            _ = try await devTools.call("Storage.setCookies", ["cookies": parameters])
            receiptViewerID = nil
            network.webWatermarks.removeAll()
        } catch {
            throw SessionError.unavailable("Could not connect the Instagram session to Chromium.")
        }
    }

    func snapshot() async throws -> Snapshot {
        guard let fields = try await evaluate("(\(script)).snapshot()") as? Fields else {
            throw SessionError.unavailable("Reading Instagram DMs…")
        }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: JSONSerialization.data(withJSONObject: fields))
        if snapshot.loginRequired {
            receiptViewerID = nil
            network.webWatermarks.removeAll()
        } else if let viewer = snapshot.webReceipts?.viewerID {
            if let receiptViewerID, receiptViewerID != viewer { network.webWatermarks.removeAll() }
            receiptViewerID = viewer
        }
        return snapshot
    }

    func notificationInbox() async throws -> [Conversation]? {
        guard let target = blankTarget else { return nil }
        if notificationSession == nil {
            let result = try await devTools.call("Target.attachToTarget", ["targetId": target, "flatten": true])
            guard target == blankTarget, let attached = result["sessionId"] as? String else { return nil }
            notificationSession = attached
            do {
                _ = try await devTools.call("Fetch.enable", ["patterns": [
                    ["urlPattern": "https://www.instagram.com/direct/t/*", "resourceType": "Document"]
                ]], session: attached)
                guard attached == notificationSession else { return nil }
                _ = try await devTools.call("Network.enable", session: attached)
                guard target == blankTarget else { return nil }
                let opened = try await devTools.call("Page.navigate", [
                    "url": Self.origin.appending(path: "/direct/inbox/").absoluteString
                ], session: attached)
                if let error = opened["errorText"] as? String { throw SessionError.protocolError(error) }
            } catch {
                if target == blankTarget { closeNotificationInbox() }
                throw error
            }
        }
        guard let inbox = notificationSession else { return nil }
        let result = try await devTools.call("Runtime.evaluate", [
            "expression": "(\(script)).notificationInbox()", "returnByValue": true
        ], session: inbox)
        guard inbox == notificationSession,
              let fields = (result["result"] as? Fields)?["value"] as? Fields,
              let rows = fields["conversations"] as? [Fields] else { return nil }
        return try JSONDecoder().decode([Conversation].self, from: JSONSerialization.data(withJSONObject: rows))
    }

    func closeNotificationInbox() {
        if let blankTarget { devTools.post("Target.closeTarget", ["targetId": blankTarget]) }
        blankTarget = nil
        if let notificationSession { sockets.removeValue(forKey: notificationSession) }
        notificationSession = nil
    }

    func setConversationVisible(_ visible: Bool) async throws {
        guard let target, let destination = visible ? target : blankTarget else { throw SessionError.paused }
        if !visible {
            // Stop the open conversation before letting the inbox receive in the foreground tab.
            _ = try await command("Page.setWebLifecycleState", ["state": "frozen"])
        }
        try Task.checkCancellation()
        guard target == self.target else { throw SessionError.paused }
        _ = try await devTools.call("Target.activateTarget", ["targetId": destination])
        try Task.checkCancellation()
        if visible, target == self.target {
            _ = try await command("Page.setWebLifecycleState", ["state": "active"])
        }
    }

    func scrollInbox(from position: Double, advance: Bool = true) async throws -> Bool {
        let result = try await evaluate("""
        location.origin === 'https://www.instagram.com' && location.pathname.startsWith('/direct/') &&
        (\(script)).scrollInbox(\(position), \(advance))
        """)
        return result as? Bool == true
    }

    func activateConversation(_ conversation: Conversation) async throws {
        let key = String(decoding: try JSONEncoder().encode(conversation.id), as: UTF8.self)
        let expression = """
        location.origin === 'https://www.instagram.com' && location.pathname.startsWith('/direct/') &&
        (\(script)).activateConversation(\(key))
        """
        if try await evaluate(expression) as? Bool == true { return }
        if let position = conversation.scrollPosition {
            _ = try await scrollInbox(from: position, advance: false)
            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(200))
                if try await evaluate(expression) as? Bool == true { return }
            }
        }
        throw SessionError.unavailable("The conversation list changed. Refresh it and select the conversation again.")
    }

    func scrollHistory(thread: String, to offset: Double? = nil, step: Double = 0.55) async throws -> Bool {
        let expected = String(decoding: try JSONEncoder().encode(thread), as: UTF8.self)
        let position = offset.map { String($0) } ?? "null"
        return try await evaluate("""
        location.origin === 'https://www.instagram.com' && location.pathname.split('/')[3] === \(expected) &&
        (\(script)).scrollHistory(\(position), \(step))
        """) as? Bool == true
    }

    func resolveAttachment(_ attachment: MessageAttachment, message: Message, thread: String) async throws -> MessageAttachment {
        guard attachment.requiresResolution, let session else { return attachment }
        let messageKey = String(decoding: try JSONEncoder().encode(message.browserLocator), as: UTF8.self)
        let attachmentPath = String(decoding: try JSONEncoder().encode(attachment.thumbnailURL?.path), as: UTF8.self)
        let id = String(decoding: try JSONEncoder().encode(attachment.id), as: UTF8.self)
        let expected = String(decoding: try JSONEncoder().encode(thread), as: UTF8.self)
        resolvingVideo = attachment.kind == .video
        videoResponseURL = nil
        defer {
            resolvingVideo = false
            videoResponseURL = nil
        }
        do {
            let click = """
            location.origin === 'https://www.instagram.com' && location.pathname.split('/')[3] === \(expected) &&
            (\(script)).activateAttachment(\(messageKey), \(id), \(attachmentPath))
            """
            var opened = try await evaluate(click) as? Bool == true
            if !opened, message.historyOffset > 0 {
                _ = try await scrollHistory(thread: thread, to: message.historyOffset)
                for _ in 0..<6 where !opened {
                    try await Task.sleep(for: .milliseconds(150))
                    opened = try await evaluate(click) as? Bool == true
                }
            }
            guard opened else {
                throw SessionError.unavailable("Could not find the attachment again.")
            }
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(120))
                let expression = attachment.kind == .reel ? "location.href"
                    : "document.querySelector('video')?.currentSrc || null"
                let value = try await evaluate(expression) as? String
                let url = value.flatMap(URL.init(string:))
                let resolved = attachment.kind == .reel
                    ? url.flatMap(verifiedInstagramPost)
                    : url.flatMap(verifiedVideo) ?? (value != nil ? videoResponseURL : nil)
                if let resolved {
                    await closeAttachmentViewer(session: session, thread: thread)
                    return attachment.resolved(to: resolved)
                }
            }
            throw SessionError.unavailable("Could not get the attachment URL from Instagram.")
        } catch {
            await closeAttachmentViewer(session: session, thread: thread)
            throw error
        }
    }

    private func closeAttachmentViewer(session: String, thread: String) async {
        guard session == self.session else { return }
        try? await pressEscape()
        try? await Task.sleep(for: .milliseconds(100))
        guard session == self.session,
              let path = (try? await evaluate("location.pathname")) as? String,
              path.split(separator: "/").dropFirst(2).first != Substring(thread) else { return }
        let url = Self.origin.appending(path: "/direct/t/\(thread)/")
        _ = try? await command("Page.navigate", ["url": url.absoluteString])
    }

    private func verifiedInstagramPost(_ url: URL) -> URL? {
        guard url.scheme == "https", url.host == "www.instagram.com",
              let segment = url.path.split(separator: "/").first,
              ["p", "reel", "reels"].contains(String(segment)),
              url.path.split(separator: "/").count == 2 else { return nil }
        var canonical = URLComponents(url: url, resolvingAgainstBaseURL: false)
        canonical?.query = nil
        canonical?.fragment = nil
        return canonical?.url
    }

    private func verifiedVideo(_ url: URL) -> URL? {
        guard url.scheme == "https", let host = url.host,
              ["cdninstagram.com", "fbcdn.net"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
            return nil
        }
        var resource = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if let query = resource?.percentEncodedQuery {
            // Instagram's player asks for byte ranges in the query. AVPlayer requests its own ranges.
            resource?.percentEncodedQuery = query.split(separator: "&").filter {
                !$0.hasPrefix("bytestart=") && !$0.hasPrefix("byteend=")
            }.joined(separator: "&")
        }
        return resource?.url
    }

    func send(_ message: String, thread: String, reply: (MessageReference, Message)? = nil) async throws {
        var replyOpened = false
        do {
            if let (reference, original) = reply {
                let target = try javaScriptLiteral(reference)
                guard try await hoverMessage(target, offset: original.historyOffset, thread: thread) else {
                    throw SessionError.unavailable("Could not find the message to reply to.")
                }
                let begin = try threadExpression(thread, "beginReply(\(target))")
                for _ in 0..<8 where !replyOpened {
                    try await Task.sleep(for: .milliseconds(100))
                    replyOpened = try await clickPageControl(begin)
                }
                guard replyOpened else { throw SessionError.unavailable("Could not open the reply composer in Instagram.") }
            }
            let focus = try threadExpression(thread, "composerReady(\(replyOpened), true)")
            var ready = try await evaluate(focus) as? Bool == true
            for _ in 0..<(replyOpened ? 8 : 0) where !ready {
                try await Task.sleep(for: .milliseconds(100))
                ready = try await evaluate(focus) as? Bool == true
            }
            guard ready else {
                let reason: LocalizedStringResource = replyOpened
                    ? "Instagram could not confirm the reply target." : "The message composer is unavailable."
                throw SessionError.unavailable(reason)
            }
            _ = try await command("Input.insertText", ["text": message])
            let canSubmit = try threadExpression(thread, "composerReady(\(replyOpened))")
            guard try await evaluate(canSubmit) as? Bool == true else {
                throw SessionError.unavailable("The composer changed before the message could be sent.")
            }
            try Task.checkCancellation()
            _ = try await command("Input.dispatchKeyEvent", [
                "type": "rawKeyDown", "key": "Enter", "code": "Enter", "windowsVirtualKeyCode": 13
            ])
            _ = try? await command("Input.dispatchKeyEvent", [
                "type": "keyUp", "key": "Enter", "code": "Enter", "windowsVirtualKeyCode": 13
            ])
        } catch {
            if replyOpened, let cancel = try? threadExpression(thread, "cancelReply(\(javaScriptLiteral(message)))") {
                _ = try? await evaluate(cancel)
            }
            throw error
        }
    }

    private func hoverMessage(_ target: String, offset: Double, thread: String) async throws -> Bool {
        let reveal = try threadExpression(thread, "revealMessage(\(target))")
        var point = try await evaluate(reveal) as? Fields
        if point == nil, offset > 0 {
            _ = try await scrollHistory(thread: thread, to: offset)
            for _ in 0..<8 where point == nil {
                try await Task.sleep(for: .milliseconds(160))
                point = try await evaluate(reveal) as? Fields
            }
        }
        guard let point, let x = point["x"] as? Double, let y = point["y"] as? Double else { return false }
        try Task.checkCancellation()
        _ = try await command("Input.dispatchMouseEvent", ["type": "mouseMoved", "x": x, "y": y])
        return true
    }

    private func clickPageControl(_ expression: String, secondary: Bool = false) async throws -> Bool {
        guard let point = try await evaluate(expression) as? Fields,
              let x = point["x"] as? Double, let y = point["y"] as? Double else { return false }
        try Task.checkCancellation()
        let button = secondary ? "right" : "left"
        for (type, buttons) in [("mousePressed", secondary ? 2 : 1), ("mouseReleased", 0)] {
            _ = try await command("Input.dispatchMouseEvent", [
                "type": type, "x": x, "y": y, "button": button, "buttons": buttons, "clickCount": 1
            ])
        }
        return true
    }

    func react(_ emoji: String, reference: MessageReference, message: Message,
               thread: String) async throws -> [MessageReaction]? {
        let target = try javaScriptLiteral(reference)
        let choice = try javaScriptLiteral(emoji)
        guard try await hoverMessage(target, offset: message.historyOffset, thread: thread) else {
            throw SessionError.unavailable("Could not find the message to react to.")
        }
        let open = try threadExpression(thread, "openReactions(\(target))")
        var opened = false
        for _ in 0..<6 where !opened {
            try await Task.sleep(for: .milliseconds(100))
            opened = try await clickPageControl(open)
        }
        guard opened else { throw SessionError.unavailable("Could not open the Instagram reaction menu.") }
        let select = try threadExpression(thread, "chooseReaction(\(target), \(choice))")
        let expand = try threadExpression(thread, "expandReactions(\(target))")
        let name = emoji.unicodeScalars.first?.properties.name?.lowercased()
        let search = try threadExpression(thread, "searchReactions(\(target), \(javaScriptLiteral(name ?? emoji)))")
        var expanded = false
        var searched = false
        for attempt in 0..<30 {
            try await Task.sleep(for: .milliseconds(100))
            if try await clickPageControl(select) {
                let current = try threadExpression(thread, "reactionsFor(\(target))")
                for _ in 0..<7 {
                    try await Task.sleep(for: .milliseconds(140))
                    if let result = try await evaluate(current) as? [Fields] {
                        let reactions = try JSONDecoder().decode(
                            [MessageReaction].self, from: JSONSerialization.data(withJSONObject: result)
                        )
                        if reactions != message.reactions { return reactions }
                    }
                }
                return nil
            }
            if attempt >= 2, !expanded {
                expanded = try await clickPageControl(expand)
            } else if expanded, !searched {
                searched = try await evaluate(search) as? Bool == true
            }
        }
        throw SessionError.unavailable("Could not select the emoji in Instagram’s reaction menu.")
    }

    func messageOptions(reference: MessageReference, message: Message, thread: String) async throws -> MessageOptions {
        let target = try javaScriptLiteral(reference)
        await closeMessageOptions(thread: thread)
        guard try await hoverMessage(target, offset: message.historyOffset, thread: thread) else {
            throw SessionError.unavailable("Could not find the message to open its menu.")
        }
        let open = try threadExpression(thread, "openMessageOptions(\(target))")
        var opened = false
        for _ in 0..<5 where !opened {
            opened = try await clickPageControl(open)
            if !opened { try await Task.sleep(for: .milliseconds(100)) }
        }
        let options = try threadExpression(thread, "messageOptions()")
        if opened, let result = try await waitForMessageOptions(options, after: nil) { return result }

        let context = try threadExpression(thread, "openMessageOptions(\(target), true)")
        if try await clickPageControl(context, secondary: true),
           let result = try await waitForMessageOptions(options, after: nil) { return result }

        await closeMessageOptions(thread: thread)
        throw SessionError.unavailable("Could not open the Instagram message menu.")
    }

    func chooseMessageOption(_ id: String, thread: String) async throws -> MessageOptions? {
        let options = try threadExpression(thread, "messageOptions()")
        let previous = try await readMessageOptions(options)
        let choice = try threadExpression(thread, "messageOptionControl(\(javaScriptLiteral(id)))")
        guard try await clickPageControl(choice) else {
            throw SessionError.unavailable("This message option is no longer available.")
        }
        return try await waitForMessageOptions(options, after: previous)
    }

    func updateMessageOptionField(_ id: String, value: String, thread: String) async throws -> MessageOptions? {
        let options = try threadExpression(thread, "messageOptions()")
        let focus = try threadExpression(thread, "focusMessageOptionField(\(javaScriptLiteral(id)))")
        guard try await evaluate(focus) as? Bool == true else {
            throw SessionError.unavailable("The Instagram input field is unavailable.")
        }
        try Task.checkCancellation()
        if value.isEmpty {
            for type in ["rawKeyDown", "keyUp"] {
                _ = try await command("Input.dispatchKeyEvent", [
                    "type": type, "key": "Backspace", "code": "Backspace", "windowsVirtualKeyCode": 8
                ])
            }
        } else {
            _ = try await command("Input.insertText", ["text": value])
        }
        try await Task.sleep(for: .milliseconds(320))
        return try await readMessageOptions(options)
    }

    func closeMessageOptions(thread: String) async {
        if let visible = try? threadExpression(thread, "hasMessageOptions()"),
           (try? await evaluate(visible)) as? Bool == true {
            if let close = try? threadExpression(thread, "messageOptionControl(null, true)"),
               (try? await clickPageControl(close)) != true {
                try? await pressEscape()
            }
        }
        if let clear = try? threadExpression(thread, "clearMessageOptions()") { _ = try? await evaluate(clear) }
    }

    private func readMessageOptions(_ expression: String) async throws -> MessageOptions? {
        guard let fields = try await evaluate(expression) as? Fields else { return nil }
        return try JSONDecoder().decode(MessageOptions.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func waitForMessageOptions(_ expression: String, after previous: MessageOptions?) async throws -> MessageOptions? {
        var current: MessageOptions?
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(120))
            current = try await readMessageOptions(expression)
            if let current, current != previous { return current }
        }
        return current
    }

    func sendMedia(_ file: URL, kind: MessageAttachment.Kind, thread: String) async throws {
        let format = try javaScriptLiteral(kind.rawValue)
        let before = try threadExpression(thread, "mediaSendState(undefined, \(format))")
        guard let start = try await evaluate(before) as? Fields,
              file.isFileURL, FileManager.default.isReadableFile(atPath: file.path) else {
            throw SessionError.unavailable("Could not open the file to attach.")
        }
        let previous = try javaScriptLiteral(start["tail"] as? String)
        let expression = try threadExpression(thread, "composerMediaInput(\(format))")
        let result = try await command("Runtime.evaluate", ["expression": expression])
        if let input = (result["result"] as? Fields)?["objectId"] as? String {
            try Task.checkCancellation()
            _ = try await command("DOM.setFileInputFiles", ["files": [file.path], "objectId": input])
            _ = try? await command("Runtime.releaseObject", ["objectId": input])
        } else {
            try await assignMediaWithChooser(file, thread: thread)
        }
        let status = try threadExpression(thread, "mediaSendState(\(previous), \(format))")
        let submit = try threadExpression(thread, "mediaSendState(\(previous), \(format), true)")
        var sent = false
        for _ in 0..<(kind == .video ? 150 : 50) {
            try await Task.sleep(for: .milliseconds(200))
            let result = try await evaluate(status) as? Fields
            switch result?["state"] as? String {
            case "sent": return
            case "ready" where !sent:
                let action = try await evaluate(submit) as? Fields
                sent = action?["state"] as? String == "ready"
            case nil:
                throw SessionError.unavailable("The conversation changed while attaching the file.")
            default: break
            }
        }
        throw SessionError.unavailable("Could not confirm delivery of the attachment. Check the conversation.")
    }

    private func assignMediaWithChooser(_ file: URL, thread: String) async throws {
        guard let session else { throw SessionError.paused }
        mediaChooserNode = nil
        _ = try await command("Page.setInterceptFileChooserDialog", ["enabled": true])
        defer {
            devTools.post("Page.setInterceptFileChooserDialog", ["enabled": false], session: session)
            mediaChooserNode = nil
        }
        let open = try threadExpression(thread, "openMediaInput()")
        try Task.checkCancellation()
        guard try await evaluate(open, userGesture: true) as? Bool == true else {
            throw SessionError.unavailable("Could not find Instagram’s photo or video attachment button.")
        }
        for _ in 0..<15 {
            try await Task.sleep(for: .milliseconds(100))
            if let node = mediaChooserNode {
                _ = try await command("DOM.setFileInputFiles", ["files": [file.path], "backendNodeId": node])
                return
            }
        }
        throw SessionError.unavailable("Could not open Instagram’s file picker.")
    }

    func stickers(matching search: String, thread: String) async throws -> [StickerOption] {
        let open = try threadExpression(thread, "openStickers()")
        let options = try threadExpression(thread, "stickerOptions()")
        let query = try javaScriptLiteral(search)
        let update = try threadExpression(thread, "searchStickers(\(query))")
        var didSearch = false
        var hadPicker = false
        var lastOpen: ContinuousClock.Instant?
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(150))
            guard let current = try await evaluate(options) as? [Fields] else {
                if lastOpen.map({ ContinuousClock.now - $0 >= .seconds(1) }) ?? true,
                   try await evaluate(open) as? Bool == true {
                    lastOpen = .now
                }
                didSearch = false
                continue
            }
            hadPicker = true
            if !didSearch, !search.isEmpty || stickerSearchWasSet {
                if try await evaluate(update) as? Bool == true {
                    stickerSearchWasSet = !search.isEmpty
                    didSearch = true
                    try await Task.sleep(for: .milliseconds(500))
                }
                continue
            }
            if !current.isEmpty { return try decodeStickers(current) }
        }
        if hadPicker, didSearch || search.isEmpty { return [] }
        throw SessionError.unavailable("Could not read Instagram’s sticker list.")
    }

    func closeStickers(thread: String) async throws {
        let visible = try threadExpression(thread, "stickersVisible()")
        if try await evaluate(visible) as? Bool == true { try await pressEscape() }
        stickerSearchWasSet = false
    }

    func sendSticker(_ option: StickerOption, thread: String) async throws {
        let key = try javaScriptLiteral(option.id)
        let select = try threadExpression(thread, "chooseSticker(\(key))")
        try Task.checkCancellation()
        guard try await clickPageControl(select) else {
            throw SessionError.unavailable("The sticker list changed. Select a sticker again.")
        }
    }

    private func decodeStickers(_ options: [Fields]) throws -> [StickerOption] {
        try JSONDecoder().decode([StickerOption].self, from: JSONSerialization.data(withJSONObject: options))
    }

    private func pressEscape() async throws {
        for type in ["rawKeyDown", "keyUp"] {
            _ = try await command("Input.dispatchKeyEvent", [
                "type": type, "key": "Escape", "code": "Escape", "windowsVirtualKeyCode": 27
            ])
        }
    }

    private func javaScriptLiteral<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    private func threadExpression(_ thread: String, _ action: String) throws -> String {
        let path = try javaScriptLiteral("/direct/t/\(thread)")
        return """
        location.origin === 'https://www.instagram.com' &&
        (location.pathname === \(path) || location.pathname === \(path) + '/') ? (\(script)).\(action) : null
        """
    }

    private func evaluate(_ expression: String, userGesture: Bool = false) async throws -> Any? {
        let response = try await command("Runtime.evaluate", [
            "expression": expression, "returnByValue": true, "userGesture": userGesture
        ])
        if response["exceptionDetails"] != nil {
            throw SessionError.unavailable("Could not read the structure of the DM page.")
        }
        return (response["result"] as? Fields)?["value"]
    }

    private func command(_ method: String, _ params: Fields = [:]) async throws -> Fields {
        guard let session else { throw SessionError.paused }
        let result = try await devTools.call(method, params, session: session)
        guard session == self.session else { throw SessionError.paused }
        return result
    }

    private func observe(_ event: Fields) {
        if let inbox = notificationSession, event["sessionId"] as? String == inbox,
           event["method"] as? String == "Fetch.requestPaused",
           let params = event["params"] as? Fields, let id = params["requestId"] as? String {
            devTools.post("Fetch.failRequest", ["requestId": id, "errorReason": "BlockedByClient"], session: inbox)
            return
        }
        guard let eventSession = event["sessionId"] as? String,
              eventSession == session || eventSession == notificationSession,
              let method = event["method"] as? String, let params = event["params"] as? Fields else { return }
        if method.hasPrefix("Network.webSocket"), let id = params["requestId"] as? String {
            observeWebSocket(method, params: params, id: id, session: eventSession)
            return
        }
        guard let session, eventSession == session, let id = params["requestId"] as? String else { return }
        switch method {
        case "Page.fileChooserOpened":
            mediaChooserNode = params["backendNodeId"] as? Int
        case "Network.responseReceived":
            if resolvingVideo, videoResponseURL == nil, let response = params["response"] as? Fields,
               (response["mimeType"] as? String)?.hasPrefix("video/") == true,
               let url = (response["url"] as? String).flatMap(URL.init(string:)) {
                videoResponseURL = verifiedVideo(url)
            }
            guard let response = params["response"] as? Fields,
                  let url = (response["url"] as? String).flatMap(URL.init(string:)),
                  url.host == "www.instagram.com", url.path.hasPrefix("/api/v1/direct_v2/"),
                  (response["mimeType"] as? String)?.contains("json") == true else { return }
            directResponses.insert(id)
            network.responses += 1
        case "Network.loadingFinished":
            guard directResponses.remove(id) != nil,
                  (params["encodedDataLength"] as? Double ?? 0) <= 600_000 else { return }
            Task { [weak self] in await self?.parseResponse(id: id, session: session) }
        case "Network.loadingFailed":
            directResponses.remove(id)
        default:
            break
        }
    }

    private func observeWebSocket(_ method: String, params: Fields, id: String, session: String) {
        switch method {
        case "Network.webSocketCreated":
            guard let url = (params["url"] as? String).flatMap(URL.init(string:)), let host = url.host,
                  host == "instagram.com" || host.hasSuffix(".instagram.com") else { return }
            let lightspeed = host == "gateway.instagram.com" && url.path == "/ws/lightspeed"
            sockets[session, default: [:]][id] = lightspeed ? .lightspeed : .instagram
        case "Network.webSocketFrameReceived":
            guard let kind = sockets[session]?[id] else { return }
            if session == self.session { network.incomingFrames += 1 }
            guard kind == .lightspeed, let frame = params["response"] as? Fields,
                  frame["opcode"] as? Int == 2, let encoded = frame["payloadData"] as? String,
                  encoded.utf8.count <= 512_000, let binary = Data(base64Encoded: encoded) else { return }
            var changed = false
            for receipt in InstagramReadReceipt.decode(from: binary) where receipt.participantFBID != receiptViewerID {
                let previous = network.webWatermarks[receipt.threadFBID]?[receipt.participantFBID] ?? 0
                guard receipt.watermarkMs > previous else { continue }
                network.webWatermarks[receipt.threadFBID, default: [:]][receipt.participantFBID] = receipt.watermarkMs
                changed = true
            }
            if changed {
                if network.webWatermarks.count > 256,
                   let oldest = network.webWatermarks.min(by: { ($0.value.values.max() ?? 0) < ($1.value.values.max() ?? 0) }) {
                    network.webWatermarks.removeValue(forKey: oldest.key)
                }
                onReadReceiptsChanged?()
            }
        case "Network.webSocketClosed":
            sockets[session]?.removeValue(forKey: id)
        default:
            break
        }
    }

    private func parseResponse(id: String, session: String) async {
        guard let result = try? await devTools.call("Network.getResponseBody", ["requestId": id], session: session),
              self.session == session, let body = result["body"] as? String,
              body.utf8.count <= 600_000 else { return }
        let data = result["base64Encoded"] as? Bool == true ? Data(base64Encoded: body) : Data(body.utf8)
        guard let data, let payload = (try? JSONSerialization.jsonObject(with: data)) as? Fields else { return }
        let threads = (payload["inbox"] as? Fields)?["threads"] as? [Fields]
            ?? (payload["thread"] as? Fields).map { [$0] } ?? []
        for thread in threads {
            let users = thread["users"] as? [Fields] ?? []
            guard let threadID = thread["thread_id"] as? String,
                  let seen = thread["last_seen_at"] as? Fields else { continue }
            var readers: [String: Set<String>] = [:]
            for user in users {
                guard let id = user["pk"] as? String ?? (user["pk"] as? NSNumber)?.stringValue,
                      let username = user["username"] as? String,
                      let receipt = seen[id] as? Fields, let item = receipt["item_id"] as? String else { continue }
                readers[item, default: []].insert(username)
            }
            for (item, names) in readers {
                network.readersByThread[threadID, default: [:]][item, default: []].formUnion(names)
            }
        }
    }
}
