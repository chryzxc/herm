import Combine
import Foundation

/// Transient interaction state shared by compact and expanded presentations of one review.
@MainActor
final class DiffReviewState: ObservableObject {
    let viewport = DiffViewportState()
    @Published var contextPatch: String?
    @Published var contextError: String?
    @Published var loadingContext = false
    @Published var contextLines = 3
    @Published var splitOverride: Bool?
    @Published var wrapsOverride: Bool?
    @Published var findRequest = 0
    @Published var showsBlame = false
    @Published var loadingBlame = false
    @Published var blame = DiffBlame()
    private var blameGeneration = 0

    func resetBlame() {
        blameGeneration += 1
        showsBlame = false
        loadingBlame = false
        blame = DiffBlame()
    }

    func toggleBlame(loader: (() async -> DiffBlame)?) {
        if showsBlame {
            resetBlame()
            return
        }
        showsBlame = true
        guard let loader else {
            blame = DiffBlame(reason: "Blame unavailable for this comparison.")
            return
        }
        blameGeneration += 1
        let generation = blameGeneration
        loadingBlame = true
        Task {
            let loaded = await loader()
            guard generation == blameGeneration, showsBlame else { return }
            blame = loaded
            loadingBlame = false
        }
    }
    @Published var owner: HermesSession?
    @Published private(set) var pendingNote: RevisionNote?
    @Published var note = "" { didSet { noteError = nil } }
    @Published private(set) var noteError: String?
    let revisionNotes: RevisionNoteStore
    var activeSourceIdentity = ""
    private var notesSubscription: AnyCancellable?
    private var documents: [(input: String, value: DiffDocument)] = []

    func document(path: String, patch: String) -> DiffDocument {
        if let index = documents.firstIndex(where: { $0.value.path == path && $0.input == patch }) {
            let cached = documents.remove(at: index)
            documents.append(cached)
            return cached.value
        }
        let value = DiffDocument(path: path, patch: patch)
        if documents.count == 2 { documents.removeFirst() }
        documents.append((patch, value))
        return value
    }

    var notes: [RevisionNote] {
        get { revisionNotes.notes }
        set { revisionNotes.notes = newValue }
    }
    init(revisionNotes: RevisionNoteStore? = nil) {
        self.revisionNotes = revisionNotes ?? RevisionNoteStore()
        notesSubscription = self.revisionNotes.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }
    @Published private(set) var editingNoteID: UUID?
    @Published private(set) var replacingAnchor = false

    func replaceAnchor(of original: RevisionNote) {
        guard var draft = pendingNote, draft.path == original.path, editingNoteID == nil else { return }
        draft.id = original.id
        draft.disposition = original.disposition
        pendingNote = draft
        editingNoteID = original.id
        replacingAnchor = true
        note = original.text
    }
    /// Bumped per begin/edit so a closing popover only discards the draft it opened.
    private(set) var noteGeneration = 0

    func beginNote(
        selection: DiffSelection, documentID: String, path: String, comparison: DiffComparisonIdentity?,
        lines: [DiffLine] = []
    ) {
        guard selection.first != nil else {
            contextError = "Select a source line before adding a revision note."
            return
        }
        noteGeneration += 1
        replacingAnchor = false
        pendingNote = RevisionNote(
            documentID: documentID, path: path, selection: selection, text: "", comparison: comparison,
            anchorWindow: lines.isEmpty ? nil : RevisionAnchor(selection: selection, lines: lines))
        note = ""
        editingNoteID = nil
    }
    func editNote(_ value: RevisionNote) {
        replacingAnchor = false
        noteGeneration += 1
        pendingNote = value
        editingNoteID = value.id
        note = value.text
    }
    func cancelNote(generation: Int) {
        if generation == noteGeneration { cancelNote() }
    }
    func cancelNote() {
        replacingAnchor = false
        pendingNote = nil
        editingNoteID = nil
        note = ""
    }
    @discardableResult func saveNote() -> Bool {
        guard var value = pendingNote, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        guard note.utf8.count <= 16 * 1024 else {
            noteError = "Keep each revision note within 16 KiB. Shorten the text before saving."
            return false
        }
        value.text = note
        if let editingNoteID {
            guard let index = notes.firstIndex(where: { $0.id == editingNoteID }) else {
                noteError = "This note was removed elsewhere. Your edited text is kept; copy it before closing."
                return false
            }
            if replacingAnchor {
                guard value.documentID == activeSourceIdentity else {
                    noteError = "The source changed. Select the new location again."
                    return false
                }
                value.disposition = notes[index].disposition
                notes[index] = value
            } else {
                notes[index].text = value.text
            }
        } else {
            guard notes.count < 100 else {
                noteError = "You have 100 notes. Remove some before adding another."
                return false
            }
            notes.append(value)
        }
        cancelNote()
        return true
    }
    func deleteEditingNote() {
        if let editingNoteID { notes.removeAll { $0.id == editingNoteID } }
        cancelNote()
    }
}
