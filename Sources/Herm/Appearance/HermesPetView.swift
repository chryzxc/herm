import AppKit
import SwiftUI

struct HermesPetView: View {
    @ObservedObject private var power = DockMotionPower.shared
    @ObservedObject var pet: HermesPetModel
    var mirrored = false
    var poseOverride: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let sheet = pet.sheet, pet.visible {
                HermesPetSprite(
                    sheet: sheet, pose: poseOverride ?? pet.pose,
                    animates: !power.paused && !reduceMotion && pet.online && !pet.stale
                )
                .aspectRatio(CGFloat(sheet.info.frameW ?? 1) / CGFloat(sheet.info.frameH ?? 1), contentMode: .fit)
                .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                .opacity(pet.online && !pet.stale ? 1 : 0.45)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct HermesPetSprite: NSViewRepresentable {
    let sheet: HermesPetSheet
    let pose: String
    let animates: Bool
    func makeNSView(context: Context) -> HermesPetSpriteView { HermesPetSpriteView() }
    func updateNSView(_ view: HermesPetSpriteView, context: Context) {
        view.configure(sheet, pose: pose, animates: animates)
    }
    static func dismantleNSView(_ view: HermesPetSpriteView, coordinator: ()) { view.stop() }
}

final class HermesPetSpriteView: NSView {
    private let sprite = CALayer()
    private var sheet: HermesPetSheet?
    private var pose = "idle"
    private var animates = false
    private static let loopKey = "pet.frames"
    private var observer: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        sprite.contentsGravity = .resize
        layer?.addSublayer(sprite)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        sprite.frame = bounds
    }
    override func viewDidHide() {
        super.viewDidHide()
        schedule()
    }
    override func viewDidUnhide() {
        super.viewDidUnhide()
        schedule()
    }

    func configure(_ sheet: HermesPetSheet, pose: String, animates: Bool) {
        let changed =
            self.sheet?.image !== sheet.image || self.sheet?.info != sheet.info || self.pose != pose
            || self.animates != animates
        self.sheet = sheet
        self.pose = pose
        self.animates = animates
        if changed {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sprite.contents = sheet.image
            sprite.contentsRect = Self.crop(sheet: sheet, row: sheet.info.frame(for: pose).row, column: 0)
            CATransaction.commit()
            schedule()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let window {
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.schedule() }
            }
        }
        schedule()
    }

