import AppKit
import Foundation
import SwiftUI

/// Stable identity for a transcript location. The session component prevents a
/// delayed viewport or selection update from targeting a similarly identified
/// message after the user changes sessions.
struct MessageNavigatorTarget: Hashable, Identifiable, Sendable {
    let sessionID: String
    let messageID: UUID

    var id: String { "\(sessionID):\(messageID.uuidString)" }
}

struct MessageNavigatorItem: Equatable, Identifiable, Sendable {
    let target: MessageNavigatorTarget
    var ordinal: Int
    let roleLabel: String
    let preview: String
    let contentRevision: Int
    let hasImages: Bool
    /// Text search matches: the full message body, not only the preview.
    var searchText: String = ""
    /// Set for a stored message that is not loaded into the transcript yet.
    /// Selecting it loads history through this row before jumping.
    var storedRowID: Int? = nil
    var event: String? = nil

    var id: MessageNavigatorTarget { target }
    var messageID: UUID { target.messageID }
    var sessionID: String { target.sessionID }
}

/// Immutable projection identity lets transcript refreshes skip walking unchanged history.
final class MessageNavigatorSnapshot: Sendable {
    static let empty = MessageNavigatorSnapshot(items: [])
    let items: [MessageNavigatorItem]
    private let indices: [MessageNavigatorTarget: Int]
    private let events: IndexSet
    private let failures: IndexSet

