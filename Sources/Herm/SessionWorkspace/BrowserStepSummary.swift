import SwiftUI

struct BrowserStepSummary: View {
    let number: Int
    let note: String
    let viewport: String?
    let image: CGImage?
    let detached: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .frame(width: 92, height: 68).accessibilityLabel("Screenshot for step \(number)")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(detached ? "Step \(number) · Detached note" : "Step \(number)").fontWeight(.semibold)
                Text(verbatim: note).fixedSize(horizontal: false, vertical: true)
                if let viewport {
                    Text(verbatim: "Emulated · " + viewport).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }.font(.system(size: 12))
    }
}
