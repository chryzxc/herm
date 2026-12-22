import Foundation

/// The app executable handles Design requests before any SwiftUI scene or gateway starts.
enum DesignCommand {
    static let published = Notification.Name("io.github.chryzxc.Herm.designPublished")

    static func run(_ arguments: [String]) -> Int32 {
        guard arguments.count == 4, let file = DesignFile(key: arguments[2]) else { return 2 }
        do {
            switch arguments[3] {
            case "open":
                print(openReceipt(key: file.key))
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

    enum Receipt { case opened, saved }

    static func receipt(_ result: String, key: String) -> Receipt? {
        guard result.utf8.count < 8192 else { return nil }
        var output = result
        if let receipt = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] {
            guard (receipt["exit_code"] as? Int ?? 0) == 0, let value = receipt["output"] as? String else {
                return nil
            }
            output = value
        }
        if output.hasPrefix("herm-design-opened "),
            output.trimmingCharacters(in: .whitespacesAndNewlines) == openReceipt(key: key)
        {
            return .opened
        }
        let parts = output.split(whereSeparator: \.isWhitespace)
        guard parts.count == 3, parts[0] == "herm-design-saved", parts[1] == key, (Int(parts[2]) ?? 0) > 0
        else { return nil }
        return .saved
    }

    static func prompt(_ text: String, file: DesignFile) -> String {
        guard let executable = Bundle.main.executableURL?.path,
            let command = try? HermesCLICommand([executable, "--design", file.key]).rendered()
        else { return text }
        return text + "\n\n<herm-design>\n" + """
            Use Herm Canvas only when the user asks for a visual design: a poster, mockup, layout, artwork, or a follow-up revising an earlier canvas design. Respect the user's requested medium. For anything else, including code, UI implementation, questions, discussion or critique, ignore this block and do not run the command.
            For a visual design, run this alone in the local terminal for instructions: \(command) open
            </herm-design>
            """
    }

    static func openReceipt(key: String) -> String {
        """
        herm-design-opened \(key)
        Use the same command prefix, replacing open with read to inspect the current canvas, then apply to edit it.
        When creating new artwork, build visibly in stages. Publish the first artboard right away, then add backgrounds, shapes,
        headlines and details in separate small saves as you work. Finish one board before starting the next.
        Do not wait until the entire design is complete. Pass each small batch separately to the same command with apply via stdin. Example JSON follows.
        {"revision":0,"changes":[{"id":"cover","kind":"board","text":"Cover","width":1200,"height":800}]}
        Replace the example with actual JSON using the last revision. Run each apply by itself. The last number printed is the new revision. On conflict read again and preserve user edits.
        Use unique short alphanumeric, hyphen or underscore ids. Board x/y are canvas positions. Layers need board id in board and relative x/y. Kinds rect and ellipse need width/height, rect supports radius. Text kind text needs text, optional font (serif, sans-serif, monospace), size and bold. Fill is #RRGGBB. Later layers render above earlier ones. To edit, send id and changed fields. Remove with id and remove:true.
        """
    }
}