    init(items: [MessageNavigatorItem]) {
        self.items = items
        events = IndexSet(items.indices.filter { items[$0].event != nil })
        failures = IndexSet(items.indices.filter { items[$0].event == "Failure" })
        indices = Dictionary(
            items.enumerated().map { ($0.element.target, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    fileprivate init(items: [MessageNavigatorItem], extending previous: MessageNavigatorSnapshot, changed: [Int]) {
        self.items = items
        var events = previous.events
        var failures = previous.failures
        for index in changed {
            if items[index].event == nil { events.remove(index) } else { events.insert(index) }
            if items[index].event == "Failure" { failures.insert(index) } else { failures.remove(index) }
        }
        self.events = events
        self.failures = failures
        var indices = previous.indices
        for index in previous.items.count..<items.count where indices[items[index].target] == nil {
            indices[items[index].target] = index
        }
        self.indices = indices
    }

    func index(of target: MessageNavigatorTarget?) -> Int? { target.flatMap { indices[$0] } }

    /// Keep the endpoints and prefer failures, then other events, within each interior band.
    var markers: [MessageNavigatorItem] {
        let count = 24
        guard items.count > count else { return items }
        var result = [items[0]]
        for band in 0..<(count - 2) {
            let start = 1 + band * (items.count - 2) / (count - 2)
            let end = 1 + (band + 1) * (items.count - 2) / (count - 2)
            if let index = failures.integerGreaterThanOrEqualTo(start), index < end {
                result.append(items[index])
            } else if let index = events.integerGreaterThanOrEqualTo(start), index < end {
                result.append(items[index])
            } else {
                result.append(items[(start + end) / 2])
            }
        }
        result.append(items[items.count - 1])
        return result
    }

    func item(for target: MessageNavigatorTarget?) -> MessageNavigatorItem? { index(of: target).map { items[$0] } }

    func middleVisibleItem(in targets: Set<MessageNavigatorTarget>) -> MessageNavigatorItem? {
        let visible = targets.compactMap { indices[$0] }.sorted()
        guard !visible.isEmpty else { return nil }
        return items[visible[visible.count / 2]]
    }
}

enum MessageNavigator {
    static let defaultPreviewLimit = 160
    static let minimumPreviewLimit = 2
    static let minimumMessagesToShowNavigator = 24

    static func updating(
        _ previous: MessageNavigatorSnapshot, oldMessageCount: Int, messages: [ChatMessage],
        changed: Set<Int>, sessionID: String
    ) -> MessageNavigatorSnapshot? {
        let offset = previous.items.count - oldMessageCount
        guard offset >= 0, messages.count >= oldMessageCount else { return nil }
        var items = previous.items
        var hasChanges = false
        for index in changed.sorted() {
            guard messages.indices.contains(index) else { return nil }
            let position = offset + index
            let row = item(
                for: messages[index], ordinal: position + 1, sessionID: sessionID, previewLimit: defaultPreviewLimit)
            if position < items.count {
                guard items[position].target == row.target else { return nil }
                guard items[position] != row else { continue }
                items[position] = row
            } else {
                guard position == items.count else { return nil }
                items.append(row)
            }
            hasChanges = true
        }
        guard items.count == offset + messages.count else { return nil }
        return hasChanges
            ? MessageNavigatorSnapshot(items: items, extending: previous, changed: changed.map { offset + $0 })
            : previous
    }

    struct RowKey: Hashable, Sendable {
        let id: UUID
        let revision: Int
        let isUser: Bool
        let isReply: Bool
        let event: String?
        let hasImages: Bool

        init(_ message: ChatMessage) {
            id = message.id
            revision = message.contentRevision
            isUser = message.role == .user
            event = MessageNavigator.event(for: message)
            isReply = message.role == .hermes && message.systemEvent == nil && message.kanbanNotice == nil
            hasImages = message.hasImages
        }
    }

    static func items(messages: [ChatMessage], sessionID: String, previewLimit: Int = defaultPreviewLimit)
        -> [MessageNavigatorItem]
    {
        let limit = max(minimumPreviewLimit, previewLimit)
        // Reuse previews when callers outside DockModel request the same projection.
        let fingerprint = projectionFingerprint(messages: messages, sessionID: sessionID, previewLimit: limit)
        if let memoized = memo.itemsIfFresh(fingerprint: fingerprint) {
            return memoized
        }
        let projected = messages.enumerated().map { index, message in
            item(for: message, ordinal: index + 1, sessionID: sessionID, previewLimit: limit)
        }
        memo.store(items: projected, fingerprint: fingerprint)
        return projected
    }

    /// Loaded messages preceded by stored prompts that are older than the
    /// loaded transcript. Ordinals count positions in the combined list.
    static func items(
        messages: [ChatMessage],
        earlierPrompts: [TranscriptTimelineEntry],
        sessionID: String,
        previewLimit: Int = defaultPreviewLimit
    ) -> [MessageNavigatorItem] {
        let loaded = items(messages: messages, sessionID: sessionID, previewLimit: previewLimit)
        return addingEarlierPrompts(earlierPrompts, to: loaded, sessionID: sessionID, previewLimit: previewLimit)
    }

    static func items(
        messages: [ChatMessage], earlierItems: [MessageNavigatorItem], sessionID: String,
        reusing cache: inout [RowKey: MessageNavigatorItem]
    ) -> [MessageNavigatorItem] {
        var next: [RowKey: MessageNavigatorItem] = [:]
        next.reserveCapacity(messages.count)
        let loaded = messages.enumerated().map { index, message in
            let key = RowKey(message)
            var row =
                cache[key]
                ?? item(
                    for: message, ordinal: index + 1, sessionID: sessionID, previewLimit: defaultPreviewLimit)
            row.ordinal = index + 1
            next[key] = row
            return row
        }
        cache = next
        return earlierItems
            + loaded.map {
                var item = $0
                item.ordinal += earlierItems.count
                return item
            }
    }

    /// A verified prepend leaves every existing loaded item valid. Keep its preview
    /// and update only its position in the combined list.
    static func items(
        prepending messages: ArraySlice<ChatMessage>, to retained: ArraySlice<MessageNavigatorItem>,
        earlierItems: [MessageNavigatorItem], sessionID: String,
        reusing cache: inout [RowKey: MessageNavigatorItem]
    ) -> [MessageNavigatorItem] {
        var items = earlierItems
        items.reserveCapacity(items.count + messages.count + retained.count)
        for message in messages {
            let row = item(
                for: message, ordinal: items.count + 1, sessionID: sessionID, previewLimit: defaultPreviewLimit)
            cache[RowKey(message)] = row
            items.append(row)
        }
        for var row in retained {
            row.ordinal = items.count + 1
            items.append(row)
        }
        return items
    }

    static func event(for message: ChatMessage) -> String? {
        if message.isError || message.activity.contains(where: \.didFail) { return "Failure" }
        if message.systemEvent != nil { return "System event" }
        if message.kanbanNotice != nil { return "Kanban" }
        if !message.activity.isEmpty { return "Activity" }
        if message.hasImages || !message.attachmentURLs.isEmpty { return "Attachment" }
        return nil
    }

    static func item(
        for message: ChatMessage, ordinal: Int, sessionID: String, previewLimit: Int = defaultPreviewLimit
    ) -> MessageNavigatorItem {
        let text = GenerativeUIIntegration.readableText(message)
        return MessageNavigatorItem(
            target: MessageNavigatorTarget(sessionID: sessionID, messageID: message.id), ordinal: ordinal,
            roleLabel: message.role == .user ? "You" : "Herm", preview: boundedPreview(text, limit: previewLimit),
            contentRevision: message.contentRevision, hasImages: message.hasImages, searchText: text,
            event: event(for: message))
    }

    private static func addingEarlierPrompts(
        _ earlierPrompts: [TranscriptTimelineEntry], to loaded: [MessageNavigatorItem], sessionID: String,
        previewLimit: Int
    ) -> [MessageNavigatorItem] {
        guard !earlierPrompts.isEmpty else { return loaded }
        let prompts = earlierPromptItems(earlierPrompts, sessionID: sessionID, previewLimit: previewLimit)
        let offset = prompts.count
        return prompts
            + loaded.map { item in
                var item = item
                item.ordinal += offset
                return item
            }
    }

    static func earlierPromptItems(
        _ earlierPrompts: [TranscriptTimelineEntry], sessionID: String, previewLimit: Int = defaultPreviewLimit
    ) -> [MessageNavigatorItem] {
        let limit = max(minimumPreviewLimit, previewLimit)
        return earlierPrompts.enumerated().map { index, entry in
            MessageNavigatorItem(
                target: MessageNavigatorTarget(
                    sessionID: sessionID, messageID: placeholderMessageID(forRowID: entry.rowID)),
                ordinal: index + 1,
                roleLabel: "You",
                preview: boundedPreview(entry.preview, limit: limit),
                contentRevision: 0,
                hasImages: false,
                searchText: entry.preview,
                storedRowID: entry.rowID
            )
        }
    }

    /// Deterministic identity for a stored prompt that has no loaded message.
    static func placeholderMessageID(forRowID rowID: Int) -> UUID {
        UUID(
            uuidString: String(
                format: "00000000-0000-4000-8000-%012llx", UInt64(truncatingIfNeeded: rowID) & 0xFFFF_FFFF_FFFF))!
    }

    static func search(items: [MessageNavigatorItem], query: String) -> [MessageNavigatorItem] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return items }
        var results: [MessageNavigatorItem] = []
        for item in items {
            guard !Task.isCancelled else { return [] }
            let body = item.searchText.isEmpty ? item.preview : item.searchText
            if matches(normalizedQuery, body: body, role: item.roleLabel) {
                results.append(item)
            }
        }
        return results
    }

    struct StoredSearchProjection: Sendable {
        struct Row: Sendable {
            let id: Int
            let ordinal: Int
            let role: String
            let text: String
            let contentRevision: Int
            let hasImages: Bool
        }
        let rows: [Row]
        let messageCount: Int
        let cost: Int
        static let maximumCachedBytes = 8 * 1024 * 1024
    }

    static func projectStoredSearch(_ stored: RestoredTranscript) throws -> StoredSearchProjection {
        let rowIDs = Dictionary(
            stored.rowIDs.map { ($0.value, $0.key) }, uniquingKeysWith: { min($0, $1) })
        var rows: [StoredSearchProjection.Row] = []
        var cost = 0
        for (index, message) in stored.messages.enumerated() {
            try Task.checkCancellation()
            guard let rowID = rowIDs[message.id] else { continue }
            let text = GenerativeUIIntegration.readableText(message)
            cost += text.utf8.count + 128
            rows.append(
                .init(
                    id: rowID, ordinal: index + 1, role: message.role == .user ? "You" : "Herm",
                    text: text, contentRevision: message.contentRevision, hasImages: message.hasImages))
        }
        return StoredSearchProjection(rows: rows, messageCount: stored.messages.count, cost: cost)
    }

    static func searchStoredPage(
        _ stored: StoredSearchProjection, input: MessageNavigatorSearchRequest, precedingNewerCount: Int
    ) -> [MessageNavigatorItem] {
        let query = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [MessageNavigatorItem] = []
        for row in stored.rows {
            guard !Task.isCancelled else { return [] }
            guard matches(query, body: row.text, role: row.role) else { continue }
            results.append(
                MessageNavigatorItem(
                    target: .init(sessionID: input.sessionID, messageID: placeholderMessageID(forRowID: row.id)),
                    ordinal: row.ordinal - precedingNewerCount - stored.messageCount, roleLabel: row.role,
                    preview: boundedPreview(row.text, limit: defaultPreviewLimit), contentRevision: row.contentRevision,
                    hasImages: row.hasImages, storedRowID: row.id))
        }
        return results
    }

    static func searchLoaded(_ input: MessageNavigatorSearchRequest, olderCount: Int = 0) -> [MessageNavigatorItem] {
        let query = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [MessageNavigatorItem] = []
        var ordinal = olderCount
        for var item in input.snapshot.items where item.storedRowID == nil {
            guard !Task.isCancelled else { return [] }
            ordinal += 1
            let body = item.searchText.isEmpty ? item.preview : item.searchText
            guard matches(query, body: body, role: item.roleLabel) else { continue }
            item.ordinal = ordinal
            results.append(item)
        }
        return results
    }

    private static func matches(_ query: String, body: String, role: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return query.isEmpty || body.range(of: query, options: options) != nil
            || role.range(of: query, options: options) != nil
    }

    static func searchInBackground(items: [MessageNavigatorItem], query: String) async throws -> [MessageNavigatorItem]
    {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            assert(!Thread.isMainThread)
            return search(items: items, query: query)
        }
        return try await withTaskCancellationHandler {
            let results = await worker.value
            try Task.checkCancellation()
            return results
        } onCancel: {
            worker.cancel()
        }
    }

    static func searchLoadedInBackground(_ input: MessageNavigatorSearchRequest, olderCount: Int = 0) async throws
        -> [MessageNavigatorItem]
    {
        let worker = Task.detached(priority: .userInitiated) { searchLoaded(input, olderCount: olderCount) }
        return try await withTaskCancellationHandler {
            let matches = await worker.value
            try Task.checkCancellation()
            return matches
        } onCancel: {
            worker.cancel()
        }
    }

    /// Single-entry memo for the last projection. Lock-guarded rather than
    /// `@MainActor` because tests and SwiftUI both call `items` synchronously
    /// from different isolation domains.
    private static let memo = ItemMemo()

    private final class ItemMemo: @unchecked Sendable {
        private let lock = NSLock()
        private var fingerprint: UInt64 = 0
        private var cachedItems: [MessageNavigatorItem] = []

        func itemsIfFresh(fingerprint: UInt64) -> [MessageNavigatorItem]? {
            lock.lock()
            defer { lock.unlock() }
            guard fingerprint == self.fingerprint else { return nil }
            return cachedItems
        }

        func store(items: [MessageNavigatorItem], fingerprint: UInt64) {
            lock.lock()
            defer { lock.unlock() }
            self.fingerprint = fingerprint
            self.cachedItems = items
        }
    }

    /// FNV-1a over the projection inputs: O(messages) with no string
    /// formatting or body scanning. `ChatMessage.contentRevision` already
    /// stands in for the full Markdown body in row-equality checks, so it is
    /// an equally safe fingerprint component here.
    private static func projectionFingerprint(
        messages: [ChatMessage], sessionID: String, previewLimit: Int
    ) -> UInt64 {
        var value: UInt64 = 1_469_598_103_934_665_603
        func mix(_ byte: UInt8) {
            value ^= UInt64(byte)
            value &*= 1_099_511_628_211
        }
        func mix(_ integer: UInt64) {
            withUnsafeBytes(of: integer.littleEndian) { $0.forEach(mix) }
        }
        sessionID.utf8.forEach(mix)
        mix(UInt64(previewLimit))
        mix(UInt64(messages.count))
        for message in messages {
            withUnsafeBytes(of: message.id) { $0.forEach(mix) }
            mix(UInt64(bitPattern: Int64(message.contentRevision)))
            mix(message.role == .user ? UInt64(1) : 0)
            mix(UInt64(message.images.count + message.restoredImageURLs.count))
            mix(UInt64(bitPattern: Int64(event(for: message)?.hashValue ?? 0)))
        }
        return value
    }

    static func target(
        for messageID: UUID, sessionID: String, visibleIn visibleTargets: [MessageNavigatorTarget]? = nil
    ) -> MessageNavigatorTarget? {
        let target = MessageNavigatorTarget(sessionID: sessionID, messageID: messageID)
        guard let visibleTargets else { return target }
        return visibleTargets.contains(target) ? target : nil
    }

    static func nearestVisibleTarget(
        to requestedTarget: MessageNavigatorTarget, visibleTargets: [MessageNavigatorTarget]
    ) -> MessageNavigatorTarget? {
        guard visibleTargets.contains(requestedTarget) else { return nil }
        return requestedTarget
    }

    static func boundedPreview(_ text: String, limit: Int = defaultPreviewLimit) -> String {
        let safeLimit = max(minimumPreviewLimit, limit)
        // Previews stop at `safeLimit` normalized characters, so normalizing
        // the full transcript-sized body is wasted work that scales with
        // total message bytes on every projection rebuild. Normalizing a
        // bounded head reaches the same truncation verdict whenever it holds
        // enough content; only whitespace-dominated openings that exhaust the
        // head fall back to the full body, keeping the output identical to
        // an unbounded normalization.
        let head = text.prefix(previewHeadScanLimit(for: safeLimit))
        let normalizedHead = normalizePreviewWhitespace(head)
        if normalizedHead.count > safeLimit {
            return String(normalizedHead.prefix(safeLimit - 1)) + "…"
        }
        guard head.endIndex != text.endIndex else { return normalizedHead }
        let normalized = normalizePreviewWhitespace(text)
        guard normalized.count > safeLimit else { return normalized }
        return String(normalized.prefix(safeLimit - 1)) + "…"
    }

    private static func normalizePreviewWhitespace<S: StringProtocol>(_ text: S) -> String {
        String(text)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func previewHeadScanLimit(for safeLimit: Int) -> Int {
        safeLimit * 8 + 64
    }
}

struct MessageNavigatorViewport: Equatable {
    let target: MessageNavigatorTarget
    let index: Int
    let minY: CGFloat
    let maxY: CGFloat
    var contentRevision: Int?
}

struct MessageNavigatorViewportPreferenceKey: PreferenceKey {
    static let defaultValue: [MessageNavigatorViewport] = []

    static func reduce(value: inout [MessageNavigatorViewport], nextValue: () -> [MessageNavigatorViewport]) {
        value.append(contentsOf: nextValue())
    }
}

struct MessageNavigatorView: View {
    let snapshot: MessageNavigatorSnapshot
    private var items: [MessageNavigatorItem] { snapshot.items }
    let sessionID: String
    let visibleTargets: Set<MessageNavigatorTarget>
    /// The find panel stays hidden until the header search action opens it.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isSearchPresented: Bool
    /// The marker rail needs room beside the transcript; search does not.
    var showsMap = true
    var isLoadingHistory = false
    var searchHistory: ((MessageNavigatorSearchRequest) async throws -> [MessageNavigatorItem])?
    var reviewHistory: (() -> Void)?
    let onSelect: (MessageNavigatorItem) -> Void

    @State private var selectedTarget: MessageNavigatorTarget?
    @State private var hoveredTarget: MessageNavigatorTarget?
    @State private var clearHoverTask: Task<Void, Never>?
    @State private var searchQuery = ""
    @State private var hoveredResult: MessageNavigatorTarget?
    /// Full-text matching scans every message body, so results are computed
    /// when the query or items change instead of on every hover render.
    @State private var searchState = MessageNavigatorSearchState()
    @State private var incompleteSearch: MessageNavigatorSearchRequest?
    @FocusState private var isSearchFocused: Bool

    private var hasSearchQuery: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchInput: MessageNavigatorSearchRequest? {
        guard isSearchPresented, hasSearchQuery else { return nil }
        return .init(snapshot: snapshot, sessionID: sessionID, query: searchQuery)
    }

    private var activeTarget: MessageNavigatorTarget? {
        hoveredTarget ?? selectedTarget ?? currentVisibleItem?.target
    }

    private var currentVisibleItem: MessageNavigatorItem? {
        snapshot.middleVisibleItem(in: visibleTargets)
    }

    static func dispatchSelection(
        _ item: MessageNavigatorItem,
        onSelect: @escaping (MessageNavigatorItem) -> Void
    ) {
        onSelect(item)
    }

    static func nextSelectionIndex(
        direction: MoveCommandDirection,
        currentIndex: Int?,
        count: Int
    ) -> Int? {
        guard count > 0 else { return nil }
        let index = currentIndex ?? 0
        switch direction {
        case .up:
            return max(0, index - 1)
        case .down:
            return currentIndex == nil ? 0 : min(count - 1, index + 1)
        default:
            return nil
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if !items.isEmpty {
                    if showsMap {
                        messageMap(in: CGSize(width: 286, height: geometry.size.height))
                            .frame(width: 286, height: geometry.size.height)
                    }
                    if isSearchPresented {
                        searchPanel
                            .frame(width: 300, alignment: .leading)
                            .dockPadding(.top, 10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .transition(DockMotion.reveal(from: .top, reduceMotion: reduceMotion))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.16), value: isSearchPresented)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: sessionID) { _, _ in
            clearHoverTask?.cancel()
            selectedTarget = nil
            hoveredTarget = nil
            searchQuery = ""
            isSearchPresented = false
        }
        .onChange(of: isSearchPresented) { _, presented in
            if !presented { searchQuery = "" }
        }
        .onDisappear {
            clearHoverTask?.cancel()
            hoveredTarget = nil
        }
        .onChange(of: searchInput) { _, input in searchState.invalidateSelection(for: input) }
        .task(id: searchInput) {
            incompleteSearch = nil
            guard let input = searchInput else {
                searchState = MessageNavigatorSearchState()
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let results: [MessageNavigatorItem]
                do {
                    if let searchHistory {
                        let loaded = try await MessageNavigator.searchLoadedInBackground(input)
                        searchState.showLoaded(loaded, for: input, current: searchInput)
                        results = try await searchHistory(input)
                    } else {
                        results = try await MessageNavigator.searchInBackground(
                            items: input.snapshot.items, query: input.query)
                    }
                } catch {
                    if error is CancellationError { throw error }
                    results = try await MessageNavigator.searchInBackground(
                        items: input.snapshot.items, query: input.query)
                    if searchInput == input { incompleteSearch = input }
                }
                try Task.checkCancellation()
                if let item = searchState.complete(results, for: input, current: searchInput) {
                    selectSearchResult(item)
                }
            } catch is CancellationError {
                // A new query, history revision, close, or session change owns the next result.
            } catch {
                assertionFailure("Unexpected search failure: \(error)")
            }
        }
        .onMoveCommand { direction in
            guard hoveredTarget != nil, !items.isEmpty else { return }
            let currentIndex = snapshot.index(of: selectedTarget)
            guard
                let nextIndex = Self.nextSelectionIndex(
                    direction: direction,
                    currentIndex: currentIndex,
                    count: items.count
                )
            else { return }
            let item = items[nextIndex]
            selectedTarget = item.target
            Self.dispatchSelection(item, onSelect: onSelect)
        }
    }

    private var searchPanel: some View {
        let searchResults = searchState.results(for: searchInput)
        let isSearching = hasSearchQuery && !searchState.isComplete(for: searchInput)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                DockIcon(.magnifyingGlass, size: 13, color: Color.dockMetadataText)
                DockTextField("Find a message", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .dockFont(.navigation)
                    .foregroundStyle(Color.dockPrimaryText)
                    .focused($isSearchFocused)
                    .onSubmit(selectFirstSearchResult)
                    .onExitCommand { isSearchPresented = false }
                    .accessibilityLabel("Find a message")
                if let reviewHistory {
                    Button(action: reviewHistory) {
                        DockIcon(.clock, size: 14, color: .dockSecondaryText)
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover).help("Time Machine · Browse loaded messages")
                    .accessibilityLabel("Open Time Machine")
                }
                if hasSearchQuery, !searchResults.isEmpty {
                    Text("\(searchResults.count)")
                        .dockFont(.metadata, weight: .medium).monospacedDigit()
                        .foregroundStyle(Color.dockMetadataText)
                    if isSearching {
                        DockLoadingIndicator().controlSize(.mini).accessibilityLabel("Searching earlier messages")
                    }
                }
                Button {
                    isSearchPresented = false
                } label: {
                    DockIcon(.x, size: 11, color: Color.dockSecondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .help("Close search (Esc)")
                .accessibilityLabel("Close search")
            }
            .dockPadding(.leading, 12)
            .dockPadding(.trailing, 6)
            .frame(height: 38)

            if hasSearchQuery {
                Color.dockBorder.frame(height: DockLayout.hairline)
                if incompleteSearch == searchInput {
                    Text("Earlier messages unavailable")
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockSecondaryText)
                        .dockPadding(.horizontal, 12)
                        .dockPadding(.top, 8)
                }
                if searchResults.isEmpty {
                    Text(
                        isLoadingHistory
                            ? "Searching earlier messages…"
                            : isSearching ? "Searching messages…" : "No matching messages"
                    )
                    .dockFont(.body)
                    .foregroundStyle(Color.dockSecondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dockPadding(.horizontal, 12)
                    .dockPadding(.vertical, 10)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(searchResults) { item in
                                Button {
                                    selectedTarget = item.target
                                    Self.dispatchSelection(item, onSelect: onSelect)
                                    isSearchPresented = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(item.roleLabel)
                                                .dockFont(.metadata, weight: .semibold)
                                                .foregroundStyle(
                                                    item.roleLabel == "You" ? Color.dockAccent : Color.dockPrimaryText)
                                            Text("#\(item.ordinal)")
                                                .dockFont(.compactStatus, weight: .regular).monospacedDigit()
                                                .foregroundStyle(Color.dockMetadataText)
                                        }
                                        Text(item.preview.isEmpty ? "(empty message)" : item.preview)
                                            .dockFont(.body)
                                            .foregroundStyle(Color.dockSecondaryText)
                                            .lineLimit(2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .dockPadding(.horizontal, 8)
                                    .dockPadding(.vertical, 6)
                                    .background(
                                        item.target == hoveredResult ? Color.dockSurface4 : Color.clear,
                                        in: RoundedRectangle(
                                            cornerRadius: DockLayout.controlRadius - 2, style: .continuous)
                                    )
                                    .contentShape(Rectangle())
                                    .onHover {
                                        hoveredResult =
                                            $0 ? item.target : (hoveredResult == item.target ? nil : hoveredResult)
                                    }
                                }
                                .buttonStyle(.dockHover)
                            }
                        }
                        .dockPadding(4)
                    }
                    .frame(maxHeight: 280)
                }
            }
        }
        .dockHUDPanel()
        .onAppear { isSearchFocused = true }
    }

    private func selectFirstSearchResult() {
        guard let input = searchInput, let item = searchState.submit(input) else { return }
        selectSearchResult(item)
    }

    private func selectSearchResult(_ item: MessageNavigatorItem) {
        selectedTarget = item.target
        Self.dispatchSelection(item, onSelect: onSelect)
        isSearchPresented = false
    }

    private func messageMap(in size: CGSize) -> some View {
        let markers = snapshot.markers
        let activeTarget = self.activeTarget
        let activeIndex = markers.firstIndex { $0.target == hoveredTarget }
        let previewItem = snapshot.item(for: hoveredTarget)
        let previewY =
            previewItem.flatMap { item in
                markers.firstIndex(where: { $0.target == item.target }).map {
                    markerY(at: $0, count: markers.count, in: size.height)
                }
            } ?? size.height / 2
        let hoverZoneHeight =
            markers.count > 1
            ? markerTrackHeight(in: size.height) / CGFloat(markers.count - 1) + 2
            : 12

        // Nearest marker for a y inside the strip below.
        func markerIndex(atY y: CGFloat) -> Int? {
            guard !markers.isEmpty else { return nil }
            let trackHeight = markerTrackHeight(in: size.height)
            let fraction = trackHeight > 0 ? (y - 12 - hoverZoneHeight / 2) / trackHeight : 0
            return min(max(0, Int((fraction * CGFloat(markers.count - 1)).rounded())), markers.count - 1)
        }

        return ZStack(alignment: .topLeading) {
            ForEach(Array(markers.enumerated()), id: \.element.id) { index, item in
                let distanceFromHover = activeIndex.map { abs(index - $0) }
                let isHovered = item.target == hoveredTarget
                let width = markerWidth(for: item, isHovered: isHovered, distanceFromHover: distanceFromHover)
                // Plain drawings: a Button or .help here installs AppKit views
                // that swallow the pointer over the resting bars. The strip
                // below owns hover and clicks for the whole rail.
                Capsule()
                    .fill(markerColor(for: item, activeTarget: activeTarget, distanceFromHover: distanceFromHover))
                    .frame(width: width, height: 3)
                    .overlay(alignment: .leading) {
                        if let event = item.event {
                            Circle().fill(event == "Failure" ? Color.dockDestructive : Color.dockAccent)
                                .frame(width: 6, height: 6)
                        }
                    }
                    .frame(width: 28, height: hoverZoneHeight, alignment: .leading)
                    .animation(
                        .easeInOut(duration: 0.16).delay(Double(distanceFromHover ?? 5) * 0.022),
                        value: hoveredTarget
                    )
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel(
                        "Jump to message \(item.ordinal), \(item.roleLabel), \(item.event ?? "") \(item.preview)"
                    )
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction {
                        selectedTarget = item.target
                        Self.dispatchSelection(item, onSelect: onSelect)
                    }
                    // The marker frame must sit inside the rail's bounds:
                    // SwiftUI drops hover for anything drawn outside its parent.
                    .position(x: 14, y: markerY(at: index, count: markers.count, in: size.height))
            }

            // One strip on top of the markers: the wave follows the pointer's y.
            RailPointerStrip(
                onMove: { y in
                    guard let index = markerIndex(atY: y) else { return }
                    clearHoverTask?.cancel()
                    if hoveredTarget != markers[index].target { hoveredTarget = markers[index].target }
                },
                onExit: { if let leaving = hoveredTarget { scheduleHoverClear(for: leaving) } },
                onClick: { y in
                    guard let index = markerIndex(atY: y) else { return }
                    selectedTarget = markers[index].target
                    Self.dispatchSelection(markers[index], onSelect: onSelect)
                }
            )
            // Exactly the marker column (28pt): the preview card starts at x=27,
            // so a wider strip would treat hovering the card as hovering the rail.
            .frame(width: 28, height: markerTrackHeight(in: size.height) + hoverZoneHeight + 24)
            .position(x: 14, y: size.height / 2)

            if let previewItem {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        "\(previewItem.ordinal) · \(previewItem.roleLabel)"
                            + (previewItem.event.map { " · " + $0 } ?? "")
                    )
                    .dockFont(.compactStatus, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    Text(previewItem.preview.isEmpty ? "(empty message)" : previewItem.preview)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockSecondaryText)
                        .lineLimit(2)
                }
                .dockPadding(.horizontal, 9)
                .dockPadding(.vertical, 7)
                .frame(width: 160, alignment: .leading)
                .dockHUDPanel()
                .position(x: 107, y: min(max(previewY, 52), max(52, size.height - 40)))
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .animation(.dockEase(duration: 0.16), value: hoveredTarget)
        .animation(.dockEase(duration: 0.16), value: selectedTarget)
    }

    private func markerY(at index: Int, count: Int, in height: CGFloat) -> CGFloat {
        let trackHeight = markerTrackHeight(in: height)
        let top = (height - trackHeight) / 2
        guard count > 1 else { return height / 2 }
        return top + CGFloat(index) / CGFloat(count - 1) * trackHeight
    }

    private func markerTrackHeight(in height: CGFloat) -> CGFloat {
        min(max(0, height - 24), height * 0.30)
    }

    private func scheduleHoverClear(for leavingTarget: MessageNavigatorTarget) {
        clearHoverTask?.cancel()
        clearHoverTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, hoveredTarget == leavingTarget else { return }
            hoveredTarget = nil
        }
    }

    private func markerWidth(for item: MessageNavigatorItem, isHovered: Bool, distanceFromHover: Int?) -> CGFloat {
        guard let distanceFromHover else { return visibleTargets.contains(item.target) ? 10 : 6 }
        return switch distanceFromHover {
        case 0: 26
        case 1: 21
        case 2: 16
        case 3: 12
        case 4: 9
        default: isHovered ? 26 : 6
        }
    }

    private func markerColor(
        for item: MessageNavigatorItem, activeTarget: MessageNavigatorTarget?, distanceFromHover: Int?
    ) -> Color {
        if item.target == activeTarget { return Color.dockAccent }
        if let distanceFromHover, distanceFromHover <= 3 {
            return Color.dockAccent.opacity(0.72 - Double(distanceFromHover) * 0.16)
        }
        if visibleTargets.contains(item.target) { return Color.dockPrimaryText.opacity(0.9) }
        return Color.dockMetadataText.opacity(0.62)
    }

}

/// AppKit tracking area for the marker rail. SwiftUI hover and tap regions
/// here drifted left of the drawn bars; an NSView's tracking area follows the
/// view's real frame. Reports the pointer's y in the strip's top-left space.
struct RailPointerStrip: NSViewRepresentable {
    var onMove: (CGFloat) -> Void
    var onExit: () -> Void
    var onClick: (CGFloat) -> Void

