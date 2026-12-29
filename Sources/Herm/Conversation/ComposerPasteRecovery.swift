import SwiftUI

struct ComposerPasteRecovery {
    let id: String
    let text: String
    let draft: String
    let caret: Int

    private var position: String.Index? {
        guard text.utf8.count <= 128 * 1024, caret >= 0, caret <= draft.utf16.count else { return nil }
        let offset = draft.utf16.index(draft.utf16.startIndex, offsetBy: caret)
        return String.Index(offset, within: draft)
    }

    var canRestore: Bool { position != nil }

    var insertion: (text: String, caret: Int)? {
        guard let position else { return nil }
        var restored = draft
        restored.insert(contentsOf: text, at: position)
        return (restored, caret + text.utf16.count)
    }
}

struct ConvertedPastePreview: View {
    let paste: ComposerPasteRecovery
    let unchanged: Bool
    let restore: () -> Void

    var body: some View {
        HStack {
            Text(verbatim: String(paste.text.prefix(200))).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if unchanged && paste.canRestore {
                Button("Keep editable", action: restore).fixedSize()
            }
        }
    }
}
