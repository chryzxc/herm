import Testing

@testable import Herm

struct DockRailDestinationTests {
    private typealias Item = DockRailItem

    @Test func tasksStartsPinnedAndCanBeUnpinned() {
        let defaults = DockRailDestination.defaultPins
        #expect(
            Item.ordered(defaults) == [.builtIn(.bots), .builtIn(.automations), .builtIn(.calendar), .builtIn(.tasks)])
        let unpinned = Item.toggling(.builtIn(.tasks), in: defaults)
        #expect(Item.ordered(unpinned) == [.builtIn(.bots), .builtIn(.automations), .builtIn(.calendar)])
    }

    @Test func pinningAndUnpinningRoundTripsWithoutLosingOtherChoices() {
        let original = DockRailDestination.defaultPins
        let pinned = Item.toggling(.builtIn(.github), in: original)
        #expect(Item.ordered(pinned) == Item.ordered(original) + [.builtIn(.github)])
        #expect(Item.toggling(.builtIn(.github), in: pinned) == original)
        #expect(Item.toggling(.builtIn(.artifacts), in: "") == "artifacts")
        #expect(Item.toggling(.builtIn(.artifacts), in: "artifacts") == "")
    }

    @Test func stalePreferencesAreIgnoredAndDuplicatesNormalized() {
        #expect(Item.pins("unknown,artifacts,artifacts,plugin:") == [.builtIn(.artifacts)])
        #expect(Item.toggling(.builtIn(.usage), in: "unknown,artifacts,artifacts") == "artifacts,usage")
    }

    @Test func botsPinsPreservePreferencesAndOrder() {
        let bots = Item.builtIn(.bots)
        #expect(Item(rawValue: "bots") == bots)
        #expect(Item.ordered("unknown,bots,github,bots") == [bots, .builtIn(.github)])
        #expect(Item.ordered(DockRailDestination.defaultPins).first == bots)
        let unpinned = Item.toggling(bots, in: DockRailDestination.defaultPins)
        #expect(unpinned == "automations,calendar,tasks")
        let pinned = Item.toggling(bots, in: unpinned)
        #expect(pinned == "automations,calendar,tasks,bots")
        #expect(Item.raw(Item.moving(bots, to: 0, in: Item.ordered(pinned))) == "bots,automations,calendar,tasks")
        #expect(Item.toggling(bots, in: pinned) == unpinned)
        #expect(DockRailDestination.bots.tab == nil)
    }

    @Test func userOrderIsPreservedAndMovesClamp() {
        let items = Item.ordered("artifacts,github,automations")
        #expect(items == [.builtIn(.artifacts), .builtIn(.github), .builtIn(.automations)])
        #expect(
            Item.moving(.builtIn(.artifacts), to: 2, in: items)
                == [.builtIn(.github), .builtIn(.automations), .builtIn(.artifacts)])
        #expect(
            Item.moving(.builtIn(.artifacts), to: 9, in: items)
                == [.builtIn(.github), .builtIn(.automations), .builtIn(.artifacts)])
        #expect(Item.toggling(.builtIn(.usage), in: "artifacts,github") == "artifacts,github,usage")
    }

    @Test func pluginPinsRoundTripBesideBuiltIns() {
        let raw = Item.toggling(.plugin("whiteboard"), in: "calendar")
        #expect(raw == "calendar,plugin:whiteboard")
        #expect(Item.ordered(raw) == [.builtIn(.calendar), .plugin("whiteboard")])
        #expect(Item.toggling(.plugin("whiteboard"), in: raw) == "calendar")
    }

    @Test func reorderingTheVisibleRailKeepsHiddenPluginPins() {
        let raw = "calendar,plugin:gone,github"
        let saved = Item.raw(visible: [.builtIn(.github), .builtIn(.calendar)], keepingHiddenFrom: raw)
        #expect(saved == "github,calendar,plugin:gone")
    }
}
