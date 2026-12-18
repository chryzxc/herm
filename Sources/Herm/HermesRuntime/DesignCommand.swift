import Foundation

/// The app executable handles Design requests before any SwiftUI scene or gateway starts.
enum DesignCommand {
    static let published = Notification.Name("io.github.chryzxc.Herm.designPublished")

    static func run(_ arguments: [String]) -> Int32 {
        guard arguments.count == 4, let file = DesignFile(key: arguments[2]) else { return 2 }
        do {
            switch arguments[3] {
            case "read":
                let scene = try file.read()
                print(String(decoding: try JSONEncoder().encode(scene), as: UTF8.self))
            case "apply":
                let input = FileHandle.standardInput.readData(ofLength: 500_001)
                let scene = try file.publish(input)
                DistributedNotificationCenter.default().postNotificationName(
                    published, object: file.key, userInfo: nil, deliverImmediately: true)
                print("herm-design-saved \(file.key) \(scene.revision)")
            default: return 2
            }
            return 0
        } catch {
            print(
                (error as? DesignFailure)?.rawValue ?? "Cannot read or apply this design. Check the document and JSON.")
            return 1
        }
    }

    static func committed(_ result: String, key: String) -> Bool {
        guard result.utf8.count < 8192 else { return false }
        var output = result
        if let receipt = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] {
            guard (receipt["exit_code"] as? Int ?? 0) == 0, let value = receipt["output"] as? String else {
                return false
            }
            output = value
        }
        let parts = output.split(whereSeparator: \.isWhitespace)
        return parts.count == 3 && parts[0] == "herm-design-saved" && parts[1] == key && (Int(parts[2]) ?? 0) > 0
    }

    /// Classify the user's words only. Attached files and rendering instructions
    /// can mention a design even when the user is asking about something else.
    static func requestsCanvas(_ prompt: String) -> Bool {
        func matches(_ pattern: String) -> Bool {
            prompt.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        guard !matches(#"^\s*(?:how|why|where|what|explain|review|critique|analyze|find|debug|fix)\b"#),
            !matches(
                #"\b(?:html|jsx|tsx|swiftui|implement|refactor|code|architecture|database|schema|api|protocol|algorithm|backend|system design|design patterns?)\b"#
            ),
            !matches(
                #"\b(?:don't|do not|skip|avoid|no|without)\s+(?:use |using |a |the )*(?:canvas|design|redesign|mockup)\b"#
            )
        else { return false }
        let visual =
            #"\b(?:ui|ux|interface|screens?|pages?|layouts?|dashboard|sidebar|app|website|landing page|toolbar|artboards?|posters?|logos?|brand identity|moodboards?|slide deck|wireframes?|mock[ -]?ups?|canvas)\b"#
        let create = #"\b(?:draft|sketch|design|redesign|make|create|draw|mock up|propose|generate)\b"#
        return (matches(create) && matches(visual))
            || matches(#"\b(?:build|show|explore)\b.*\b(?:draft|mock[ -]?up|artboard|wireframe|canvas)\b"#)
            || matches(
                #"^\s*(?:please |can you |could you )?redesign\b|\b(?:want|need|let['’]?s)(?:\s+\w+){0,4}\s+redesign\b"#
            )
    }

    static func prompt(_ text: String, file: DesignFile, selection: Bool, canvas: Bool = false) -> String {
        guard
            selection || canvas
                || text.range(
                    of: #"(?i)\b(design|artboards?|brand identity|moodboard|poster|slide deck)\b"#,
                    options: .regularExpression) != nil
                || FileManager.default.fileExists(atPath: file.url.path),
            let executable = Bundle.main.executableURL?.path,
            let command = try? HermesCLICommand([executable, "--design", file.key]).rendered()
        else { return text }
        let direction =
            canvas
            ? "The user wants an editable visual draft. Use this chat's Herm Design canvas now. Create the actual UI as editable layers. Do not substitute HTML, a screenshot, an external browser or a text description."
            : "For visual artwork in this chat's Herm Design canvas only, use the local terminal. For ordinary code, questions and unrelated tasks ignore this note."
        return text + "\n\n<herm-design>\n" + """
            \(direction)
            Read first: \(command) read
            Build visibly in stages. Publish the first artboard right away, then add backgrounds, shapes,
            headlines and details in separate small saves as you work. Finish one board before starting the next.
            Do not wait until the entire design is complete. Publish each small batch separately: \(command) apply <<'HERM_JSON'
            {"revision":0,"changes":[{"id":"cover","kind":"board","text":"Cover","width":1200,"height":800}]}
            HERM_JSON
            Replace the example with actual JSON using the last revision. Run each apply by itself. The last number printed is the new revision. On conflict read again and preserve user edits.
            Use unique short alphanumeric, hyphen or underscore ids. Board x/y are canvas positions. Layers need board id in board and relative x/y. Kinds rect and ellipse need width/height, rect supports radius. Text kind text needs text, optional font (serif, sans-serif, monospace), size and bold. Fill is #RRGGBB. Later layers render above earlier ones. To edit, send id and changed fields. Remove with id and remove:true.
            </herm-design>
            """
    }
}