    func makeNSView(context: Context) -> StripView { StripView() }

    func updateNSView(_ view: StripView, context: Context) {
        view.onMove = onMove
        view.onExit = onExit
        view.onClick = onClick
        view.callbacksReady = true
        view.deferRefreshPointer()
    }

    /// Events wake the rail; polling while inside catches swallowed exit events
    /// and changes in the topmost window under a stationary pointer.
    final class StripView: NSView {
        var onMove: (CGFloat) -> Void = { _ in }
        var onExit: () -> Void = {}
        var onClick: (CGFloat) -> Void = { _ in }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var timer: Timer?
        private var clickMonitor: Any?
        private var observers: [NSObjectProtocol] = []
        private weak var observedWindow: NSWindow?
        private var previousMouseMovedEvents = false
        private var pointerTrackingArea: NSTrackingArea?
        private weak var monitoredMove: NSEvent?
        private var refreshQueued = false
        private var lastY: CGFloat?
        var callbacksReady = false
        var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
        var windowNumberAtPoint: (NSPoint) -> Int = {
            NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            // AppKit keeps an inVisibleRect area aligned as the rail moves or resizes.
            guard pointerTrackingArea == nil else { return }
            let area = NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(area)
            pointerTrackingArea = area
        }

        override func mouseEntered(with event: NSEvent) { refreshPointer() }
        override func mouseMoved(with event: NSEvent) {
            // The local monitor normally sees this very event first.
            defer { monitoredMove = nil }
            if event !== monitoredMove { refreshPointer() }
        }
        override func mouseExited(with event: NSEvent) { refreshPointer() }
        override func layout() {
            super.layout()
            deferRefreshPointer()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            cleanup()
            guard let window else { return }
            observedWindow = window
            previousMouseMovedEvents = window.acceptsMouseMovedEvents
            window.acceptsMouseMovedEvents = true
            for name in [
                NSWindow.didChangeOcclusionStateNotification, NSWindow.didMoveNotification,
                NSWindow.didResizeNotification, NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
            ] {
                observers.append(
                    NotificationCenter.default.addObserver(
                        forName: name, object: window, queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.deferRefreshPointer() }
                    })
            }
            clickMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            ) { [weak self] event in
                self?.handlePointerEvent(event) ?? event
            }
            deferRefreshPointer()
        }

