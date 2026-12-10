import AppKit
import SwiftUI
import UserNotifications

@MainActor
final class InboxModel: ObservableObject {
    enum State: Equatable {
        case needsBrowser, connecting, loginRequired, authenticating, paused, ready, failed(String)
    }

    @Published private(set) var state: State = .needsBrowser
    @Published private(set) var openingInbox = false
    @Published private(set) var conversations: [Conversation] = []
    @Published private(set) var canLoadMore = false
    @Published private(set) var loadingMore = false
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var messages: [Message] = []
    @Published private(set) var canLoadOlder = false
    @Published private(set) var loadingOlder = false
    @Published private(set) var remoteTyping = false
    @Published private(set) var historyAnchor: String?
    @Published private(set) var selected: String?
    @Published private(set) var selectedThread: String?
    @Published private(set) var network = NetworkStatus()
    @Published private(set) var sending = false
    @Published private(set) var importingSession = false
    @Published private(set) var showingChromiumLogin = false
    @Published private(set) var resolvingAttachmentID: String?
    @Published private(set) var reactingMessageID: String?
    @Published private(set) var recoveringLatest = false
    @Published private(set) var inspectingMessageOptions = false
    @Published var actionError: String?
    @Published private(set) var notificationsAllowed: Bool?

    private struct PendingSend {
        var message: Message
        var baseline: [Message]
        var deadline: ContinuousClock.Instant?

        func matches(_ incoming: Message) -> Bool {
            guard incoming.outgoing else { return false }
            if let attachment = message.attachments.first {
                return incoming.attachments.contains { displayed in
                    if displayed.kind == attachment.kind { return true }
                    guard attachment.kind == .sticker, displayed.kind == .image,
                          let expected = attachment.thumbnailURL?.path else { return false }
                    return displayed.thumbnailURL?.path == expected || displayed.sourceURL?.path == expected
                }
            }
            return incoming.attachments.isEmpty
                && incoming.body.split(whereSeparator: \.isWhitespace) == message.body.split(whereSeparator: \.isWhitespace)
        }
    }

    private var confirmedMessages: [Message] = []
    private var pendingSends: [String: [PendingSend]] = [:]
    private var executable: URL?
    private var browser: InstagramBrowser?
    private var chromiumLoginTask: Task<Void, Never>?
    @Published private(set) var isFocused = false
    private var work: Task<Void, Never>?
    private var watchDelay: Task<Void, Never>?
    private var foregroundRefreshUntil: ContinuousClock.Instant?
    private var receiptProbe: (thread: String, until: ContinuousClock.Instant)?
    private var pagination: Task<Void, Never>?
    private var historyPagination: Task<Void, Never>?
    private var historyCursor = 0.0
    private var historyExhausted = false
    private var messageThread: String?
    private var tabSwitch: Task<Void, Never>?
    private var notificationPolling: Task<Void, Never>?
    private var farthestInboxPosition = 0.0
    private var profile: URL {
        let name = executable == bundledChromium ? "BundledChromium" : "Chromium"
        return URL.applicationSupportDirectory.appending(path: "InstagramDM/\(name)", directoryHint: .isDirectory)
    }

    private let bundledChromium = Bundle(url: Bundle.main.bundleURL
        .appending(path: "Contents/Helpers/Chromium.app", directoryHint: .isDirectory))?.executableURL

    var canUseBundledChromium: Bool { bundledChromium != nil && executable != bundledChromium && state != .authenticating }

    var canSend: Bool {
        isFocused && state == .ready && selectedThread != nil && snapshot?.thread == selectedThread
            && snapshot?.canSend == true && !sending && !loadingOlder && resolvingAttachmentID == nil
            && reactingMessageID == nil && !recoveringLatest && !inspectingMessageOptions
    }
    var hasCurrentTranscript: Bool {
        selectedThread != nil && messageThread == selectedThread && snapshot?.thread == selectedThread
    }

