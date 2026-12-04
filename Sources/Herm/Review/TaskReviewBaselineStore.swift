import Foundation

@MainActor
struct TaskReviewBaselineStore {
    struct Subject: Codable, Equatable {
        let home: String
        let profile: String
        let board: String
        let task: String
        let project: String
        let repository: String

        init?(route: TaskReviewRoute) {
            guard let board = route.evidence.identity.boardSlug else { return nil }
            let environment = HermesEnvironment.processEnvironment()
            let localHome =
                environment["HERMES_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermes").path
            home = Self.canonical(localHome)
            profile = route.profileID
            self.board = board
            task = route.evidence.identity.taskID
            project = route.evidence.projectID
            repository = Self.canonical(route.projectPath)
        }

        private static func canonical(_ path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        }
    }

    struct Revision: Codable, Equatable {
        let head: String
        let runID: Int64
    }

    private struct Entry: Codable {
        let subject: Subject
        let revision: Revision
    }

    private struct File: Codable {
        let version: Int
        var entries: [Entry]
    }

    private let store: WorkspacePresentationStore
    private static let key = "task-review-baselines"
    init(store: WorkspacePresentationStore = .shared) { self.store = store }

    func baseline(for subject: Subject) -> Revision? {
        guard let file = read(), let entry = file.entries.first(where: { $0.subject == subject }),
            TaskReviewRange.isCommitID(entry.revision.head), entry.revision.runID > 0
        else { return nil }
        return entry.revision
    }

    func remember(_ revision: Revision, for subject: Subject) -> Bool {
        guard TaskReviewRange.isCommitID(revision.head), revision.runID > 0, var file = read() else { return false }
        file.entries.removeAll { $0.subject == subject }
        file.entries.insert(Entry(subject: subject, revision: revision), at: 0)
        file.entries = Array(file.entries.prefix(64))
        store.saveReferences(file, identity: Self.key)
        return baseline(for: subject) == revision
    }

    private func read() -> File? {
        guard let raw = store.defaultsData(Self.key) else { return File(version: 1, entries: []) }
        guard raw.count < 1_048_576, let file = try? JSONDecoder().decode(File.self, from: raw), file.version == 1,
            file.entries.count <= 64
        else { return nil }
        return file
    }
}
