import CoreTransferable
import Foundation
import Testing

@testable import Herm

@MainActor
struct TaskProjectOrderTests {
    @Test func dragTypeIsExportedAndOnlyTargetsRowsInTheSameRailAndProfile() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Sources/Herm/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        let types = try #require(plist?["UTExportedTypeDeclarations"] as? [[String: Any]])
        let entry = types.first { $0["UTTypeIdentifier"] as? String == TaskProjectDrag.typeIdentifier }
        #expect((entry?["UTTypeConformsTo"] as? [String])?.contains("public.data") == true)

        let session = UUID()
        let row = TaskProjectOrder.Row.project("project")
        let target = TaskProjectDrag(session: session, profile: "work", row: .noProject)
        #expect(target.accepts(.init(session: session, profile: "work", row: row)))
        #expect(!target.accepts(target))
        #expect(!target.accepts(.init(session: session, profile: "personal", row: row)))
        #expect(!target.accepts(.init(session: UUID(), profile: "work", row: row)))
    }

    @Test func gapOpensOnTheSideTheDraggedRowWillLand() {
        let first = TaskProjectOrder.Row.project("first")
        let middle = TaskProjectOrder.Row.project("middle")
        let last = TaskProjectOrder.Row.project("last")
        let rows = [first, middle, last]
        let session = UUID()
        let target = TaskProjectDrag(session: session, profile: nil, row: middle)

        #expect(target.gap(for: .init(session: session, profile: nil, row: first), in: rows) == .after)
        #expect(target.gap(for: .init(session: session, profile: nil, row: last), in: rows) == .before)
        #expect(target.gap(for: .init(session: session, profile: nil, row: .noProject), in: rows) == nil)
        #expect(target.gap(for: .init(session: UUID(), profile: nil, row: first), in: rows) == nil)
        #expect(target.gap(for: target, in: rows) == nil)
        #expect(target.gap(for: nil, in: rows) == nil)
    }

    @Test func nativeDragProviderLoadsItsProjectPayload() async throws {
        let drag = TaskProjectDrag(session: UUID(), profile: "work", row: .project("a"))
        let provider = drag.itemProvider()
        let loaded: TaskProjectDrag = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadTransferable(type: TaskProjectDrag.self) { result in
                continuation.resume(with: result)
            }
        }
        #expect(loaded.session == drag.session)
        #expect(loaded.profile == drag.profile)
        #expect(loaded.row == drag.row)
    }

    @Test func movesNoProjectBothDirectionsAndRestoresOrderForTheSameProfile() {
        withDefaults { defaults in
            let order = TaskProjectOrder(defaults: defaults)
            let first = TaskProjectOrder.Row.project("first")
            let second = TaskProjectOrder.Row.project("second")
            let rows: [TaskProjectOrder.Row] = [first, second, .noProject]
            #expect(order.ordered(rows, profile: "work") == rows)

            #expect(order.move(.noProject, to: first, in: rows, profile: "work"))
            #expect(order.ordered(rows, profile: "work") == [.noProject, first, second])
            #expect(order.move(.noProject, to: second, in: rows, profile: "work"))
            #expect(order.move(second, to: first, in: rows, profile: "work"))

            let restored = TaskProjectOrder(defaults: defaults)
            #expect(restored.ordered(rows, profile: "work") == [second, first, .noProject])
            #expect(restored.ordered(rows, profile: "personal") == rows)
            #expect(restored.ordered(rows, profile: nil) == rows)
        }
    }

    @Test func quietAndMainRowsKeepTheirLocalOrderAndIgnoreUnavailableTargets() {
        withDefaults { defaults in
            let order = TaskProjectOrder(defaults: defaults)
            let active = TaskProjectOrder.Row.project("active")
            let quiet = TaskProjectOrder.Row.project("quiet")
            let other = TaskProjectOrder.Row.project("other")
            let main: [TaskProjectOrder.Row] = [active, .noProject]
            let idle = [quiet, other]

            #expect(order.move(.noProject, to: active, in: main, profile: nil))
            #expect(order.move(other, to: quiet, in: idle, profile: nil))
            #expect(!order.move(quiet, to: active, in: main, profile: nil))
            #expect(!order.move(other, to: other, in: idle, profile: nil))
            #expect(order.ordered(main, profile: nil) == [.noProject, active])
            #expect(order.ordered(idle, profile: nil) == [other, quiet])
            #expect(order.ordered([quiet], profile: nil) == [quiet])
            #expect(order.ordered(idle + [.project("new")], profile: nil) == [other, quiet, .project("new")])
        }
    }

    private func withDefaults(_ test: (UserDefaults) -> Void) {
        let suite = "TaskProjectOrderTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        test(defaults)
    }
}