    var title: String {
        conversations.first { $0.id == selected }?.name ?? snapshot?.title.nonEmpty
            ?? AppLanguage.current.text("Conversation")
    }

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        let provided = arguments.firstIndex(of: "--chromium").flatMap { index in
            arguments.indices.contains(index + 1) ? arguments[index + 1] : nil
        }
        let systemChrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        let selected = UserDefaults.standard.string(forKey: "ExplicitChromiumExecutable")
        let previous = UserDefaults.standard.string(forKey: "ChromiumExecutable")
        let options = [provided, selected, bundledChromium?.path(percentEncoded: false), previous, systemChrome]
        executable = options.compactMap { $0 }.map { URL(fileURLWithPath: $0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        if executable != nil { state = .paused }
    }

    func chooseBrowser() {
        guard state != .authenticating else { return }
        let panel = NSOpenPanel()
        panel.title = AppLanguage.current.text("Choose Chromium or Chrome")
        panel.allowedContentTypes = [.applicationBundle]
        guard panel.runModal() == .OK, let url = panel.url,
              let binary = Bundle(url: url)?.executableURL else { return }
        switchBrowser(to: binary, rememberedPath: binary.path)
    }

    func useBundledChromium() {
        guard canUseBundledChromium, let bundledChromium else { return }
        switchBrowser(to: bundledChromium, rememberedPath: nil)
    }

    private func switchBrowser(to binary: URL, rememberedPath: String?) {
        Task {
            stopNotificationPolling()
            pause()
            await browser?.stop()
            browser = nil
            resetInbox()
            executable = binary
            UserDefaults.standard.set(rememberedPath, forKey: "ExplicitChromiumExecutable")
            reload()
        }
    }

    func updateFocus() {
        let inboxID = NSUserInterfaceItemIdentifier("InstagramDM.Inbox")
        let keyWindow = NSApp.keyWindow
        let focused = NSApp.isActive && keyWindow != nil
            && (keyWindow?.identifier == inboxID || NSApp.mainWindow?.identifier == inboxID)
        guard focused != isFocused else { return }
        isFocused = focused
        if !focused {
            foregroundRefreshUntil = nil
            pagination?.cancel()
            historyPagination?.cancel()
        }
        tabSwitch?.cancel()
        if state == .ready, let browser {
            tabSwitch = Task { [weak self] in
                do {
                    try Task.checkCancellation()
                    try await browser.setConversationVisible(focused)
                    try Task.checkCancellation()
                    guard let self else { return }
                    tabSwitch = nil
                    if focused {
                        // Instagram can apply queued updates after the tab has thawed.
                        foregroundRefreshUntil = .now + .seconds(3)
                        watchDelay?.cancel()
                    }
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    if focused { reload() } else { pause() }
                }
            }
        } else if focused {
            reload()
        } else {
            pause()
        }
    }

    func loadMore() {
        guard state == .ready, isFocused, canLoadMore, pagination == nil, let browser else { return }
        loadingMore = true
        pagination = Task { [weak self] in
            guard let self else { return }
            defer {
                loadingMore = false
                pagination = nil
            }
            let existing = Set(conversations.map(\.id))
            do {
                for _ in 0..<3 {
                    try Task.checkCancellation()
                    let before = farthestInboxPosition
                    _ = try await browser.scrollInbox(from: before)
                    var latest: Snapshot?
                    for _ in 0..<8 {
                        try await Task.sleep(for: .milliseconds(150))
                        let next = try await browser.snapshot()
                        try Task.checkCancellation()
                        guard next.thread == selectedThread, next.isDirect && !next.loginRequired else { return }
                        latest = next
                        mergeConversations(from: next)
                        if next.conversations.contains(where: { !existing.contains($0.id) }) { return }
                    }
                    if let latest, !latest.inboxCanAdvance && latest.inboxScrollTop <= before + 1 { return }
                }
            } catch {
                if !Task.isCancelled { actionError = error.localizedDescription }
            }
        }
    }

    func loadOlderMessages() {
        guard state == .ready, isFocused, canLoadOlder, historyPagination == nil,
              resolvingAttachmentID == nil, reactingMessageID == nil, !sending, !recoveringLatest,
              !inspectingMessageOptions,
              let thread = selectedThread, let browser else { return }
        historyAnchor = nil
        loadingOlder = true
        historyPagination = Task { [weak self] in
            guard let self else { return }
            defer {
                loadingOlder = false
                historyPagination = nil
            }
            do {
                let first = messages.first?.id
                _ = try await browser.scrollHistory(thread: thread, to: historyCursor)
                var lastAligned: Double?
                var step = 0.55
                var soughtOlder = 0
                var searchingNewer = false
                for _ in 0..<12 {
                    var aligned: Snapshot?
                    var containsCachedRows = false
                    for _ in 0..<5 {
                        try await Task.sleep(for: .milliseconds(160))
                        let result = try await browser.snapshot()
                        try Task.checkCancellation()
                        guard result.thread == thread, selectedThread == thread else { return }
                        guard let earlier = Message.prependHistory(result.messages, to: confirmedMessages) else {
                            aligned = nil
                            containsCachedRows = Message.overlapsHistory(result.messages, cached: confirmedMessages)
                            continue
                        }
                        aligned = result
                        if earlier.first?.id != first {
                            historyCursor = result.historyOffset
                            historyAnchor = first
                            confirmedMessages = earlier
                            refreshTranscript()
                            // Let the native scroll view restore its anchor before allowing another page.
                            try await Task.sleep(for: .milliseconds(400))
                            return
                        }
                        if result.historyOffset + 1 < result.historyExtent { break }
                    }
                    guard let aligned else {
                        if containsCachedRows, !searchingNewer,
                           try await browser.scrollHistory(thread: thread, step: 0.55) {
                            continue
                        } else if let lastAligned, step > 0.15 {
                            step /= 2
                            _ = try await browser.scrollHistory(thread: thread, to: lastAligned)
                            guard try await browser.scrollHistory(thread: thread, step: step) else { return }
                        } else if lastAligned == nil {
                            if !searchingNewer, containsCachedRows || soughtOlder < 3 {
                                soughtOlder += 1
                                if try await browser.scrollHistory(thread: thread, step: 0.35) { continue }
                            }
                            if !searchingNewer {
                                searchingNewer = true
                                _ = try await browser.scrollHistory(thread: thread, to: historyCursor)
                            }
                            guard try await browser.scrollHistory(thread: thread, step: -0.35) else { return }
                        } else {
                            return
                        }
                        continue
                    }
                    lastAligned = aligned.historyOffset
                    if aligned.historyOffset + 1 >= aligned.historyExtent {
                        historyExhausted = true
                        canLoadOlder = false
                        return
                    }
                    guard try await browser.scrollHistory(thread: thread, step: step) else { return }
                }
            } catch {
                if !Task.isCancelled { actionError = error.localizedDescription }
            }
        }
    }

    private func updateMessages(from snapshot: Snapshot, reset: Bool = false) -> Bool {
        if reset || messageThread != snapshot.thread {
            messageThread = snapshot.thread
            historyAnchor = nil
            historyCursor = 0
            historyExhausted = false
            confirmedMessages = []
            refreshTranscript()
        }
        canLoadOlder = !historyExhausted && snapshot.historyExtent > 1
        let visible = snapshot.messages.filter { $0.delivery == nil }
        guard let thread = snapshot.thread, !visible.isEmpty else {
            if let thread = snapshot.thread { acceptLatest(confirmedMessages, thread: thread) }
            return true
        }
        guard let merged = Message.appendLatest(visible, to: confirmedMessages) else { return false }
        acceptLatest(merged, thread: thread)
        return true
    }

    private func acceptLatest(_ merged: [Message], thread: String) {
        guard var pending = pendingSends[thread] else {
            confirmedMessages = merged
            refreshTranscript()
            return
        }
        var confirmed = merged
        var starts: [String: Int] = [:]
        for entry in pending {
            if !confirmedMessages.isEmpty || entry.baseline.isEmpty {
                starts[entry.message.id] = confirmedMessages.count
            } else if let joined = Message.appendLatest(merged, to: entry.baseline) {
                starts[entry.message.id] = merged.count - (joined.count - entry.baseline.count)
            }
        }
        for index in confirmed.indices.dropFirst(confirmedMessages.count) {
            guard let match = pending.firstIndex(where: { entry in
                guard let start = starts[entry.message.id], index >= start else { return false }
                return entry.matches(confirmed[index])
            }) else { continue }
            confirmed[index].keepIdentity(of: pending.remove(at: match).message)
        }
        for index in pending.indices {
            if let deadline = pending[index].deadline, deadline <= .now {
                pending[index].message.markUnconfirmed()
            }
            if !confirmed.isEmpty, starts[pending[index].message.id] != nil {
                pending[index].baseline = Array(confirmed.suffix(6))
            }
        }
        confirmedMessages = confirmed
        pendingSends[thread] = pending.isEmpty ? nil : pending
        refreshTranscript()
    }

    private func refreshTranscript() {
        let queued = messageThread.flatMap { pendingSends[$0] } ?? []
        let displayed = confirmedMessages + queued.map(\.message)
        if displayed != messages { messages = displayed }
    }

    private func recoverLatest(_ latest: Snapshot, browser: InstagramBrowser) async throws {
        guard let thread = latest.thread, resolvingAttachmentID == nil, reactingMessageID == nil,
              !sending, !loadingOlder, !inspectingMessageOptions,
              let initial = Message.appendLatest(latest.messages.filter { $0.delivery == nil }, to: []) else { return }
        recoveringLatest = true
        defer { recoveringLatest = false }
        var bridge = initial
        var lastAligned = 0.0
        var step = 0.55
        for _ in 0..<38 {
            try Task.checkCancellation()
            guard isFocused, selectedThread == thread,
                  try await browser.scrollHistory(thread: thread, step: step) else { break }
            try await Task.sleep(for: .milliseconds(160))
            let sample = try await browser.snapshot()
            try Task.checkCancellation()
            guard isFocused, selectedThread == thread, sample.thread == thread else { return }
            let visible = sample.messages.filter { $0.delivery == nil }
            if let joined = Message.appendLatest(visible, to: confirmedMessages),
               let all = Message.appendLatest(bridge, to: joined) {
                acceptLatest(all, thread: thread)
                break
            }
            if let extended = Message.prependHistory(visible, to: bridge) {
                bridge = extended
                lastAligned = sample.historyOffset
            } else if step > 0.15 {
                step /= 2
                _ = try await browser.scrollHistory(thread: thread, to: lastAligned)
            } else {
                break
            }
        }
        if isFocused, selectedThread == thread { _ = try await browser.scrollHistory(thread: thread, to: 0) }
    }

    private func mergeConversations(from snapshot: Snapshot) {
        if snapshot.inboxScrollTop >= farthestInboxPosition {
            farthestInboxPosition = snapshot.inboxScrollTop
            if canLoadMore != snapshot.inboxCanAdvance { canLoadMore = snapshot.inboxCanAdvance }
        }
        guard !snapshot.conversations.isEmpty else { return }
        let incoming = Dictionary(uniqueKeysWithValues: snapshot.conversations.map { ($0.id, $0) })
        let current = Set(conversations.map(\.id))
        let merged: [Conversation]
        if snapshot.inboxScrollTop < 1 {
            merged = snapshot.conversations + conversations.filter { incoming[$0.id] == nil }
        } else {
            merged = conversations.map { incoming[$0.id] ?? $0 }
                + snapshot.conversations.filter { !current.contains($0.id) }
        }
        if merged != conversations { conversations = merged }
    }

    func select(_ id: String?) {
        guard state == .ready, isFocused, selected != id,
              resolvingAttachmentID == nil, reactingMessageID == nil, !sending, !inspectingMessageOptions else { return }
        pagination?.cancel()
        historyPagination?.cancel()
        guard let id else {
            selected = nil
            selectedThread = nil
            reload()
            return
        }
        guard let conversation = conversations.first(where: { $0.id == id }), let browser else { return }
        let previous = selected
        let previousThread = selectedThread
        state = .connecting
        remoteTyping = false
        messageThread = nil
        selected = id
        selectedThread = conversation.threadID
        actionError = nil
        if selectedThread != nil {
            reload()
            return
        }

        work?.cancel()
        work = Task { [weak self] in
            guard let self else { return }
            do {
                try await browser.activateConversation(conversation)
                try await watch(browser, waitingForThread: true)
            } catch {
                if !Task.isCancelled {
                    selected = previous
                    selectedThread = previousThread
                    state = .failed(error.localizedDescription)
                }
            }
        }
    }

    func reload() {
        guard state != .authenticating else { return }
        work?.cancel()
        pagination?.cancel()
        historyPagination?.cancel()
        tabSwitch?.cancel()
        tabSwitch = nil
        foregroundRefreshUntil = nil
        browser?.suspend()
        guard let executable else { state = .needsBrowser; return }
        guard isFocused else { state = .paused; return }
        openingInbox = snapshot == nil
        state = .connecting
        farthestInboxPosition = 0
        canLoadMore = false
        let path = selectedThread.map { "/direct/t/\($0)/" } ?? "/direct/inbox/"
        let url = InstagramBrowser.origin.appending(path: path)
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let browser = try startBrowser(executable: executable)
                try await browser.open(url)
                try Task.checkCancellation()
                if openingInbox { openingInbox = false }
                try await watch(browser)
            } catch {
                if !Task.isCancelled { state = .failed(error.localizedDescription) }
            }
        }
    }

    private func startNotificationPolling(_ browser: InstagramBrowser) {
        guard notificationPolling == nil else { return }
        notificationPolling = Task { [weak self, weak browser] in
            let center = UNUserNotificationCenter.current()
            var detector = InboxNotificationDetector()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            while !Task.isCancelled {
                guard let self, let browser, self.browser === browser else { return }
                let status = await center.notificationSettings().authorizationStatus
                let allowed = status == .authorized || status == .provisional
                if notificationsAllowed != allowed { notificationsAllowed = allowed }
                if let rows = try? await browser.notificationInbox(), !Task.isCancelled {
                    let current = isFocused && hasCurrentTranscript ? selected : nil
                    let updates = detector.update(rows, excluding: current)
                    if !updates.isEmpty {
                        let fresh = Set(rows.map(\.id))
                        conversations = rows + conversations.filter { !fresh.contains($0.id) }
                    }
                    if allowed {
                        for row in updates {
                            let content = UNMutableNotificationContent()
                            content.title = row.name
                            content.body = detector.notificationBody(for: row)
                            content.sound = .default
                            try? await center.add(UNNotificationRequest(
                                identifier: UUID().uuidString, content: content, trigger: nil
                            ))
                        }
                    }
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func stopNotificationPolling() {
        notificationPolling?.cancel()
        notificationPolling = nil
        browser?.closeNotificationInbox()
    }

    private func watch(_ browser: InstagramBrowser, waitingForThread: Bool = false) async throws {
        var waitsForThread = waitingForThread
        let previousSnapshot = snapshot
        let previousThread = previousSnapshot?.thread
        let previousBodies = Dictionary((previousSnapshot?.messages ?? []).map { ($0.id, $0.body) },
                                        uniquingKeysWith: { first, _ in first })
        let deadline = ContinuousClock.now + .seconds(18)
        var sawEmptyTranscript = false
        var resetMessageWindow = !waitingForThread
        while !Task.isCancelled {
            if state == .ready && (!isFocused || tabSwitch != nil) {
                try await waitForNextSnapshot(after: .milliseconds(350))
                continue
            }
            let result = try? await browser.snapshot()
            try Task.checkCancellation()
            if state == .ready && (!isFocused || tabSwitch != nil) { continue }
            if let result, result.loginRequired {
                browser.suspend()
                stopNotificationPolling()
                state = .loginRequired
                return
            }
            if let result, result.isDirect, result.inboxReady {
                if waitsForThread, let thread = result.thread, thread != previousThread {
                    selectedThread = thread
                    waitsForThread = false
                }
                if !waitsForThread, result.thread == selectedThread {
                    let showsPriorMessages = waitingForThread && state == .connecting && !result.messages.isEmpty
                        && result.messages.allSatisfy { previousBodies[$0.id] == $0.body }
                    let conversationReady = (result.thread == nil || result.threadReady) && !showsPriorMessages
                    // A newly mounted transcript can briefly be empty while Instagram fills it.
                    let showEmpty = state != .connecting || sawEmptyTranscript
                    sawEmptyTranscript = result.threadReady && result.messages.isEmpty
                    if conversationReady && (result.thread == nil || !result.messages.isEmpty || showEmpty) {
                        mergeConversations(from: result)
                        if snapshot != result { snapshot = result }
                        if !loadingOlder && resolvingAttachmentID == nil && result.historyOffset <= 1 {
                            if !updateMessages(from: result, reset: resetMessageWindow) {
                                try? await recoverLatest(result, browser: browser)
                                try Task.checkCancellation()
                            }
                            resetMessageWindow = false
                        }
                        let typingRow = result.conversations.first { $0.id == selected }?.preview
                        let typing = result.thread != nil && (result.remoteTyping || Self.isTyping(typingRow))
                        if remoteTyping != typing { remoteTyping = typing }
                        let latestNetwork = browser.network
                        if network != latestNetwork { network = latestNetwork }
                        if state != .ready { state = .ready }
                        startNotificationPolling(browser)
                        if !loadingOlder, resolvingAttachmentID == nil, reactingMessageID == nil, !sending,
                           !inspectingMessageOptions,
                           let thread = result.thread,
                           result.historyOffset > 1,
                           (try? await browser.scrollHistory(thread: thread, to: 0)) == true {
                            continue
                        }
                    }
                }
            }
            if state == .connecting && ContinuousClock.now >= deadline {
                throw SessionError.unavailable("Could not load Instagram DMs.")
            }
            let probingReceipt = receiptProbe.map { $0.thread == selectedThread && $0.until > .now } == true
            let catchingUp = foregroundRefreshUntil.map { $0 > .now } == true
            let delay = catchingUp ? 200 : (state == .connecting ? 300 : (probingReceipt ? 350 : 1700))
            try await waitForNextSnapshot(after: .milliseconds(delay))
        }
    }

    private func waitForNextSnapshot(after delay: Duration) async throws {
        let sleep = Task<Void, Never> { try? await Task.sleep(for: delay) }
        watchDelay = sleep
        await withTaskCancellationHandler {
            await sleep.value
        } onCancel: {
            sleep.cancel()
        }
        try Task.checkCancellation()
        watchDelay = nil
    }

    private static func isTyping(_ preview: String?) -> Bool {
        guard let preview else { return false }
        return preview.range(of: #"^(?:typing|(?:메시지를\s+)?(?:입력|작성)\s*중)[.…\s]*$"#,
                             options: [.regularExpression, .caseInsensitive]) != nil
    }

    func resolveAttachment(_ attachment: MessageAttachment, message: Message) async -> MessageAttachment? {
        guard attachment.requiresResolution else { return attachment }
        guard isFocused, state == .ready, resolvingAttachmentID == nil, reactingMessageID == nil, !sending,
              let browser, let thread = selectedThread else { return nil }
        historyPagination?.cancel()
        resolvingAttachmentID = message.id + ":" + attachment.id
        actionError = nil
        defer { resolvingAttachmentID = nil }
        do {
            let result = try await browser.resolveAttachment(attachment, message: message, thread: thread)
            return isFocused && selectedThread == thread ? result : nil
        } catch {
            actionError = error.localizedDescription
            return nil
        }
    }

    func send(_ text: String, thread: String, replyingTo originalID: String?, quote: Message.Quote?) async -> Bool {
        let target = originalID.flatMap(messageTarget)
        if originalID != nil, target == nil {
            actionError = AppLanguage.current.text("Select the message to reply to again.")
            return false
        }
        let outgoing = Message.pending(body: text, attachments: [], quote: quote)
        return await sendOutgoing(outgoing, thread: thread) { browser in
            try await browser.send(text, thread: thread, reply: target)
        }
    }

    private func messageTarget(_ id: String) -> (MessageReference, Message)? {
        guard let index = confirmedMessages.firstIndex(where: { $0.id == id }) else { return nil }
        let message = confirmedMessages[index]
        let reference = MessageReference(message,
            previous: index > 0 ? confirmedMessages[index - 1] : nil,
            next: index + 1 < confirmedMessages.count ? confirmedMessages[index + 1] : nil)
        return (reference, message)
    }

    func react(_ emoji: String, to message: Message) async {
        guard canSend, let browser, let thread = selectedThread,
              let (reference, target) = messageTarget(message.id) else { return }
        reactingMessageID = message.id
        actionError = nil
        defer { reactingMessageID = nil }
        do {
            if let reactions = try await browser.react(emoji, reference: reference, message: target, thread: thread),
               selectedThread == thread, let updated = confirmedMessages.firstIndex(where: { $0.id == message.id }) {
                confirmedMessages[updated].updateReactions(reactions)
                refreshTranscript()
            }
        } catch {
            if selectedThread == thread { actionError = error.localizedDescription }
        }
    }

    func openMessageOptions(_ message: Message, thread: String) async throws -> MessageOptions {
        guard canSend, thread == selectedThread, let browser,
              let (reference, target) = messageTarget(message.id) else { throw SessionError.paused }
        inspectingMessageOptions = true
        do {
            let options = try await browser.messageOptions(reference: reference, message: target, thread: thread)
            try Task.checkCancellation()
            return options
        } catch {
            await closeMessageOptions(thread: thread)
            throw error
        }
    }

    func chooseMessageOption(_ id: String, thread: String) async throws -> MessageOptions? {
        guard inspectingMessageOptions, thread == selectedThread, isFocused, let browser else { throw SessionError.paused }
        return try await browser.chooseMessageOption(id, thread: thread)
    }

    func updateMessageOptionField(_ id: String, value: String, thread: String) async throws -> MessageOptions? {
        guard inspectingMessageOptions, thread == selectedThread, isFocused, let browser else { throw SessionError.paused }
        return try await browser.updateMessageOptionField(id, value: value, thread: thread)
    }

    func closeMessageOptions(thread: String) async {
        guard inspectingMessageOptions, selectedThread == thread else { return }
        defer { inspectingMessageOptions = false }
        await browser?.closeMessageOptions(thread: thread)
    }

    func sendMedia(_ file: URL, kind: MessageAttachment.Kind, thread: String) async -> Bool {
        let preview = MessageAttachment(id: "upload", kind: kind, thumbnailURL: nil, sourceURL: nil,
                                        title: file.lastPathComponent, requiresResolution: false)
        return await sendOutgoing(.pending(body: "", attachments: [preview], quote: nil), thread: thread) { browser in
            _ = try await browser.scrollHistory(thread: thread, to: 0)
            guard self.selectedThread == thread, self.isFocused else { throw SessionError.paused }
            try await browser.sendMedia(file, kind: kind, thread: thread)
        }
    }

    func stickers(matching query: String, thread: String) async throws -> [StickerOption] {
        guard canSend, thread == selectedThread, let browser else { throw SessionError.paused }
        return try await browser.stickers(matching: query, thread: thread)
    }

    func closeStickers(thread: String) async {
        guard thread == selectedThread, isFocused else { return }
        try? await browser?.closeStickers(thread: thread)
    }

    func sendSticker(_ option: StickerOption, thread: String) async -> Bool {
        let preview = MessageAttachment(id: "sticker", kind: .sticker, thumbnailURL: option.thumbnailURL,
                                        sourceURL: nil, title: option.title, requiresResolution: false)
        return await sendOutgoing(.pending(body: "", attachments: [preview], quote: nil), thread: thread) { browser in
            try await browser.sendSticker(option, thread: thread)
        }
    }

    private func sendOutgoing(_ outgoing: Message, thread: String,
                              perform: (InstagramBrowser) async throws -> Void) async -> Bool {
        guard canSend, thread == selectedThread, let browser else { return false }
        sending = true
        actionError = nil
        pendingSends[thread, default: []].append(PendingSend(message: outgoing, baseline: Array(confirmedMessages.suffix(6))))
        refreshTranscript()
        defer { sending = false }
        do {
            try await perform(browser)
            receiptProbe = (thread, .now + .seconds(6))
            watchDelay?.cancel()
            if let index = pendingSends[thread]?.firstIndex(where: { $0.message.id == outgoing.id }) {
                pendingSends[thread]?[index].deadline = .now + .seconds(15)
            }
            return selectedThread == thread
        } catch {
            if confirmedMessages.contains(where: { $0.id == outgoing.id }) { return true }
            pendingSends[thread]?.removeAll(where: { $0.message.id == outgoing.id })
            if pendingSends[thread]?.isEmpty == true { pendingSends[thread] = nil }
            refreshTranscript()
            if selectedThread == thread { actionError = error.localizedDescription }
            return false
        }
    }

    func login() {
        guard executable != nil, state != .authenticating else { return }
        stopNotificationPolling()
        pause()
        actionError = nil
        state = .authenticating
        resetInbox()
    }

    private func resetInbox() {
        conversations = []
        canLoadMore = false
        farthestInboxPosition = 0
        snapshot = nil
        confirmedMessages = []
        pendingSends = [:]
        refreshTranscript()
        historyAnchor = nil
        remoteTyping = false
        messageThread = nil
        canLoadOlder = false
        selected = nil
        selectedThread = nil
        network = NetworkStatus()
    }

    func cancelLogin() {
        guard state == .authenticating, !importingSession else { return }
        chromiumLoginTask?.cancel()
        actionError = nil
        state = .paused
        reload()
    }

    func beginChromiumLogin() {
        guard state == .authenticating, !importingSession, chromiumLoginTask == nil, let executable else { return }
        actionError = nil
        showingChromiumLogin = true
        chromiumLoginTask = Task {
            let folder = FileManager.default.temporaryDirectory.appending(path: "InstagramDM-Login-\(UUID())")
            defer {
                try? FileManager.default.removeItem(at: folder)
                chromiumLoginTask = nil
                showingChromiumLogin = false
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                guard let cookies = try await ChromiumLogin().authenticate(in: executable, profile: folder),
                      !Task.isCancelled, state == .authenticating else { return }
                if await finishLogin({ try await $0.importInstagramCookies(cookies) }) {
                    NSApp.activate()
                }
            } catch {
                if !Task.isCancelled, state == .authenticating { actionError = error.localizedDescription }
            }
        }
    }

    func importSession(_ cookies: [HTTPCookie]) async -> Bool {
        await finishLogin { try await $0.importInstagramSession(cookies) }
    }

    private func finishLogin(_ transfer: (InstagramBrowser) async throws -> Void) async -> Bool {
        guard state == .authenticating, !importingSession, let executable else { return false }
        importingSession = true
        defer { importingSession = false }
        do {
            let browser = try startBrowser(executable: executable)
            try await transfer(browser)
            actionError = nil
            state = .paused
            reload()
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    func shutDown() async {
        let loginTask = chromiumLoginTask
        loginTask?.cancel()
        stopNotificationPolling()
        pause()
        await browser?.stop()
        await loginTask?.value
    }

    private func pause() {
        work?.cancel()
        work = nil
        pagination?.cancel()
        historyPagination?.cancel()
        tabSwitch?.cancel()
        tabSwitch = nil
        foregroundRefreshUntil = nil
        browser?.suspend()
        if selectedThread == nil { selected = nil }
        switch state {
        case .ready, .connecting: state = .paused
        default: break
        }
    }

    private func createProfile() throws {
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    private func startBrowser(executable: URL) throws -> InstagramBrowser {
        if let browser { return browser }
        try createProfile()
        let instance = try InstagramBrowser()
        try instance.start(executable: executable, profile: profile)
        instance.onReadReceiptsChanged = { [weak self, weak instance] in
            guard let self, let instance, self.browser === instance else { return }
            self.network = instance.network
        }
        instance.onDisconnect = { [weak self, weak instance] in
            guard let self, self.browser === instance else { return }
            self.browser = nil
            self.stopNotificationPolling()
            self.work?.cancel()
            if self.isFocused && self.state != .authenticating {
                self.state = .failed(SessionError.disconnected.localizedDescription)
            }
        }
        browser = instance
        return instance
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}


struct InboxNotificationDetector {
    private var previous: [String: Conversation] = [:]
    private var initialized = false
    private var emptySamples = 0

    func notificationBody(for row: Conversation) -> String {
        let preview = Self.cleanedPreview(row.preview)
        guard !preview.isEmpty, !Self.isTransient(preview) else {
            return AppLanguage.current.text("You received a new message.")
        }
        return preview.count > 180 ? String(preview.prefix(180)) + "…" : preview
    }

    mutating func update(_ rows: [Conversation], excluding openConversation: String?) -> [Conversation] {
        // A briefly empty virtual list should not alert on all existing messages as it fills in.
        guard !rows.isEmpty else {
            if !initialized {
                emptySamples += 1
                initialized = emptySamples >= 2
            }
            return []
        }
        defer {
            for row in rows where !Self.isTransient(row.preview) { previous[row.id] = row }
            initialized = true
        }
        guard initialized else { return [] }

        return rows.enumerated().compactMap { index, row in
            let preview = Self.cleanedPreview(row.preview)
            guard row.id != openConversation, row.unread, !preview.isEmpty, !Self.isTransient(preview),
                  preview.range(of: #"^(?:You|회원님|나)\s*:"#,
                                options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
            if let old = previous[row.id] {
                return !old.unread || Self.cleanedPreview(old.preview) != preview ? row : nil
            }
            return index < 2 ? row : nil
        }
    }

    private static func cleanedPreview(_ preview: String) -> String {
        preview.replacingOccurrences(of: #"\s+·\s+(?:\d+\s*(?:[smhdw]|초|분|시간|일|주)(?:\s+전)?|now|방금)\s*$"#,
                                     with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isTransient(_ preview: String) -> Bool {
        preview.range(of: #"^\s*(?:typing[.…\s]*|active now|(?:메시지를\s+)?(?:입력|작성)\s*중[.…\s]*|현재 활동 중|.+? 전에 활동)\s*$"#,
                      options: [.regularExpression, .caseInsensitive]) != nil
    }
}