        func handlePointerEvent(_ event: NSEvent) -> NSEvent {
            if event.type == .leftMouseDown {
                if event.window === window, let sample = pointerInStrip(),
                    windowNumberAtPoint(sample.point) == sample.windowNumber
                {
                    onClick(sample.y)
                }
            } else if event.window === window || timer != nil {
                if event.type == .mouseMoved { monitoredMove = event }
                refreshPointer()
            }
            return event
        }

        private func stopPolling(deferExit: Bool = false) {
            timer?.invalidate()
            timer = nil
            if lastY != nil {
                lastY = nil
                if deferExit {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.lastY == nil else { return }
                        self.onExit()
                    }
                } else {
                    onExit()
                }
            }
        }

        private func cleanup() {
            if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
            clickMonitor = nil
            monitoredMove = nil
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
            if let observedWindow, observedWindow.acceptsMouseMovedEvents {
                observedWindow.acceptsMouseMovedEvents = previousMouseMovedEvents
            }
            observedWindow = nil
            stopPolling(deferExit: true)
        }

        func deferRefreshPointer() {
            guard !refreshQueued else { return }
            refreshQueued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                refreshQueued = false
                refreshPointer()
            }
        }

        func refreshPointer() {
            guard let sample = pointerInStrip() else {
                stopPolling()
                return
            }
            if timer == nil {
                // Tracking, drag and window events drive the hover wave immediately.
                // Only missed exits and a window covering the parked pointer need polling.
                timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshPointer() }
                }
                timer?.tolerance = 0.04
            }
            guard callbacksReady else { return }
            let y = windowNumberAtPoint(sample.point) == sample.windowNumber ? sample.y : nil
            defer { lastY = y }
            switch RailPointerSample.next(previous: lastY, current: y) {
            case .move(let y): onMove(y)
            case .exit: onExit()
            case nil: break
            }
        }

        isolated deinit {
            timer?.invalidate()
            if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            if let observedWindow, observedWindow.acceptsMouseMovedEvents {
                observedWindow.acceptsMouseMovedEvents = previousMouseMovedEvents
            }
        }

        private func pointerInStrip() -> (point: NSPoint, windowNumber: Int, y: CGFloat)? {
            guard let window, window.isVisible, window.occlusionState.contains(.visible) else { return nil }
            let pointer = pointerLocation()
            let inWindow = window.convertPoint(fromScreen: pointer)
            let local = convert(inWindow, from: nil)
            guard bounds.contains(local) else { return nil }
            return (pointer, window.windowNumber, local.y)
        }
    }
}

/// What one pointer sample means for the rail: a new position or leaving it.
/// A stationary pointer reports nothing, so hover state isn't rewritten on fallback polls.
enum RailPointerSample: Equatable {
    case move(CGFloat)
    case exit

    static func next(previous: CGFloat?, current: CGFloat?) -> Self? {
        if let current { return current == previous ? nil : .move(current) }
        return previous == nil ? nil : .exit
    }
}
