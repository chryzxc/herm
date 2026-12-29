import SwiftUI

struct LocalOutboxHeading: View {
    let count: Int
    let paused: Bool
    let held: Bool
    let accepted: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Local queue (\(count))" + (paused ? " · Paused" : held ? " · Send required" : ""))
            if accepted { Text("Accepted by Hermes · outside this queue") }
        }
        .accessibilityElement(children: .combine)
    }
}
