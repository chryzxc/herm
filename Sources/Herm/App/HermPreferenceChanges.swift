import Combine
import Foundation

enum HermPreferenceChanges {
    /// Only changes to the inputs of a projection should reset its debounce timer.
    /// Capture the initial value per subscription so the first unrelated write is also ignored.
    static func publisher<Value: Equatable>(
        defaults: UserDefaults = .standard, center: NotificationCenter = .default,
        read: @escaping @Sendable (UserDefaults) -> Value
    ) -> AnyPublisher<Void, Never> {
        Deferred {
            center.publisher(for: UserDefaults.didChangeNotification, object: defaults)
                .map { _ in read(defaults) }
                .prepend(read(defaults))
                .removeDuplicates()
                .dropFirst()
                .map { _ in () }
        }.eraseToAnyPublisher()
    }
}
