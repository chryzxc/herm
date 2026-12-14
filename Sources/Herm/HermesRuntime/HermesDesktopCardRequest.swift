import Foundation

struct HermesDesktopCardRequest: Equatable {
    static let methods: Set<String> = ["setup_beat", "theme.pick"]

    enum Kind: Equatable {
        case name
        case build([Option])
        case tour([Option])
        case unavailable(title: String, detail: String)
    }

    struct Option: Equatable, Identifiable {
        let id: String
        let label: String
    }

    enum Answer {
        case skip
        case name(String)
        case choice(String)
    }

    let id: String
    let kind: Kind
    let question: String?
    private let isSetup: Bool

    static func parse(_ payload: [String: Any]) -> Self? {
        guard let id = payload["request_id"] as? String, !id.isEmpty,
            let method = payload["method"] as? String
        else { return nil }
        let kind: Kind
        switch method {
        case "setup_beat":
            switch payload["beat"] as? String {
            case "name": kind = .name
            case "build": kind = .build(options(in: payload))
            case "tour": kind = .tour(options(in: payload).filter { $0.id == "skip" })
            case "theme": kind = appearanceUnavailable("Choose an accent")
            case "layout": kind = appearanceUnavailable("Choose a layout")
            case "connectors":
                kind = .unavailable(
                    title: "Connect apps", detail: "Open Integrations → Connectors to manage connected apps.")
            case "plugins":
                kind = .unavailable(
                    title: "Set up plugins", detail: "Open Integrations → Plugins to browse and install plugins.")
            default: return nil
            }
        case "theme.pick":
            switch payload["picker"] as? String {
            case "accent": kind = appearanceUnavailable("Choose an accent")
            case "layout": kind = appearanceUnavailable("Choose a layout")
            default: return nil
            }
        default: return nil
        }
        return Self(id: id, kind: kind, question: payload["question"] as? String, isSetup: method == "setup_beat")
    }

    func result(for answer: Answer) -> [String: Any]? {
        switch (kind, answer) {
        case (_, .skip):
            return isSetup ? [:] : ["cancelled": true]
        case (.name, .name(let value)):
            let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : ["answer": ["name": name]]
        case (.build(let options), .choice(let id)):
            return options.contains { $0.id == id } ? ["answer": ["build": id]] : nil
        case (.tour(let options), .choice(let id)):
            return options.contains { $0.id == id } ? ["answer": ["tour": id]] : nil
        default:
            return nil
        }
    }

    private static func appearanceUnavailable(_ title: String) -> Kind {
        .unavailable(
            title: title, detail: "This picker uses Hermes Desktop presets. Customize Herm in Settings → Appearance.")
    }

    private static func options(in payload: [String: Any]) -> [Option] {
        let card = payload["card"] as? [String: Any]
        var seen = Set<String>()
        return (card?["options"] as? [[String: Any]] ?? []).compactMap { option in
            guard let id = option["id"] as? String, !id.isEmpty,
                let label = option["label"] as? String, !label.isEmpty, seen.insert(id).inserted
            else { return nil }
            return Option(id: id, label: label)
        }
    }
}
