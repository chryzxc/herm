import AppKit
import SwiftUI

/// Renders `@bot` mentions in message text as the bot's avatar pill, in every
/// transcript renderer. `BotModeModel` keeps the roster current; mentions of
/// unknown handles and mentions inside code or links stay plain text.
@MainActor
enum BotMentions {
    /// Bumped when the roster or avatars change, so cached renders redraw.
    private(set) static var revision = 0
    private static var byHandle: [String: BotSummary] = [:]
    private struct VisualIdentity: Equatable {
        let id: String
        let name: String
        let isHidden: Bool
    }
    private static var visualIdentities: [String: VisualIdentity] = [:]
    private static var botsByID: [String: BotSummary] = [:]
    private static var avatars: [String: Data] = [:]
    private static var pills: [String: NSImage] = [:]
    struct Snapshot {
        let revision: Int
        let theme: DockThemeID
        let themeRevision: Int
        let colorScheme: ColorScheme
        fileprivate let byHandle: [String: BotSummary]
        fileprivate let botsByID: [String: BotSummary]
        fileprivate let avatars: [String: Data]
    }

    static func snapshot() -> Snapshot {
        Snapshot(
            revision: revision, theme: DockThemeRuntime.current, themeRevision: DockThemeRuntime.revision,
            colorScheme: NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light,
            byHandle: byHandle, botsByID: botsByID, avatars: avatars)
    }
    /// Every bot's main-chat session: the Bots page owns these, so Chats hides them.
    private(set) static var mainChatSessionIDs: Set<String> = []
    private static let pattern = try! NSRegularExpression(pattern: #"(?<![\w@/.])@([A-Za-z0-9][A-Za-z0-9_-]*)"#)

    static func update(bots: [BotSummary], avatars: [String: Data]) {
        mainChatSessionIDs = Set(bots.compactMap(\.chat?.sessionID))
        let index = index(bots)
        let identities = index.mapValues { VisualIdentity(id: $0.id, name: $0.name, isHidden: $0.isHidden) }
        let changed = identities != visualIdentities || avatars != self.avatars
        byHandle = index
        botsByID = Dictionary(bots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.avatars = avatars
        guard changed else { return }
        visualIdentities = identities
        pills.removeAll()
        revision &+= 1
    }

    /// The cached avatar upload for a bot id, for views that only hold a `BotSummary`.
    static func avatar(_ botID: String) -> Data? { avatars[botID] }

    /// The bot whose main chat `sessionID` is, with its avatar, for previews that only carry a session.
    static func mainChatBot(_ sessionID: String) -> (bot: BotSummary, avatar: Data?)? {
        guard mainChatSessionIDs.contains(sessionID),
            let bot = botsByID.values.first(where: { $0.chat?.sessionID == sessionID })
        else { return nil }
        return (bot, avatars[bot.id])
    }

    private static func index(_ bots: [BotSummary]) -> [String: BotSummary] {
        var index: [String: BotSummary] = [:]
        for bot in bots { index[bot.name.lowercased()] = bot }
        for bot in bots { index[bot.id.lowercased()] = bot }
        return index
    }

    /// Known-bot mentions in `text`, as UTF-16 ranges covering the `@handle`.
    static func matches(in text: String, bots: [BotSummary]? = nil, snapshot: Snapshot? = nil)
        -> [(range: NSRange, bot: BotSummary)]
    {
        let byHandle = bots.map(index) ?? snapshot?.byHandle ?? byHandle
        guard !byHandle.isEmpty, text.contains("@") else { return [] }
        let ns = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            byHandle[ns.substring(with: match.range(at: 1)).lowercased()].map { (match.range, $0) }
        }
    }

    static func previewURL(_ id: String) -> URL {
        var components = URLComponents()
        components.scheme = "herm-bot-preview"
        components.host = "bot"
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        return components.url!
    }

    static func previewBotID(_ url: URL) -> String? {
        guard url.scheme == "herm-bot-preview", url.host == "bot",
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
            items.count == 1, items[0].name == "id", let id = items[0].value, !id.isEmpty
        else { return nil }
        return id
    }

    static func pill(
        for bot: BotSummary, colorScheme: ColorScheme? = nil, textScale: CGFloat = 1, snapshot: Snapshot? = nil
    ) -> NSImage? {
        let dark =
            (colorScheme ?? snapshot?.colorScheme).map { $0 == .dark }
            ?? (NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        let key = "\(bot.id)|\(bot.name)|\(dark)|\(DockThemeRuntime.revision)|\(textScale)"
        let usesLiveCache =
            snapshot == nil
            || (snapshot?.revision == revision
                && snapshot?.theme == DockThemeRuntime.current && snapshot?.themeRevision == DockThemeRuntime.revision)
        if usesLiveCache, let cached = pills[key] { return cached }
        let renderer = ImageRenderer(
            content: BotChip(
                id: bot.id, botsByID: snapshot?.botsByID ?? botsByID, avatarImages: snapshot?.avatars ?? avatars,
                displayName: bot.name, showsPreview: true, theme: snapshot?.theme
            )
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.dockWorkspaceScale, textScale))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage
        if usesLiveCache { pills[key] = image }
        return image
    }

    /// Replaces mentions with pill attachments, skipping code and link runs.
    static func pilled(
        _ text: NSAttributedString, bots: [BotSummary]? = nil, colorScheme: ColorScheme? = nil, textScale: CGFloat = 1,
        snapshot: Snapshot? = nil
    ) -> NSAttributedString {
        let found = matches(in: text.string, bots: bots, snapshot: snapshot)
        guard !found.isEmpty else { return text }
        let result = NSMutableAttributedString(attributedString: text)
        for (range, bot) in found.reversed() {
            let attributes = text.attributes(at: range.location, effectiveRange: nil)
            let font = attributes[.font] as? NSFont
            let intent = (attributes[.inlinePresentationIntent] as? NSNumber).map {
                InlinePresentationIntent(rawValue: $0.uintValue)
            }
            guard attributes[.link] == nil, intent?.contains(.code) != true,
                font?.fontDescriptor.symbolicTraits.contains(.monoSpace) != true,
                let image = pill(for: bot, colorScheme: colorScheme, textScale: textScale, snapshot: snapshot)
            else { continue }
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: -4, width: image.size.width, height: image.size.height)
            let replacement = NSMutableAttributedString(attachment: attachment)
            replacement.addAttribute(.link, value: previewURL(bot.id), range: NSRange(location: 0, length: 1))
            replacement.addAttribute(.toolTip, value: "Preview " + bot.name, range: NSRange(location: 0, length: 1))
            if let style = attributes[.paragraphStyle] {
                replacement.addAttribute(
                    .paragraphStyle, value: style, range: NSRange(location: 0, length: replacement.length))
            }
            result.replaceCharacters(in: range, with: replacement)
        }
        return result
    }
}

