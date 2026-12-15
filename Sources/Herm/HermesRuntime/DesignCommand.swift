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

    static func prompt(_ text: String, file: DesignFile, selection: Bool) -> String {
        guard
            selection
                || text.range(
                    of: #"(?i)\b(design|artboards?|brand identity|moodboard|poster|slide deck)\b"#,
                    options: .regularExpression) != nil
                || FileManager.default.fileExists(atPath: file.url.path),
            let executable = Bundle.main.executableURL?.path,
            let command = try? HermesCLICommand([executable, "--design", file.key]).rendered()
        else { return text }
        return text + "\n\n<herm-design>\n" + """
            For visual artwork in this chat's Herm Design canvas only, use the local terminal. For ordinary code, questions and unrelated tasks ignore this note.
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