    func stop() {
        sprite.removeAnimation(forKey: Self.loopKey)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func schedule() {
        sprite.removeAnimation(forKey: Self.loopKey)
        guard animates, !isHiddenOrHasHiddenAncestor, window?.occlusionState.contains(.visible) == true, let sheet
        else { return }
        if let animation = Self.frameLoop(sheet: sheet, pose: pose) {
            sprite.add(animation, forKey: Self.loopKey)
        }
    }

    /// Step between the atlas cells in the render server. A sprite frame needs
    /// neither a main-run-loop timer nor a new copy of the sheet.
    static func frameLoop(sheet: HermesPetSheet, pose: String) -> CAKeyframeAnimation? {
        let selection = sheet.info.frame(for: pose)
        let columns = sheet.image.width / max(1, sheet.info.frameW ?? 1)
        let count = min(selection.count, columns)
        guard count > 1 else { return nil }
        let loop = CAKeyframeAnimation(keyPath: "contentsRect")
        loop.values = (0..<count).map { NSValue(rect: crop(sheet: sheet, row: selection.row, column: $0)) }
        loop.calculationMode = .discrete
        loop.duration = max(0.016 * Double(count), Double(sheet.info.loopMs ?? 1100) / 1000)
        loop.repeatCount = .infinity
        return loop
    }

    private static func crop(sheet: HermesPetSheet, row: Int, column: Int) -> CGRect {
        let w = CGFloat(sheet.info.frameW ?? 1) / CGFloat(sheet.image.width)
        let h = CGFloat(sheet.info.frameH ?? 1) / CGFloat(sheet.image.height)
        // Hermes rows run top-down, Core Animation's contents rect runs bottom-up.
        return CGRect(x: CGFloat(column) * w, y: 1 - CGFloat(row + 1) * h, width: w, height: h)
    }
}

/// The child observes only pet state; transcript updates do not drive its animation.
struct HermesNotchPetButton: View {
    @ObservedObject var pet: HermesPetModel
    var mirrored = false
    var poseOverride: String? = nil
    var spriteSize = CGSize(width: 36, height: 40)
    var body: some View {
        if pet.visible {
            Button(action: pet.pet) {
                HermesPetView(pet: pet, mirrored: mirrored, poseOverride: poseOverride).frame(
                    width: spriteSize.width, height: spriteSize.height
                )
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .onHover { inside in if inside { pet.greet() } }
            .help("Pet \(pet.info.displayName ?? "your companion")")
            .accessibilityLabel("Pet \(pet.info.displayName ?? "your companion")")
        }
    }
}

struct HermesPetSettingsView: View {
    @ObservedObject var pet: HermesPetModel
    @State private var enabled = false
    @State private var slug = ""
    @State private var scale = 0.33
    @State private var query = ""
    private static let pageSize = 60
    @State private var displayLimit = Self.pageSize
    @State private var dirty = false
    @State private var changedElsewhere = false
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Herm companion").dockFont(.body, weight: .semibold)
                Spacer()
                DockAsyncButton(showsProgressInPlace: true) {
                    pet.refresh()
                    await pet.loadGallery()
                } label: {
                    DockIconButtonLabel(icon: .arrowsClockwise, hasBackground: false, size: 24)
                }
                .buttonStyle(.dockHover).disabled(pet.isLoading || !pet.online)
                .accessibilityLabel("Refresh companions").help("Refresh companions")
            }
            HStack(spacing: 12) {
                HermesPetView(pet: pet).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(pet.info.displayName ?? "Choose a companion").dockFont(.body, weight: .semibold)
                    Text(pet.profileLabel).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                }
                Spacer()
                Toggle(
                    "Enabled",
                    isOn: Binding(
                        get: { enabled },
                        set: {
                            enabled = $0
                            dirty = true
                        })
                )
                .toggleStyle(.dockSwitch).controlSize(.small).fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Select a pet").dockFont(.body, weight: .semibold)
                DockSearchField(placeholder: "Search pets", text: $query)
                ScrollView {
                    LazyVStack(spacing: 4) {
                        if let gallery = pet.gallery {
                            let matches = gallery.matches(query)
                            ForEach(matches.prefix(displayLimit)) { entry in
                                Button {
                                    slug = entry.slug
                                    enabled = true
                                    dirty = true
                                } label: {
                                    HermesPetGalleryRow(pet: pet, entry: entry, selected: slug == entry.slug)
                                }.buttonStyle(.dockHover)
                                    .accessibilityLabel("Select \(entry.displayName)")
                                    .accessibilityAddTraits(slug == entry.slug ? .isSelected : [])
                            }
                            if matches.count > displayLimit {
                                Button("Show more (\(matches.count - displayLimit) remaining)") {
                                    displayLimit += Self.pageSize
                                }.buttonStyle(.dockSecondary)
                            }
                            if matches.isEmpty { Text("No companions found").dockFont(.body) }
                        } else {
                            Text(pet.isLoading ? "Loading companions…" : "Gallery unavailable. Refresh to retry.")
                                .dockFont(.body)
                        }
                    }
                }
                .frame(height: 220)
                .onChange(of: query) { _, _ in displayLimit = Self.pageSize }
                Text("Select a pet, then choose Apply to Hermes.")
                    .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            }
            HStack {
                Text("Pet size").dockFont(.body)
                DockSlider(
                    value: Binding(
                        get: { scale },
                        set: {
                            scale = $0
                            dirty = true
                        }), range: 0.1...3, step: 0.05)
                Text("\(Int(scale * 100))%").dockFont(.body).monospacedDigit().frame(width: 44)
            }
            Text(
                "Choose Apply to Hermes to save selection and size. Size scales the floating pet in Herm and is shared with Hermes Desktop and the TUI."
            )
            .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            Text(
                "Only in Herm. Drag the pet away from the notch to let it roam; drag it back (or call it home from the notch menu) to attach it again. Reduce Motion keeps a free pet in place."
            )
            .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            HStack {
                Text(
                    changedElsewhere
                        ? "Changed in Hermes. Reload or apply your choices."
                        : pet.galleryNotice ?? pet.notice ?? (pet.online ? "" : "Hermes is offline")
                )
                .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                Spacer()
                if changedElsewhere { Button("Reload", action: reload).buttonStyle(.dockSecondary) }
            }.frame(minHeight: 30)
            Button(pet.isApplying ? "Applying…" : "Apply to Hermes") { confirming = true }
                .buttonStyle(.dockPrimary)
                .disabled(
                    !dirty || pet.isApplying || !pet.online
                        || (enabled && pet.gallery?.pets.contains(where: { $0.slug == slug }) != true))
        }
        .foregroundStyle(Color.dockPrimaryText)
        .disabled(pet.isApplying)
        .task {
            await pet.loadGallery()
            if !dirty { reload() }
        }
        .onChange(of: pet.online) { _, connected in if connected { Task { await pet.loadGallery() } } }
        .onChange(of: pet.revision) { _, _ in if dirty { changedElsewhere = true } else { reload() } }
        .onChange(of: pet.profile) { _, _ in
            dirty = false
            query = ""
            reload()
            Task { await pet.loadGallery() }
        }
        .confirmationDialog("Apply companion changes to \(pet.profileLabel)?", isPresented: $confirming) {
            Button("Apply to Hermes") {
                Task {
                    await pet.apply(enabled: enabled, slug: slug, scale: scale)
                    reload()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This changes the companion in Hermes Desktop and the TUI too. A companion that is not installed may be downloaded by Hermes."
            )
        }
    }

    private func reload() {
        enabled = pet.info.enabled
        slug = pet.info.slug ?? pet.gallery?.active ?? ""
        scale = pet.info.scale ?? 0.33
        dirty = false
        changedElsewhere = false
    }
}

private struct HermesPetGalleryRow: View {
    let pet: HermesPetModel
    let entry: HermesPetGallery.Entry
    let selected: Bool
    @State private var thumbnail: NSImage?
    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                } else {
                    Text(String(entry.displayName.prefix(1))).dockFont(.body, weight: .semibold)
                }
            }.frame(width: 36, height: 36)
            Text(entry.displayName).dockFont(.body, weight: .medium).lineLimit(1)
            Spacer()
            Text(selected ? "Selected" : entry.installed ? "Installed" : "Download").dockFont(.body).foregroundStyle(
                Color.dockSecondaryText)
        }.dockPadding(6).background(selected ? Color.dockAccentMuted : Color.clear)
            .contentShape(Rectangle())
            .task(id: entry.slug) { thumbnail = await pet.thumbnail(entry) }
    }
}
