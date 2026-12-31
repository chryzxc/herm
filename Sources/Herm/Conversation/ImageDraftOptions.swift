import SwiftUI

struct ImageDraftOptions: View {
    var extract: (() -> Void)? = nil
    let insert: ((String) -> Void)?

    var body: some View {
        DockMenu {
            if let extract {
                Button("Insert text from image", icon: .textT, action: extract)
            }
            if let insert {
                DockMenuSection("Draft a prompt") {
                    ForEach(ImageDraftAction.allCases, id: \.self) { action in
                        Button(action.rawValue) { insert(action.prompt) }
                            .accessibilityHint("Insert an editable draft without sending the image")
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("Actions").dockFont(.metadata, weight: .medium)
                DockIcon(.caretDown, size: 10).accessibilityHidden(true)
            }
            .foregroundStyle(Color.dockSecondaryText)
            .dockHoverInset()
        }
        .accessibilityLabel("Image actions").help("Image actions")
    }
}
