import SwiftUI

struct ImageDraftOptions: View {
    let insert: (String) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { buttons }
            VStack(alignment: .leading, spacing: 6) { buttons }
        }
    }

    private var buttons: some View {
        ForEach(ImageDraftAction.allCases, id: \.self) { action in
            Button(action.rawValue) { insert(action.prompt) }
                .accessibilityHint("Insert an editable draft without sending the image")
        }
    }
}
