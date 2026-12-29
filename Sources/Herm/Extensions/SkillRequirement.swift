import Foundation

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
    let field: String
    var id: Self { self }

    static func parse(_ preview: String) -> [Self] {
        let lines = preview.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return [] }
        let fields: [String: Kind] = [
            "required_skills": .skill, "required_toolsets": .toolset, "required_tools": .tool,
            "skills": .skill, "toolsets": .toolset, "tools": .tool, "bins": .binary,
        ]
        var requiresIndent: Int?
        var list: (kind: Kind, indent: Int, field: String)?
        var result: [Self] = []
        var seen: [Kind: Set<String>] = [:]
        for raw in lines[1..<end] {
            let indent = raw.prefix(while: { $0 == " " }).count
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if let depth = requiresIndent, indent <= depth { requiresIndent = nil }
            if line.hasPrefix("- "), let list, indent >= list.indent {
                append(String(line.dropFirst(2)), kind: list.kind, field: list.field)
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
            let source = requiresIndent == nil ? key : "requires.\(key)"
            if value.isEmpty {
                list = (kind, indent, source)
            } else if value.hasPrefix("["), value.hasSuffix("]") {
                for part in value.dropFirst().dropLast().split(separator: ",") {
                    append(String(part), kind: kind, field: source)
                }
            }
        }
        return result

        func append(_ raw: String, kind: Kind, field: String) {
            let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            guard !name.isEmpty, name.count <= 100, !name.hasPrefix("-"), !name.contains(".."),
                !name.hasPrefix("/"), name.allSatisfy({ $0.isLetter || $0.isNumber || "-_./".contains($0) })
            else { return }
            if seen[kind, default: []].insert(name).inserted {
                result.append(Self(kind: kind, name: name, field: field))
            }
        }
    }
}

struct SkillInventory {
    enum Status: String {
        case enabled = "Enabled"
        case disabled = "Disabled"
        case setup = "Needs setup"
        case missing = "Not installed"
        case unlisted = "Not listed"
        case unknown = "Not checked"
        case unavailable = "Inventory unavailable"
        case checking = "Checking…"
    }

    let skills: [WorkflowIntegrationItem]?
    let toolsets: [WorkflowToolset]?
    var checkingTools = false

    func providers(_ item: SkillRequirement) -> [WorkflowToolset] {
        switch item.kind {
        case .tool: toolsets?.filter { $0.tools.contains(item.name) } ?? []
        case .toolset: toolsets?.filter { $0.id == item.name } ?? []
        default: []
        }
    }

    func status(_ item: SkillRequirement) -> Status {
        switch item.kind {
        case .skill:
            guard let skills else { return .unavailable }
            guard let skill = skills.first(where: { $0.id == item.name }) else { return .missing }
            return skill.enabled ? .enabled : .disabled
        case .tool, .toolset:
            guard toolsets != nil else { return checkingTools ? .checking : .unavailable }
            let matches = providers(item)
            guard !matches.isEmpty else { return .unlisted }
            if matches.contains(where: { $0.enabled && $0.configured }) { return .enabled }
            return matches.contains(where: \.enabled) ? .setup : .disabled
        case .binary: return .unknown
        }
    }
}

/// Keep only the open branch. Returning restores the parent preview without another inspection.
struct SkillTrace {
    struct Step {
        let item: SkillRequirement
        var preview: String?
        var failed = false
    }

    var steps: [Step] = []
    var selection: SkillRequirement?

    func contains(_ name: String, root: String) -> Bool {
        name == root || steps.contains { $0.item.name == name }
    }

    mutating func follow(_ item: SkillRequirement, root: String) {
        guard item.kind == .skill, !contains(item.name, root: root) else { return }
        steps.append(Step(item: item))
        selection = nil
    }

    mutating func back() {
        selection = steps.popLast()?.item
    }
}
