import Combine
import SwiftUI

struct MessagePinMutationFeedback: Equatable {
    let id = UUID()
    let error: String?
}

extension DockModel {
    var messagePinFeedbackChanges: AnyPublisher<Void, Never> {
        Self.changed($messagePinError).merge(with: Self.changed($messagePinMutationFeedback)).eraseToAnyPublisher()
    }
}

struct MessagePinFeedbackPresentation: ViewModifier {
    let model: DockModel
    @Binding var isPresented: Bool
    @State private var revision = 0

    func body(content: Content) -> some View {
        let _ = revision
        content
            .onReceive(model.messagePinFeedbackChanges) { revision &+= 1 }
            .onChange(of: model.messagePinError) { _, error in
                if error != nil && model.messagePinsSupported { isPresented = true }
            }
            .onChange(of: model.messagePinMutationFeedback?.id) { _, id in
                if id != nil { isPresented = true }
            }
    }
}
