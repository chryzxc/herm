import Foundation

/// One review note on a previewed file. A nil quote is a general note.
struct FileAnnotation: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var quote: String?
    /// UTF-16 offset of the quote in the rendered document when it was made;
    /// picks the right occurrence when the quote appears more than once.
    var location: Int?
    /// Free-form: "add X here", "remove this", "say Y instead".
    var note: String
    /// nil while a draft; drafts are what the next send includes.
    var sentAt: Date?
    /// Set when a rewrite removed the quoted text — likely addressed.
    var resolved = false
}

struct FileReview: Codable, Equatable, Sendable {
    var annotations: [FileAnnotation] = []
    /// File contents at the last send, so the pane can show what changed.
    var baseline: String?
}

/// The open attachment diff plus per-file review notes. Shared because chat
/// attachment cards have no handle on the view that owns the inspector.
@MainActor
final class FilePreviewCenter: ObservableObject {
    static let shared = FilePreviewCenter()

    @Published var attachmentDiff: RepositoryAttachmentChanges?
    /// A file the next preview of it should open in Plan view; the pane clears it on use.
    @Published var planRequest: String?

    func openDiff(_ changes: RepositoryAttachmentChanges) {
        attachmentDiff = changes
    }
    @Published private(set) var reviews: [String: FileReview] {
        didSet { save() }
    }

    private let fileURL: URL
    private var pendingSave: DispatchWorkItem?
    private let saveQueue = DispatchQueue(label: "io.github.chryzxc.Herm.file-reviews-save", qos: .utility)

    init(fileURL: URL? = nil) {
        let supportRoot =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        self.fileURL = fileURL ?? supportRoot.appendingPathComponent("Herm/file-reviews.json")
        self.reviews =
            (try? Data(contentsOf: self.fileURL))
            .flatMap { try? JSONDecoder().decode([String: FileReview].self, from: $0) } ?? [:]
    }

    func review(_ path: String) -> FileReview { reviews[path] ?? FileReview() }

    /// Tabs reopen with Annotate on while unsent notes are waiting.
    func hasDrafts(_ path: String) -> Bool { reviews[path]?.annotations.contains { $0.sentAt == nil } ?? false }

    func add(_ annotation: FileAnnotation, to path: String) {
        reviews[path, default: FileReview()].annotations.append(annotation)
    }

    func update(_ annotation: FileAnnotation, in path: String) {
        guard let index = reviews[path]?.annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        reviews[path]?.annotations[index] = annotation
    }

    func remove(_ id: UUID, from path: String) {
        reviews[path]?.annotations.removeAll { $0.id == id }
        dropIfEmpty(path)
    }

    func markSent(_ path: String, baseline: String) {
        guard var review = reviews[path] else { return }
        for index in review.annotations.indices where review.annotations[index].sentAt == nil {
            review.annotations[index].sentAt = .now
        }
        review.baseline = baseline
        reviews[path] = review
    }

    /// After the file changes, sent notes whose quote is gone count as addressed.
    func reconcile(_ path: String, preview: ArtifactTextPreview.Content) async {
        // A missing quote may still be present beyond a truncated preview.
        guard case .text(let contents, truncated: false) = preview, !Task.isCancelled,
            let notes = reviews[path]?.annotations,
            notes.contains(where: { $0.sentAt != nil && $0.quote != nil })
        else { return }
        let worker = Task.detached(priority: .utility) {
            let document = FileAnnotationText(contents)
            var changes: [UUID: FileAnnotation] = [:]
            for note in notes where note.sentAt != nil {
                guard !Task.isCancelled else { break }
                guard let quote = note.quote else { continue }
                let resolved = !document.contains(quote)
                if note.resolved != resolved { changes[note.id] = note }
            }
            return changes
        }
        let changes = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, !changes.isEmpty, var review = reviews[path] else { return }
        // Do not roll back edits or resurrect notes removed while the document was being searched.
        for index in review.annotations.indices {
            let note = review.annotations[index]
            if changes[note.id] == note { review.annotations[index].resolved.toggle() }
        }
        if review != reviews[path] { reviews[path] = review }
    }

    func clearSent(_ path: String) {
        reviews[path]?.annotations.removeAll { $0.sentAt != nil }
        reviews[path]?.baseline = nil
        dropIfEmpty(path)
    }

    private func dropIfEmpty(_ path: String) {
        if let review = reviews[path], review.annotations.isEmpty, review.baseline == nil { reviews[path] = nil }
    }

    private func save() {
        let snapshot = reviews
        pendingSave?.cancel()
        let work = DispatchWorkItem { @Sendable [fileURL] in
            do {
                try PrivateDataFile.write(JSONEncoder().encode(snapshot), to: fileURL)
            } catch {
                DispatchQueue.main.async { DebugLog.write("file reviews: persistence failed") }
            }
        }
        pendingSave = work
        saveQueue.async(execute: work)
    }

    /// Drain ordered saves before termination or reading the durable snapshot.
    func flushSaves() { saveQueue.sync {} }
}

