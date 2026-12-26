import Darwin
import Foundation
import os

struct PlanFileRevision: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let bytes: Int64
    let modifiedAt: Date
    let changeSeconds: Int
    let changeNanoseconds: Int

    init?(_ file: URL) {
        var info = stat()
        guard
            file.withUnsafeFileSystemRepresentation({ path in
                guard let path else { return false }
                return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
            })
        else { return nil }
        device = info.st_dev
        inode = info.st_ino
        bytes = info.st_size
        modifiedAt = Date(
            timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
                + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
        changeSeconds = info.st_ctimespec.tv_sec
        changeNanoseconds = info.st_ctimespec.tv_nsec
    }
}

/// Shared by visible Plan rails and Markdown previews. Call off the main actor.
final class PlanFileCache: Sendable {
    static let shared = PlanFileCache()
    static let maximumPlanBytes = 1_000_000

    struct Preview: Sendable {
        let revision: PlanFileRevision?
        let content: ArtifactTextPreview.Content
        let map: SpecMap?
    }

    private struct Parsed {
        let fallback: String
        let map: SpecMap
        let usesFallbackTitle: Bool
    }

    private enum Use: Hashable {
        case rail, linked, preview, truncatedPreview
    }

    private final class Contents {
        let data: Data
        lazy var fullText = String(data: data, encoding: .utf8)
        lazy var previewContent = ArtifactTextPreview.Content.decode(data)
        var maps: [Use: Parsed] = [:]

        init(data: Data) { self.data = data }

        func map(text: String, use: Use, fallback: () -> String) -> SpecMap {
            if let match = maps[use] { return match.map }
            // A heading-supplied title makes fallback names irrelevant. A truncated
            // preview has different source text and keeps its own projection.
            if use != .truncatedPreview,
                let shared = maps.first(where: {
                    $0.key != .truncatedPreview && !$0.value.usesFallbackTitle
                })
            {
                maps[use] = shared.value
                return shared.value.map
            }
            let title = fallback()
            if use != .truncatedPreview,
                let shared = maps.first(where: { $0.key != .truncatedPreview && $0.value.fallback == title })
            {
                maps[use] = shared.value
                return shared.value.map
            }
            let (map, usesFallbackTitle) = SpecMapParser.parseWithTitleSource(text, fallbackTitle: title)
            maps[use] = Parsed(fallback: title, map: map, usesFallbackTitle: usesFallbackTitle)
            return map
        }
    }

    private final class Entry: Sendable {
        let revision: PlanFileRevision
        let readLimit: Int
        private let contents = OSAllocatedUnfairLock(uncheckedState: Optional<Contents>.none)

        init(revision: PlanFileRevision) {
            self.revision = revision
            readLimit =
                revision.bytes <= PlanFileCache.maximumPlanBytes
                ? PlanFileCache.maximumPlanBytes : ArtifactTextPreview.Content.limit
        }

        func read<Value>(at file: URL, _ use: (Contents) -> Value?) -> Value? {
            contents.withLockUnchecked { contents in
                guard !Task.isCancelled else { return nil }
                if let contents { return use(contents) }
                guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
                defer { try? handle.close() }
                guard let data = try? handle.read(upToCount: readLimit + 1) ?? Data(),
                    PlanFileRevision(file) == revision
                else { return nil }
                let loaded = Contents(data: data)
                contents = loaded
                return use(loaded)
            }
        }
    }

    /// One stream and one serialized walk per root, even with several visible rails.
    private final class Inventory: Sendable {
        struct Root: Equatable {
            let device: Int32
            let inode: UInt64
            let seconds: Int
            let nanos: Int

            init?(_ url: URL) {
                var info = stat()
                guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
                device = info.st_dev
                inode = info.st_ino
                seconds = info.st_mtimespec.tv_sec
                nanos = info.st_mtimespec.tv_nsec
            }
        }

        struct Snapshot {
            var root: Root?
            var expiresAt: TimeInterval = 0
            var files: [URL] = []
            var watcher: RepositoryWatchService?
        }

        private let snapshot = OSAllocatedUnfairLock(uncheckedState: Snapshot())
        private let dirty = OSAllocatedUnfairLock(initialState: false)

