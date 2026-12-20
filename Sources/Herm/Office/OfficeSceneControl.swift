import AppKit
import Observation
import UniformTypeIdentifiers

/// A top-down snapshot of the office for the minimap: room floors, bots and
/// the camera's ground target, in world x/z metres.
struct OfficeSceneMap: Equatable {
    struct Dot: Equatable, Identifiable {
        let id: String
        let point: SIMD2<Float>
        let status: OfficeAgentStatus
    }

    var minX: Float = -19
    var maxX: Float = 23
    var back: Float = -16
    var front: Float = 18
    var rooms: [OfficePreviewLayout.Footprint] = []
    var dots: [Dot] = []
    var camera: SIMD2<Float> = .zero
}

/// How many bots with reported work stand in each room, tinted by the most
/// urgent of their statuses. Idle and not-current bots never heat a room.
struct OfficeRoomHeat: Equatable {
    let room: Int
    let count: Int
    let status: OfficeAgentStatus

    static func make(rooms: [OfficePreviewLayout.Footprint], dots: [OfficeSceneMap.Dot]) -> [OfficeRoomHeat] {
        var heat: [Int: (count: Int, status: OfficeAgentStatus)] = [:]
        for dot in dots where [.blocked, .working, .reviewing].contains(dot.status) {
            guard let room = rooms.smallestRoom(containing: dot.point) else { continue }
            let old = heat[room] ?? (0, dot.status)
            heat[room] = (old.count + 1, dot.status.rawValue < old.status.rawValue ? dot.status : old.status)
        }
        return heat.map { OfficeRoomHeat(room: $0.key, count: $0.value.count, status: $0.value.status) }
            .sorted { $0.room < $1.room }
    }
}

extension [OfficePreviewLayout.Footprint] {
    /// Rooms overlap where wings meet; the smallest floor is the room a point is in.
    func smallestRoom(containing point: SIMD2<Float>) -> Int? {
        indices.filter { self[$0].contains(point) }.min { self[$0].area < self[$1].area }
    }
}

/// Handoff links from the bot or main session that started a piece of work to the bot doing it.
struct OfficeHandoffLink: Equatable, Hashable {
    let from: String
    let to: String

    static func make(agents: [OfficePreviewAgentPresentation]) -> [OfficeHandoffLink] {
        var owners: [String?: [String: String]] = [:]
        for agent in agents {
            if let session = agent.mainSession { owners[agent.gatewayID, default: [:]][session.id] = agent.id }
            for work in agent.reportedWork + [agent.liveWork].compactMap({ $0 }) {
                if let session = work.sessionID { owners[agent.gatewayID, default: [:]][session] = agent.id }
            }
        }
        var links = Set<OfficeHandoffLink>()
        for agent in agents {
            for work in agent.reportedWork + [agent.liveWork].compactMap({ $0 }) {
                guard let origin = work.originSessionID, let owner = owners[agent.gatewayID]?[origin], owner != agent.id
                else { continue }
                links.insert(OfficeHandoffLink(from: owner, to: agent.id))
            }
        }
        return links.sorted { ($0.from, $0.to) < ($1.from, $1.to) }
    }
}

/// Shared between the Office page and its 3D scene. The page renders the
/// observed values; the scene publishes the map and fulfils the commands.
@MainActor
@Observable
final class OfficeSceneControl {
    var map = OfficeSceneMap()
    var followID: String?
    var showsHeatmap = false
    var showsMap = true
    @ObservationIgnored var flyTo: ((SIMD2<Float>) -> Void)?
    @ObservationIgnored var snapshot: ((@escaping @MainActor (NSImage?) -> Void) -> Void)?

    func copySnapshot() {
        snapshot? { image in
            guard let image else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
        }
    }

    func saveSnapshot() {
        snapshot? { image in
            guard let image, let tiff = image.tiffRepresentation,
                let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "Office.png"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            if (try? png.write(to: url)) == nil { NSSound.beep() }
        }
    }
}
