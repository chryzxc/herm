import AppKit
import SwiftUI
import Testing

@testable import Herm

struct HermFaceTests {
    @MainActor @Test func presetsRenderDistinctFacesAndHermKeepsTheSeed() throws {
        let id = "preview"
        func render(_ preset: BotAppearance, mood: BotMood = .idle, theme: DockThemeID = .clean) throws -> Data {
            let renderer = ImageRenderer(
                content: Canvas { context, _ in
                    BotFaceMark.draw(
                        in: &context, id: id, size: 80, mood: mood, pose: .rest, theme: theme,
                        appearance: preset)
                }.frame(width: 80, height: 80))
            let image = try #require(renderer.cgImage)
            return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        }
        let renders = try Dictionary(uniqueKeysWithValues: BotAppearance.allCases.map { ($0, try render($0)) })
        #expect(Set(renders.values).count == 3)
        let blinkSkins = try [DockThemeID.clean, .glass, .clay].map { try render(.scout, theme: $0) }
        #expect(Set(blinkSkins).count == 3)
        // The greeting keeps the seeded eyes and adds a smile. Completion still has closed arcs.
        let greeting = try render(.herm, mood: .happy)
        let completion = try render(.herm, mood: .done)
        #expect(greeting != completion && greeting != renders[.herm])
        let genes = HermFaceGenes(id: id)
        #expect(BotAppearance.herm.eyes(for: genes) == genes.eyes)
        #expect(HermFaceGenes.Eyes.seeded == [.pill, .dot, .visor, .slit])
    }

    @Test func expandingPickerChoicesDoesNotChangeAutomaticAccessories() {
        let original: [HermFaceAccessory] = [.beret, .roundGlasses, .bowTie, .headphones]
        for id in ["pilot", "rook", "jobfinder", "kite"] {
            let index = Int(BotAvatarPresentation.seed(for: id) % UInt64(original.count))
            #expect(HermFaceAccessory.seeded(for: id) == original[index])
        }
    }

    @MainActor
    @Test(arguments: [ColorScheme.light, .dark])
    func namedBotOptionsHaveDistinctFaceFill(scheme: ColorScheme) throws {
        let delta = try Self.namedBotOptionFillDelta(scheme: scheme)
        #expect(delta >= 0.15, "Rook and Pike should not share the same apparent body fill: \(delta)")
    }

    @MainActor
    static func namedBotOptionFillDelta(scheme: ColorScheme) throws -> CGFloat {
        func fill(for id: String) throws -> NSColor {
            let renderer = ImageRenderer(
                content: Canvas { context, _ in
                    BotFaceMark.draw(in: &context, id: id, size: 22, mood: .idle, pose: .rest, theme: .clean)
                }
                .frame(width: 22, height: 22)
                .background(scheme == .light ? Color.white : Color.black)
                .environment(\.colorScheme, scheme))
            let image = try #require(renderer.cgImage)
            let pixels = NSBitmapImageRep(cgImage: image)
            return try #require(pixels.colorAt(x: 10, y: 17)?.usingColorSpace(.sRGB))
        }
        let rook = try fill(for: "rook")
        let pike = try fill(for: "pike")
        return max(
            abs(rook.redComponent - pike.redComponent),
            abs(rook.greenComponent - pike.greenComponent),
            abs(rook.blueComponent - pike.blueComponent))
    }

    @Test func genesAreSeededPerProfile() {
        #expect(HermFaceGenes(id: "pilot") == HermFaceGenes(id: " Pilot "))
        let roster = (0..<80).map { HermFaceGenes(id: "bot-\($0)") }
        #expect(Set(roster.map(\.body)) == Set(HermFaceGenes.silhouettes))
        for genes in roster {
            #expect(abs(genes.tilt) <= 7)
            #expect(HermFaceGenes.palettes.indices.contains(genes.palette))
        }
    }

    @Test func activityStatesMapToFaces() {
        #expect(BotMood(activity: .queued) == .queued)
        #expect(BotMood(activity: .working) == .tool)
        #expect(BotMood(activity: .waiting) == .clarify)
        #expect(BotMood(activity: .completed) == .done)
        #expect(BotMood(activity: .failed) == .failed)
        #expect(BotMood(activity: .canceled) == .stopped)
        // Settled states never keep a clock running.
        for mood in [BotMood.idle, .done, .failed, .stopped, .queued, .offline, .sleepy] { #expect(!mood.moves) }
    }

    @Test func sessionAsksPickFaces() {
        #expect(BotMood(ask: .approval, compacting: true) == .approval)
        #expect(BotMood(ask: .clarification) == .clarify)
        #expect(BotMood(ask: .running, compacting: true) == .compressing)
        #expect(BotMood(ask: .running) == nil)
        #expect(BotMood(ask: nil) == nil)
        #expect(BotMood(status: .needsClarification, compacting: false) == .clarify)
        #expect(BotMood(status: .working, compacting: false) == nil)
    }

    @Test func skinsPickToneAndOutline() {
        #expect(HermFaceTone(theme: nil) == .hue)
        #expect(HermFaceTone(theme: .eInk) == .gray)
        #expect(HermFaceTone(theme: .terminal) == .accent)
        #expect(HermFaceTone.outline(.cartoon) != nil)
        #expect(HermFaceTone.outline(.glass) == nil)
        #expect(HermFaceTone.glossy(.glass) && !HermFaceTone.glossy(.cartoon) && !HermFaceTone.glossy(nil))
        #expect(HermFaceTone.plush(.clay) && !HermFaceTone.plush(.glass) && !HermFaceTone.plush(nil))
    }

    @Test func accessoriesHaveDistinctMotionAndHoldStillAtRest() {
        let rest = HermFaceAccessoryMotion()
        let times = [0.25, 0.7, 1.2, 1.9]
        var motions: [[HermFaceAccessoryMotion]] = []
        for accessory in HermFaceAccessory.allCases {
            #expect(HermFaceAccessoryMotion.at(0, accessory: accessory) == rest)
            let motion = times.map { HermFaceAccessoryMotion.at($0, accessory: accessory) }
            #expect(motion.allSatisfy { $0 == rest } == (accessory == .none))
            #expect(!motions.contains(motion))
            motions.append(motion)
        }
    }

    @Test func pathReaderHandlesFaceCommands() {
        let tile = HermFacePath.parse("M30 9 H70 C84 9 91 16 91 30 V70 Z").boundingRect
        #expect(abs(tile.minX - 30) < 0.01 && abs(tile.maxX - 91) < 0.01)
        #expect(abs(tile.minY - 9) < 0.01 && abs(tile.maxY - 70) < 0.01)
        let mouth = HermFacePath.parse("M-7 3 Q0 -7 7 3").boundingRect
        #expect(abs(mouth.minX + 7) < 0.01 && mouth.minY < 3)
        for body in HermFaceGenes.silhouettes {
            let outline = HermFacePath.bodies[body]!
            let box = outline.boundingRect
            #expect(box.minX >= 5 && box.maxX <= 95 && box.minY >= 4 && box.maxY <= 95)
            #expect(outline.contains(CGPoint(x: 50, y: 49)))
        }
    }
}
