import Foundation
import Testing

@testable import Herm

struct HermKanbanLinkInventoryTests {
    @Test func validatesBoardInventory() throws {
        #expect(try HermesKanbanLinkInventory.boardSlugs(["boards": []], includeArchived: false).isEmpty)
        #expect(throws: HermesKanbanLinkInventory.Invalid.self) {
            try HermesKanbanLinkInventory.boardSlugs([:], includeArchived: false)
        }
        #expect(throws: HermesKanbanLinkInventory.Invalid.self) {
            try HermesKanbanLinkInventory.boardSlugs(
                ["boards": [["slug": "a"], ["slug": "a"]]], includeArchived: false)
        }
        #expect(throws: HermesKanbanLinkInventory.Invalid.self) {
            try HermesKanbanLinkInventory.boardSlugs(
                ["boards": [["slug": "a", "archived": "no"]]], includeArchived: false)
        }
        #expect(
            try HermesKanbanLinkInventory.boardSlugs(
                ["boards": [["slug": "a", "archived": true]]], includeArchived: false
            ).isEmpty)
    }

    @Test func validatesBoardRows() throws {
        #expect(try HermesKanbanLinkInventory.rows(["columns": [["tasks": []]]], boardSlug: "a").isEmpty)
        for invalid: [String: Any] in [
            [:], ["columns": [[String: Any]()]], ["columns": [["tasks": [["id": ""]]]]],
            ["columns": [["tasks": [["id": "x", "board_slug": "b"]]]]],
        ] {
            #expect(throws: HermesKanbanLinkInventory.Invalid.self) {
                try HermesKanbanLinkInventory.rows(invalid, boardSlug: "a")
            }
        }
        let rows = try HermesKanbanLinkInventory.rows(["columns": [["tasks": [["id": "x"]]]]], boardSlug: "a")
        #expect(rows.first?["board_slug"] as? String == "a")
    }
}
