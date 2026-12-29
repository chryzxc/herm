import Foundation

enum RevisionDisposition: String, Codable, CaseIterable, Sendable {
    case open, resolved, outdated
}

/// A bounded window in the same side of the patch. Row numbers alone are not evidence.
struct RevisionAnchor: Codable, Sendable {
    let before: String?
    let after: String?
    let old: Bool

    init(selection: DiffSelection, lines: [DiffLine]) {
        let left = selection.anchor.side == "old"
        old = left
        let side = lines.filter { left ? $0.oldLine != nil : $0.newLine != nil }
        let ids = Set(selection.lines.map(\.index))
        let first = side.firstIndex { ids.contains($0.index) }
        let last = side.lastIndex { ids.contains($0.index) }
        before = first.flatMap { $0 > 0 ? side[$0 - 1].text : nil }
        after = last.flatMap { $0 + 1 < side.count ? side[$0 + 1].text : nil }
    }

    func unique(_ selection: DiffSelection, in lines: [DiffLine]) -> [DiffLine]? {
        let side = lines.filter { old ? $0.oldLine != nil : $0.newLine != nil }
        let target = selection.lines.map(\.text)
        guard !target.isEmpty, target.count <= side.count else { return nil }
        var match: [DiffLine]?
        for start in 0...(side.count - target.count) where side[start].text == target[0] {
            let end = start + target.count
            if let before, start == 0 || side[start - 1].text != before { continue }
            if let after, end == side.count || side[end].text != after { continue }
            guard side[start..<end].map(\.text) == target else { continue }
            guard match == nil else { return nil }
            match = Array(side[start..<end])
        }
        return match
    }
}
