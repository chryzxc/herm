import AppKit
import SwiftUI

/// Only known identifiers can resolve local artwork. Never interpret catalog text as a file path.
enum IntegrationIcon: Equatable {
    case application(String)
    case provider(String)
    case technology(String)
    case model(String)

    static func resolve(_ identifier: String) -> Self? {
        let slug = identifier.lowercased().split(separator: "/").last.map(String.init) ?? ""
        let words = slug.split { $0 == "-" || $0 == "_" || $0 == " " }.map(String.init)
        guard let first = words.first else { return nil }
        let pair = words.prefix(2).joined()
        if let bundle = applications[pair] ?? applications[first] { return .application(bundle) }
        if let mark = aliases[pair] ?? aliases[first] { return .provider(mark) }
        if colored.contains(first) { return .provider(first + "-color") }
        if technologies.contains(first) { return .technology(first) }
        if models.contains(first) { return .model(first) }
        return nil
    }

    private static let applications = [
        "applenotes": "com.apple.Notes", "applereminders": "com.apple.reminders",
        "applecalendar": "com.apple.iCal", "applemail": "com.apple.mail",
        "applemusic": "com.apple.Music", "applemaps": "com.apple.Maps",
        "applephotos": "com.apple.Photos", "safari": "com.apple.Safari",
        "finder": "com.apple.finder", "xcode": "com.apple.dt.Xcode",
        "notion": "notion.id", "obsidian": "md.obsidian", "figma": "com.figma.Desktop",
        "spotify": "com.spotify.client", "vscode": "com.microsoft.VSCode",
        "chrome": "com.google.Chrome", "googlechrome": "com.google.Chrome",
    ]
    private static let aliases = [
        "github": "github", "githubcopilot": "githubcopilot", "gitlab": "gitlab-color",
        "homeassistant": "homeassistant-color", "googlechat": "googlechat-color",
        "msteams": "teams-color", "microsoftteams": "teams-color", "discordbot": "discord-color",
        "huggingface": "huggingface-color", "imessage": "imessage-color", "matrix": "matrix",
        "ollama": "ollama", "vercel": "vercel", "simplex": "simplex", "xai": "xai",
    ]
    private static let colored: Set<String> = [
        "asana", "clickup", "discord", "gemini", "googlechat", "jira", "line", "mattermost", "ntfy",
        "qq", "signal", "slack", "teams", "telegram", "wechat", "whatsapp", "qwen", "nvidia", "minimax",
    ]
    private static let technologies: Set<String> = [
        "android", "bun", "deno", "docker", "git", "go", "graphql", "java", "javascript", "jupyter",
        "kotlin", "markdown", "nodejs", "npm", "pdf", "php", "python", "react", "ruby", "rust",
        "swift", "svelte", "terraform", "typescript", "vue", "zig",
    ]
    private static let models: Set<String> = [
        "openai", "codex", "claude", "anthropic", "openrouter", "deepseek", "kimi",
    ]

    @MainActor private static var appIcons: [String: NSImage?] = [:]

    @MainActor var image: NSImage? {
        switch self {
        case .application(let bundle):
            if let cached = Self.appIcons[bundle] { return cached }
            let workspace = NSWorkspace.shared
            let icon = workspace.urlForApplication(withBundleIdentifier: bundle).map {
                workspace.icon(forFile: $0.path)
            }
            Self.appIcons[bundle] = .some(icon)
            return icon
        case .provider(let name): return ProviderMark.image(named: name)
        case .technology(let name): return ArtifactFileIcon.inlineImage(named: name, size: 32)
        case .model(let name): return ProviderMark.listImage(modelName: name)
        }
    }

    static func symbol(for identifier: String, fallback: Ph) -> Ph {
        let words = identifier.lowercased().split { !$0.isLetter && !$0.isNumber }
        for word in words {
            switch word {
            case "notion": return .notionLogo
            case "spotify": return .spotifyLogo
            case "figma": return .figmaLogo
            case "youtube": return .youtubeLogo
            case "reddit": return .redditLogo
            case "linkedin": return .linkedinLogo
            case "dropbox": return .dropboxLogo
            case "googledrive": return .googleDriveLogo
            case "apple": return .appleLogo
            case "terminal", "shell", "bash": return .terminalWindow
            case "browser", "playwright": return .browser
            case "web", "http": return .globe
            case "search", "research": return .magnifyingGlass
            case "calendar", "schedule", "scheduled", "cron": return .calendar
            case "notes", "notebook": return .notebook
            case "mail", "gmail", "email": return .envelope
            case "memory": return .brain
            case "code", "coding", "developer": return .code
            case "files", "filesystem", "file": return .folder
            case "database", "postgres", "postgresql", "sqlite", "sql": return .database
            case "agent", "agents", "delegate", "subagents": return .robot
            case "tasks", "todo", "kanban": return .listChecks
            case "computer", "macos", "desktop": return .monitor
            case "image", "images", "vision": return .image
            case "audio", "voice", "tts", "speech": return .waveform
            case "video": return .videoCamera
            case "music": return .musicNote
            case "maps", "places": return .mapPin
            case "diagram", "analytics": return .chartBar
            case "rss": return .rss
            case "webhook": return .webhooksLogo
            default: continue
            }
        }
        return fallback
    }
}