/// What a `TextAnnotator` reviews. Notes are stored in `FilePreviewCenter`
/// under `key`; file paths and message keys never collide.
enum AnnotationSource: Equatable {
    case file(URL)
    case message(id: UUID, text: String)

    var key: String {
        switch self {
        case .file(let url): url.path
        case .message(let id, _): "message:\(id.uuidString)"
        }
    }

    var title: String {
        switch self {
        case .file(let url): url.lastPathComponent
        case .message(_, let text): FileAnnotationText.excerpt(text, limit: 32)
        }
    }

    func prompt(_ annotations: [FileAnnotation]) -> String {
        switch self {
        case .file(let url): FileAnnotationText.prompt(path: url.path, annotations: annotations)
        case .message(_, let text):
            FileAnnotationText.prompt(messageExcerpt: FileAnnotationText.excerpt(text), annotations: annotations)
        }
    }

    /// The plain "Add to chat" reference used when there are no notes yet.
    var referenceBody: String {
        switch self {
        case .file(let url): "Regarding `\(url.path)`:"
        case .message(_, let text): "Regarding this earlier chat message: “\(FileAnnotationText.excerpt(text))”"
        }
    }
}

struct FileAnnotationText {
    private let document: String

    private let searchOptions: String.CompareOptions

    init(_ contents: String) {
        document = Self.normalized(contents)
        // Only ASCII documents can skip Unicode equivalence checks on every quote.
        searchOptions = document.utf8.allSatisfy { $0 < 128 } ? .literal : []
    }

    /// Lowercased alphanumerics with single spaces, so rendered selections
    /// (which have lost `**`, backticks, link syntax) match the raw Markdown.
    static func normalized(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var space = false
        let alphanumerics = CharacterSet.alphanumerics
        for scalar in text.lowercased().unicodeScalars {
            if alphanumerics.contains(scalar) {
                if space { result.append(" ") }
                result.unicodeScalars.append(scalar)
                space = false
            } else {
                space = !result.isEmpty
            }
        }
        return result
    }

    func contains(_ quote: String) -> Bool {
        let needle = Self.normalized(quote)
        return !needle.isEmpty && document.range(of: needle, options: searchOptions) != nil
    }

    /// The occurrence of `quote` in `rendered` nearest to `hint`.
    static func range(of quote: String, in rendered: String, near hint: Int?) -> NSRange? {
        let haystack = rendered as NSString
        var best: NSRange?
        var search = NSRange(location: 0, length: haystack.length)
        while true {
            let found = haystack.range(of: quote, options: [], range: search)
            guard found.location != NSNotFound else { break }
            if best == nil || abs(found.location - (hint ?? 0)) < abs(best!.location - (hint ?? 0)) { best = found }
            let next = found.location + max(found.length, 1)
            guard next < haystack.length else { break }
            search = NSRange(location: next, length: haystack.length - next)
        }
        return best
    }

    static func prompt(path: String, annotations: [FileAnnotation]) -> String {
        prompt(
            intro:
                "Please revise `\(path)` in place based on my review notes. Leave everything I didn't comment on unchanged.",
            annotations: annotations)
    }

    static func prompt(messageExcerpt: String, annotations: [FileAnnotation]) -> String {
        prompt(
            intro: "Here are my notes on this earlier chat message: “\(messageExcerpt)”. Please address each one.",
            annotations: annotations)
    }

    /// The message's first line, trimmed to a short, single-line quote.
    static func excerpt(_ text: String, limit: Int = 80) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let collapsed = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.count > limit ? "\(collapsed.prefix(limit))…" : collapsed
    }

    private static func prompt(intro: String, annotations: [FileAnnotation]) -> String {
        var lines = [intro]
        for (index, annotation) in annotations.enumerated() {
            let quote = annotation.quote.map { "\"\($0.replacingOccurrences(of: "\n", with: " "))\"" }
            let line = quote.map { "\($0) → \(annotation.note)" } ?? "[General] \(annotation.note)"
            lines.append("\(index + 1). \(line)")
        }
        return lines.joined(separator: "\n")
    }

    struct DiffLine: Equatable, Sendable {
        let sign: Character
        let text: String
    }

    /// Removed (-) then inserted (+) lines, each in document order.
    static func lineDiff(old: String, new: String) -> [DiffLine] {
        let oldLines = old.components(separatedBy: "\n")
        let newLines = new.components(separatedBy: "\n")
        let diff = newLines.difference(from: oldLines)
        func lines(_ changes: [CollectionDifference<String>.Change], sign: Character) -> [DiffLine] {
            changes.map { change -> (Int, String) in
                switch change {
                case .remove(let offset, let line, _), .insert(let offset, let line, _): (offset, line)
                }
            }
            .sorted { $0.0 < $1.0 }
            .map { DiffLine(sign: sign, text: $0.1) }
        }
        return lines(diff.removals, sign: "-") + lines(diff.insertions, sign: "+")
    }
}
