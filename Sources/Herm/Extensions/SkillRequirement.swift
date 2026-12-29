import SwiftUI

/// Only explicit dependency lists in a complete front matter block are machine-readable.
struct SkillRequirement: Hashable, Identifiable {
    enum Kind: String {
        case skill = "Skill"
        case toolset = "Toolset"
        case tool = "Tool"
        case binary = "Command"
    }
    let kind: Kind
    let name: String
    var id: Self { self }

    static func parse(_ preview: String) -> [Self] {
        let lines = preview.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return [] }
        let fields: [String: Kind] = [
            "required_skills": .skill, "required_toolsets": .toolset, "required_tools": .tool,
            "skills": .skill, "toolsets": .toolset, "tools": .tool, "bins": .binary,
        ]
        var requiresIndent: Int?
        var list: (kind: Kind, indent: Int)?
        var result: [Self] = []
        var seen = Set<Self>()
        for raw in lines[1..<end] {
            let indent = raw.prefix(while: { $0 == " " }).count
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if let depth = requiresIndent, indent <= depth { requiresIndent = nil }
            if line.hasPrefix("- "), let list, indent >= list.indent {
                append(String(line.dropFirst(2)), kind: list.kind)
                continue
            }
            list = nil
            let field = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard field.count == 2 else { continue }
            let key = String(field[0])
            let value = field[1].trimmingCharacters(in: .whitespaces)
            if key == "requires", value.isEmpty {
                requiresIndent = indent
                continue
            }
            guard let kind = fields[key], requiresIndent != nil || (indent == 0 && key.hasPrefix("required_")) else {
                continue
            }
            if value.isEmpty {
                list = (kind, indent)
            } else if value.hasPrefix("["), value.hasSuffix("]") {
                for part in value.dropFirst().dropLast().split(separator: ",") { append(String(part), kind: kind) }
            }
        }
        return result

        func append(_ raw: String, kind: Kind) {
            let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            guard !name.isEmpty, name.count <= 100, !name.hasPrefix("-"), !name.contains(".."),
                !name.hasPrefix("/"), name.allSatisfy({ $0.isLetter || $0.isNumber || "-_./".contains($0) })
            else { return }
            let item = Self(kind: kind, name: name)
            if seen.insert(item).inserted { result.append(item) }
        }
    }
}

struct SkillBranch: View {
    let requirement: SkillRequirement
    let status: String
    var inspect: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "arrow.turn.down.right").accessibilityHidden(true)
            VStack(alignment: .leading) {
                if let inspect { Button(requirement.name, action: inspect) } else { Text(requirement.name) }
                Text("\(requirement.kind.rawValue) · \(status)").foregroundStyle(Color.dockSecondaryText)
            }
        }
    }
}