        func candidates(_ service: PlanArtifactService, maxAge: TimeInterval) -> [URL] {
            snapshot.withLockUnchecked { snapshot in
                // A cheap root check also catches creation, removal and replacement
                // while there is no stream or a notification is still in transit.
                let root = Root(service.plansRoot)
                if root == nil {
                    snapshot = Snapshot()
                    return []
                }
                let changed = dirty.withLock { flag in
                    defer { flag = false }
                    return flag
                }
                let now = ProcessInfo.processInfo.systemUptime
                if !changed, snapshot.root == root, snapshot.expiresAt > now { return snapshot.files }
                if snapshot.root?.inode != root?.inode || snapshot.root?.device != root?.device {
                    let watcher = RepositoryWatchService()
                    watcher.onEvent = { [dirty] _, _ in dirty.withLock { $0 = true } }
                    watcher.synchronize(["plans": service.plansRoot.resolvingSymlinksInPath().path])
                    snapshot.watcher = watcher
                }
                let files = service.planFileCandidates()
                guard !Task.isCancelled else {
                    dirty.withLock { $0 = true }
                    return []
                }
                snapshot.root = root
                snapshot.files = files
                snapshot.expiresAt = now + maxAge
                return files
            }
        }
    }

    private let files = OSAllocatedUnfairLock(
        uncheckedState: {
            let entries = NSCache<NSString, Entry>()
            entries.countLimit = 64
            entries.totalCostLimit = 16_000_000
            return entries
        }())
    private let inventories = OSAllocatedUnfairLock(
        uncheckedState: {
            let entries = NSCache<NSURL, Inventory>()
            entries.countLimit = 16
            return entries
        }())

    func candidates(in service: PlanArtifactService, maxAge: TimeInterval) -> [URL] {
        guard maxAge > 0 else { return service.planFileCandidates() }
        let key = service.plansRoot as NSURL
        let inventory = inventories.withLockUnchecked { entries in
            if let cached = entries.object(forKey: key) { return cached }
            let entry = Inventory()
            entries.setObject(entry, forKey: key)
            return entry
        }
        return inventory.candidates(service, maxAge: maxAge)
    }

    func plan(at file: URL, maxBytes: Int, linked: Bool, title: (String) -> String) -> (PlanFileRevision, SpecMap)? {
        guard let revision = PlanFileRevision(file), revision.bytes <= maxBytes,
            FileManager.default.isReadableFile(atPath: file.path)
        else { return nil }
        return entry(at: file, revision: revision).read(at: file) { contents in
            guard contents.data.count <= maxBytes, let text = contents.fullText else { return nil }
            return (revision, contents.map(text: text, use: linked ? .linked : .rail) { title(text) })
        }
    }

    func preview(at file: URL, kind: FilePreviewKind?, after previous: PlanFileRevision?) -> Preview? {
        guard kind == .html else { return preview(at: file, markdown: kind == .markdown, after: previous) }
        guard let revision = PlanFileRevision(file) else { return Preview(revision: nil, content: .missing, map: nil) }
        guard revision != previous else { return nil }
        if let html = HermesInlinePreview.load(file) {
            return Preview(revision: revision, content: .text(html, truncated: false), map: nil)
        }
        return Preview(revision: revision, content: ArtifactTextPreview.Content.load(file), map: nil)
    }

    func preview(at file: URL, markdown: Bool, after previous: PlanFileRevision?) -> Preview? {
        let revision = PlanFileRevision(file)
        if let previous, revision == previous { return nil }
        guard let revision else { return Preview(revision: nil, content: .missing, map: nil) }
        if !markdown {
            return Preview(revision: revision, content: ArtifactTextPreview.Content.load(file), map: nil)
        }
        let preview = entry(at: file, revision: revision).read(at: file) { contents in
            let content = contents.previewContent
            let map: SpecMap?
            if case .text(let text, let truncated) = content {
                map = contents.map(text: text, use: truncated ? .truncatedPreview : .preview) { file.lastPathComponent }
            } else {
                map = nil
            }
            return Preview(revision: revision, content: content, map: map)
        }
        return preview ?? Preview(revision: nil, content: .missing, map: nil)
    }

    private func entry(at file: URL, revision: PlanFileRevision) -> Entry {
        let key = file.standardizedFileURL.path as NSString
        // Only registry operations share a lock. File reads and maps serialize per revision.
        return files.withLockUnchecked { entries in
            if let cached = entries.object(forKey: key), cached.revision == revision { return cached }
            let entry = Entry(revision: revision)
            entries.setObject(entry, forKey: key, cost: min(Int(revision.bytes), entry.readLimit + 1) * 3)
            return entry
        }
    }
}
