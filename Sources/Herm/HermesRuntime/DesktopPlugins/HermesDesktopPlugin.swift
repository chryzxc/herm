import Foundation

/// One Hermes Desktop plugin found on disk, with whether Herm's plugin host can render its contributions.
struct HermesDesktopPlugin: Identifiable, Equatable, Sendable {
    /// The plugin's folder name under `desktop-plugins/`; Desktop uses the same slug as its id.
    let id: String
    let name: String
    let description: String?
    /// The codicon name its Desktop sidebar entry declares (`SIDEBAR_NAV_AREA` `data.codicon`), if any.
    var codicon: String? = nil
    /// The plugin's `plugin.js`.
    let entryURL: URL
    let compatibility: DesktopPluginCompatibility
    var contributesPage = false
    var contributesPane = false

    var canOpenPage: Bool { compatibility == .runsInHerm && contributesPage }
    var canOpenPane: Bool { compatibility == .runsInHerm && contributesPane }
}

/// What Herm can do with a Desktop plugin, decided from its `@hermes/plugin-sdk` imports before
/// anything runs: an ES import of a name the host does not export fails the whole module at link time.
enum DesktopPluginCompatibility: Equatable, Sendable {
    /// Every SDK name it imports is supported and it contributes a page or pane.
    case runsInHerm
    /// It contributes a page or pane but imports SDK names Herm does not provide (sorted).
    case needs([String])
    /// It contributes neither a page nor a pane.
    case desktopOnly
    /// Its source could not be read, or imports the SDK as a namespace Herm cannot check name by name.
    case unknown
    /// It contributes a page or pane, but this build of Herm ships without the plugin host to run it.
    case hostMissing

    static let sdkModule = "@hermes/plugin-sdk"

    /// Names used from `@hermes/plugin-sdk`, original names (`a as b` yields `a`). A namespace import
    /// (`import * as sdk`) contributes its `sdk.Name` reads; `nil` when that namespace is used any other way
    /// except as a helper argument on an explicit page or pane. Dynamic indexing stays unchecked.
    static func sdkImports(in source: String) -> Set<String>? {
        let module = #"['"]@hermes/plugin-sdk['"]"#
        let text = source as NSString
        let whole = NSRange(location: 0, length: text.length)
        var names = Set<String>()
        var passesNamespace = false
        let namespace = try? NSRegularExpression(pattern: #"import\s*\*\s*as\s+([\w$]+)\s*from\s*"# + module)
        for match in namespace?.matches(in: source, range: whole) ?? [] {
            let alias = NSRegularExpression.escapedPattern(for: text.substring(with: match.range(at: 1)))
            guard
                let uses = try? NSRegularExpression(
                    pattern: #"(?<![\w$./'"`-])"# + alias + #"(?![\w$])(\s*\.\s*([\w$]+))?"#)
            else { return nil }
            for use in uses.matches(in: source, range: whole)
            where NSIntersectionRange(use.range, match.range).length == 0 {
                if use.range(at: 2).location == NSNotFound {
                    // Helpers can feature-test optional SDK exports. Keep checking all static imports.
                    guard let range = Range(use.range, in: source) else { return nil }
                    let before = source[..<range.lowerBound].last { !$0.isWhitespace }
                    let after = source[range.upperBound...].first { !$0.isWhitespace }
                    guard before == "(" || before == ",", after == ")" || after == "," else { return nil }
                    passesNamespace = true
                    continue
                }
                names.insert(text.substring(with: use.range(at: 2)))
            }
        }
        // `import { a }` and `import Default, { a }`; the default binding names no SDK export.
        guard
            let pattern = try? NSRegularExpression(
                pattern: #"import\s*(?:[\w$]+\s*,\s*)?\{([^}]*)\}\s*from\s*"# + module)
        else {
            return nil
        }
        for match in pattern.matches(in: source, range: whole) {
            for specifier in text.substring(with: match.range(at: 1)).split(separator: ",") {
                let words = specifier.split(whereSeparator: \.isWhitespace).filter { $0 != "type" }
                if let name = words.first { names.insert(String(name)) }
            }
        }
        if passesNamespace && !contributesPage(source: source, imports: names)
            && !contributesPane(source: source, imports: names)
        {
            return nil
        }
        return names
    }

    // Bundled plugins may inline the SDK area strings. The host verifies registration at load time.
    static func contributesPage(source: String, imports: Set<String>?) -> Bool {
        imports?.contains("ROUTES_AREA") == true || declaresArea("routes", in: source)
    }

    static func contributesPane(source: String, imports: Set<String>?) -> Bool {
        imports?.contains("PANES_AREA") == true || declaresArea("panes", in: source)
    }

    private static func declaresArea(_ area: String, in source: String) -> Bool {
        let pattern = #"[{,]\s*['"]?area['"]?\s*:\s*['"]\#(area)['"]"#
        return source.range(of: pattern, options: .regularExpression) != nil
    }

    static func classify(
        imports: Set<String>?, supported: Set<String>?, contributesPage: Bool = false,
        contributesPane: Bool = false
    ) -> DesktopPluginCompatibility {
        guard let imports else { return .unknown }
        guard contributesPage || imports.contains("ROUTES_AREA") || contributesPane || imports.contains("PANES_AREA")
        else {
            return .desktopOnly
        }
        guard let supported else { return .hostMissing }
        let missing = imports.subtracting(supported).sorted()
        return missing.isEmpty ? .runsInHerm : .needs(missing)
    }
}
