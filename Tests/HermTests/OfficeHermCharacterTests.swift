import AppKit
import RealityKit
import Testing

@testable import Herm

struct OfficeHermCharacterTests {
    /// Every agent is a robot; a Herm-face bot only tints its accent parts.
    @MainActor @Test func avatarChangesKeepPlacementSelectionAndWorldEntity() throws {
        let suite = "OfficeHermCharacterTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let view = OfficePreviewARView(frame: .zero)
        let coordinator = OfficePreviewSceneView.Coordinator(
            placementStore: OfficePlacementStore(defaults: defaults), onSelectAgent: { _ in })
        defer { coordinator.stop() }
        let agent = OfficePreviewAgentPresentation(id: "zephyr", name: "Zephyr", tasks: [])
        coordinator.install(in: view, agents: [agent], reduceMotion: true)
        coordinator.select(agent.id)
        let anchor = try #require(view.scene.anchors.first)
        let root = try #require(anchor.findEntity(named: "office-agent-zephyr"))
        let originalTransform = root.transform
        #expect(root.findEntity(named: "robot-head-shell") != nil)
        let hermAccent = try #require(accentColor(root))

        coordinator.avatarImages = [agent.id: try #require(BotFaceMark.png(id: agent.id))]
        coordinator.update(agents: [agent], reduceMotion: true)
        #expect(accentColor(root) == hermAccent)

        // Another profile's artwork is a custom image for this bot.
        coordinator.avatarImages = [agent.id: try #require(BotFaceMark.png(id: "pilot"))]
        coordinator.update(agents: [agent], reduceMotion: true)
        #expect(anchor.findEntity(named: root.name) === root)
        #expect(root.transform == originalTransform)
        #expect(root.findEntity(named: "robot-head-shell") != nil)
        #expect(accentColor(root) != hermAccent)
        #expect(root.findEntity(named: "selection-ring")?.isEnabled == true)

        coordinator.avatarImages = [:]
        coordinator.update(agents: [agent], reduceMotion: true)
        #expect(accentColor(root) == hermAccent)
        #expect(root.transform == originalTransform)
        #expect(root.findEntity(named: "selection-ring")?.isEnabled == true)
        let shell = root.findEntity(named: "robot-head-shell")
        coordinator.apply(palette: OfficeScenePalette(theme: .mono, isDark: false))
        coordinator.update(agents: [agent], reduceMotion: true)
        #expect(root.findEntity(named: "robot-head-shell") !== shell)
        #expect(root.transform == originalTransform)
    }

    @MainActor private func accentColor(_ root: Entity) -> NSColor? {
        let band = root.findEntity(named: "headphone-band")
        let part = band as? ModelEntity ?? band?.children.compactMap { $0 as? ModelEntity }.first
        return (part?.model?.materials.first as? PhysicallyBasedMaterial)?.emissiveColor.color
    }

}