extension Text {
    /// SwiftUI counterpart of `BotMentions.pilled` for one plain run.
    @MainActor static func withMentionPills(_ value: AttributedSubstring) -> Text {
        let plain = String(value.characters)
        let found = BotMentions.matches(in: plain)
        guard !found.isEmpty else { return Text(AttributedString(value)) }
        let ns = plain as NSString
        var text = Text("")
        var cursor = 0
        for (range, bot) in found {
            let offset = { (utf16: Int) in
                plain.distance(from: plain.startIndex, to: String.Index(utf16Offset: utf16, in: plain))
            }
            let lower = value.characters.index(value.startIndex, offsetBy: offset(cursor))
            let upper = value.characters.index(value.startIndex, offsetBy: offset(range.location))
            text = text + Text(AttributedString(value[lower..<upper]))
            if let image = BotMentions.pill(for: bot) {
                text = text + Text(Image(nsImage: image)).baselineOffset(-4)
            } else {
                text = text + Text(ns.substring(with: range))
            }
            cursor = NSMaxRange(range)
        }
        let tail = value.characters.index(
            value.startIndex,
            offsetBy: plain.distance(from: plain.startIndex, to: String.Index(utf16Offset: cursor, in: plain)))
        return text + Text(AttributedString(value[tail...]))
    }
}

/// A bot's avatar sized for a menu row: wherever a bot's name is listed, its face sits beside it.
struct BotMenuAvatar: View {
    let bot: BotSummary

    var body: some View {
        BotAvatarView(bot: bot, imageData: BotMentions.avatar(bot.id), size: 18, animated: false)
    }
}

extension DockMenuOption where Value == String {
    /// A bot choice, keyed by profile id, with its avatar beside its name.
    init(bot: BotSummary) {
        self.init(bot.name, value: bot.id, leading: AnyView(BotMenuAvatar(bot: bot)))
    }
}
