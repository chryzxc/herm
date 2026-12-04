import Foundation

/// The reserved header on an explicitly planned GitHub item and the observation
/// format shared with Scripts/watch-task-source.py. Neither carries remote prose.
enum TaskSourceTracking {
    static let author = "Herm source sync"

    enum State: String, Sendable {
        case open, closed, merged, missing

        var title: String { self == .missing ? "Not found or inaccessible" : rawValue.capitalized }

        fileprivate var reportTitle: String {
            self == .missing ? "not found or no longer accessible" : rawValue
        }
    }

    struct Observation: Equatable, Sendable {
        let state: State
        let revision: Date?
    }

    struct Link: Equatable, Sendable {
        let url: String
        let itemID: Int

        init?(url: String, itemID: Int) {
            let prefix = "https://github.com/"
            guard itemID > 0, url.hasPrefix(prefix) else { return nil }
            let parts = url.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 4, Self.validName(parts[0]), Self.validName(parts[1]),
                parts[2] == "issues" || parts[2] == "pull", let number = Int(parts[3]), number > 0,
                String(number) == parts[3]
            else { return nil }
            self.url = url
            self.itemID = itemID
        }

        init?(body: String?) {
            let lines = body?.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false) ?? []
            let source = "Source: "
            let marker = "GitHub item ID: "
            guard lines.count >= 2, lines[0].hasPrefix(source), lines[1].hasPrefix(marker),
                let itemID = Int(lines[1].dropFirst(marker.count)),
                "\(marker)\(itemID)" == lines[1]
            else { return nil }
            self.init(url: String(lines[0].dropFirst(source.count)), itemID: itemID)
        }

        var header: String { "Source: \(url)\nGitHub item ID: \(itemID)" }

        private func report(for result: Observation) -> String {
            let revision = result.revision.map { "\nGitHub updated: \($0.ISO8601Format())" } ?? ""
            return "GitHub source: \(result.state.reportTitle)\n\(header)\(revision)"
        }

        func observation(from report: String) -> Observation? {
            let lines = report.split(separator: "\n", omittingEmptySubsequences: false)
            guard let first = lines.first, first.hasPrefix("GitHub source: ") else { return nil }
            let stateText = first.dropFirst("GitHub source: ".count)
            let result: Observation
            if stateText == State.missing.reportTitle {
                result = .init(state: .missing, revision: nil)
            } else {
                let prefix = "GitHub updated: "
                guard let state = State(rawValue: String(stateText)), state != .missing, lines.count == 4,
                    lines[3].hasPrefix(prefix), let revision = Self.revision(String(lines[3].dropFirst(prefix.count)))
                else { return nil }
                result = .init(state: state, revision: revision)
            }
            return report == self.report(for: result) ? result : nil
        }

        private static func validName(_ value: Substring) -> Bool {
            !value.isEmpty && value != "." && value != ".."
                && value.utf8.allSatisfy {
                    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                        || [45, 46, 95].contains($0)
                }
        }

        private static func revision(_ value: String) -> Date? {
            guard let date = try? Date(value, strategy: .iso8601), date.ISO8601Format() == value else { return nil }
            return date
        }
    }
}
