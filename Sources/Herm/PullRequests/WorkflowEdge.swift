import Foundation

/// Literal GitHub Actions job edges only. Never infer prerequisites from elapsed time or run order.
struct WorkflowEdge: Hashable, Sendable {
    let source: String
    let job: String
    let needs: String

    static func parse(_ text: String, source: String) -> [Self] {
        var jobs = false
        var job: String?
        var sequence = false
        var edges: [Self] = []
        for raw in text.split(separator: "\n") {
            let line = raw.prefix(while: { $0 != "#" })
            let indent = line.prefix(while: { $0 == " " }).count
            let key = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty { continue }
            if indent == 0 {
                jobs = key == "jobs:"
                job = nil
                continue
            }
            guard jobs else { continue }
            if indent == 2 {
                job = key.hasSuffix(":") ? String(key.dropLast()) : nil
                sequence = false
                continue
            }
            guard let job, valid(job) else { continue }
            if indent == 4 { sequence = key == "needs:" }
            let value: String
            if indent == 4, key.hasPrefix("needs:") {
                value = String(key.dropFirst(6))
            } else if indent == 6, sequence, key.hasPrefix("- ") {
                value = String(key.dropFirst(2))
            } else {
                continue
            }
            for token in value.split(separator: ",") {
                let need = token.trimmingCharacters(in: CharacterSet(charactersIn: " []\"'"))
                if valid(need) { edges.append(Self(source: source, job: job, needs: need)) }
            }
        }
        return edges
    }

    private static func valid(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }
}
