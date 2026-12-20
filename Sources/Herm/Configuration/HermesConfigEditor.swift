import SwiftUI

/// Hermes Desktop's curated config surface (apps/desktop settings `SECTIONS`,
/// `config-subpages.ts`, field copy and `ENUM_OPTIONS`), keyed by Dock
/// settings category. Values are read and written through the same
/// `/api/config` + `/api/config/schema` routes the Desktop uses.
enum HermesConfigCatalog {
    struct Field: Hashable {
        let key: String
        let label: String?
        let detail: String?
        init(_ key: String, _ label: String?, _ detail: String?) {
            self.key = key
            self.label = label
            self.detail = detail
        }
    }

    struct Page: Hashable {
        let title: String
        let fields: [Field]
    }

    // Omitted: `fallback_providers` (needs the provider/model picker) and
    // `desktop.*` (configures the Electron app only).
    static let pages: [SettingsCategory: [Page]] = [
        .runtime: [
            Page(
                title: "Tool access",
                fields: [
                    .init("toolsets", "Enabled Toolsets", nil),
                    .init("agent.tool_use_enforcement", "Tool-Use Enforcement", nil),
                ]),
            Page(
                title: "Main model",
                fields: [
                    .init(
                        "model_context_length", "Main model context window (override)",
                        "Overrides the detected context window of the MAIN chat model only (tokens). Leave at 0 to use the selected model's detected value. Does not affect auxiliary/MoA models."
                    )
                ]),
        ],
        .chat: [
            Page(
                title: "Behavior",
                fields: [
                    .init("display.personality", "Personality", "Default assistant style for new sessions."),
                    .init("timezone", "Timezone", "IANA timezone identifier. Blank uses the system timezone."),
                    .init(
                        "display.show_reasoning", "Reasoning Blocks",
                        "Show reasoning sections when the backend provides them."),
                ]),
            Page(
                title: "Attachments",
                fields: [
                    .init(
                        "agent.image_input_mode", "Image Attachments",
                        "Controls how image attachments are sent to the model.")
                ]),
        ],
        .workspace: [
            Page(
                title: "Projects & discovery",
                fields: [
                    .init("terminal.cwd", "Working Directory", "Default project folder for tool and terminal work.")
                ]),
            Page(
                title: "Hermes Desktop project discovery",
                fields: [
                    .init(
                        "desktop.repo_scan_enabled", "Discover Git repositories",
                        "Applies to the next Hermes Desktop scan. Herm’s project list stays unchanged."),
                    .init(
                        "desktop.repo_scan_roots", "Folders to scan",
                        "Enter one folder per line. An empty list skips scanning."),
                    .init("desktop.repo_scan_exclude_paths", "Excluded paths", "Enter one path per line."),
                ]),
            Page(
                title: "Terminal backend",
                fields: [
                    .init("terminal.backend", "Execution Backend", nil),
                    .init("terminal.timeout", "Command Timeout", nil),
                    .init(
                        "terminal.docker_image", "Docker Image",
                        "Container image used when the execution backend is Docker."),
                    .init(
                        "terminal.singularity_image", "Singularity Image",
                        "Image used when the execution backend is Singularity."),
                    .init("terminal.modal_image", "Modal Image", "Image used when the execution backend is Modal."),
                    .init(
                        "terminal.daytona_image", "Daytona Image", "Image used when the execution backend is Daytona."),
                ]),
            Page(
                title: "Shell environment",
                fields: [
                    .init(
                        "terminal.persistent_shell", "Persistent Shell",
                        "Keep shell state between commands when the backend supports it."),
                    .init(
                        "terminal.env_passthrough", "Environment Passthrough",
                        "Environment variables to pass into tool execution."),
                ]),
            Page(
                title: "Files & execution",
                fields: [
                    .init(
                        "code_execution.mode", "Code Execution Mode",
                        "How strictly code execution is scoped to the current project."),
                    .init(
                        "file_read_max_chars", "File Read Limit",
                        "Maximum characters Hermes can read from one file request."),
                ]),
            Page(
                title: "Output limits",
                fields: [
                    .init("tool_output.max_bytes", "Terminal Output Limit", nil),
                    .init("tool_output.max_lines", "File Page Limit", nil),
                    .init("tool_output.max_line_length", "Line Length Limit", nil),
                ]),
        ],
        .safety: [
            Page(
                title: "Approvals",
                fields: [
                    .init(
                        "approvals.mode", "Approval Mode", "How Hermes handles commands that need explicit approval."),
                    .init("approvals.timeout", "Approval Timeout", "How long approval prompts wait before timing out."),
                    .init("approvals.mcp_reload_confirm", "Confirm MCP Reloads", nil),
                    .init("command_allowlist", "Command Allowlist", nil),
                ]),
            Page(
                title: "Privacy & network",
                fields: [
                    .init(
                        "security.redact_secrets", "Redact Secrets",
                        "Hide detected secrets from model-visible content when possible."),
                    .init("security.allow_private_urls", "Allow Private URLs", nil),
                ]),
            Page(
                title: "Checkpoints",
                fields: [
                    .init("checkpoints.enabled", "File Checkpoints", "Create rollback snapshots before file edits."),
                    .init("checkpoints.max_snapshots", "Checkpoint Limit", nil),
                ]),
        ],
        .browser: [
            Page(
                title: "Browser profile",
                fields: [
                    .init(
                        "browser.use_real_profile", "Use My Real Browser Profile",
                        "Local browsing uses your real logins. Hermes copies your default browser's profile (cookies, logins, preferences) into a managed snapshot and drives it with its packaged Chromium — your live profile is never opened directly, and the copy is refreshed from it on each run. Also lets the agent open a local real-profile session on request even when a cloud browser backend is configured. Only Chromium browsers (Chrome, Edge, Brave, Brave Origin, Chromium) are supported; a non-Chromium default fails with a clear message. Off by default."
                    )
                ]),
            Page(
                title: "Local & private URLs",
                fields: [
                    .init("browser.allow_private_urls", "Browser Private URLs", nil),
                    .init("browser.auto_local_for_private_urls", "Local Browser For Private URLs", nil),
                ]),
        ],
        .memory: [
            Page(
                title: "Persistent memory",
                fields: [
                    .init(
                        "memory.memory_enabled", "Persistent Memory",
                        "Save durable memories that can help future sessions."),
                    .init(
                        "memory.user_profile_enabled", "User Profile", "Maintain a compact profile of user preferences."
                    ),
                    .init("memory.memory_char_limit", "Memory Budget", nil),
                    .init("memory.user_char_limit", "Profile Budget", nil),
                    .init("memory.provider", "Memory Provider", nil),
                ]),
            Page(
                title: "Context & compression",
                fields: [
                    .init(
                        "context.engine", "Context Engine",
                        "Strategy for managing long conversations near the context limit."),
                    .init(
                        "compression.enabled", "Auto-Compression",
                        "Summarize older context when conversations get large."),
                    .init("compression.threshold", "Compression Threshold", nil),
                    .init(
                        "compression.codex_gpt55_autoraise", "Codex Compression Auto-Raise",
                        "Raise compression to 85% for supported ChatGPT Codex OAuth models."),
                    .init("compression.target_ratio", "Compression Target", nil),
                    .init("compression.protect_last_n", "Protected Recent Messages", nil),
                    .init(
                        "auxiliary.compression.timeout", "Compression model timeout (s)",
                        "Seconds to wait for the auxiliary compression model per call (default 120). Raise for slow local models."
                    ),
                ]),
        ],
        .voice: [
            Page(
                title: "Voice conversation",
                fields: [
                    .init(
                        "auxiliary.voice_chat.provider", "Voice Conversation Provider",
                        "Use auto to follow the session provider. A configured provider can run spoken turns on a faster model while Hermes keeps the session context and tools. Applies to subsequent voice turns."
                    ),
                    .init(
                        "auxiliary.voice_chat.model", "Voice Conversation Model",
                        "Leave blank to follow the session model with auto, or use the selected provider’s fast auxiliary model. This does not change the main chat model."
                    ),
                    .init(
                        "auxiliary.voice_chat.reasoning_effort", "Voice Reasoning Effort",
                        "Lower effort can reduce response latency. Hermes uses the lowest supported effort when a model cannot disable reasoning."
                    ),
                    .init(
                        "voice.voice_chat_mode", "Hermes Voice Chat Mode",
                        "Sets the mode for future calls in Hermes Desktop. Herm uses speech recognition, an agent reply, and speech synthesis in sequence."
                    ),
                    .init("voice.instructions", "Voice instructions", "Language, tone, or pace for spoken replies."),
                    .init("voice.concise_responses", "Keep spoken replies concise", nil),
                    .init("voice.record_key", "Voice Shortcut", nil),
                    .init("voice.max_recording_seconds", "Max Recording Length", nil),
                    .init("voice.client_direct", nil, nil),
                ]),
            Page(
                title: "Hermes Desktop live voice",
                fields: [
                    .init("voice.greeting", "Greet me when a call connects", nil),
                    .init(
                        "voice.gpt_live.voice", "GPT-Live Voice",
                        "Voice for GPT-Live mode."),
                    .init(
                        "voice.gpt_live.instructions", "GPT-Live Persona",
                        "Extra sentences for the live voice persona (tone, pace, language). Hermes keeps its own system prompt."
                    ),
                    .init("voice.grok_live.model", "Grok Voice model", nil),
                    .init("voice.grok_live.voice", "Grok Voice name", nil),
                    .init("voice.grok_live.instructions", "Grok Voice instructions", nil),
                    .init("voice.gemini_live.model", "Gemini Live model", nil),
                    .init("voice.gemini_live.voice", "Gemini Live voice", nil),
                    .init("voice.gemini_live.instructions", "Gemini Live instructions", nil),
                    .init("voice.gemini_live.google_search", "Allow Google Search in Gemini Live", nil),
                    .init("voice.gemini_live.turn_detection", "Gemini Live turn detection", nil),
                    .init("voice.elevenlabs_live.model", "ElevenLabs Realtime model", nil),
                    .init("voice.elevenlabs_live.voice", "ElevenLabs Realtime voice", nil),
                    .init("voice.elevenlabs_live.instructions", "ElevenLabs Realtime instructions", nil),
                ]),
            Page(
                title: "Speech to text",
                fields: [
                    .init("stt.enabled", "Speech To Text", "Enable local or provider-backed speech transcription."),
                    .init(
                        "stt.echo_transcripts", "Echo Transcripts",
                        "Post the raw 🎙️ transcript of voice messages back to the chat."),
                    .init("stt.provider", "Speech-To-Text Provider", nil),
                    .init(
                        "stt.language", "Default transcription language",
                        "Language code for Hermes Agent, such as en or es."),
                    .init("stt.streaming", "Live dictation", "Show partial text when the provider supports streaming."),
                    .init("stt.local.model", "Local Transcription Model", nil),
                    .init("stt.local.language", "Local transcription language", "Leave blank to use the default."),
                    .init("stt.openai.model", "OpenAI STT Model", nil),
                    .init("stt.openai.streaming_model", "OpenAI live transcription model", nil),
                    .init("stt.groq.model", "Groq STT Model", nil),
                    .init("stt.mistral.model", "Mistral STT Model", nil),
                    .init("stt.xai.model", "xAI transcription model", nil),
                    .init("stt.deepinfra.model", "DeepInfra transcription model", nil),
                    .init("stt.gemini.model", "Gemini transcription model", nil),
                    .init("stt.gemini.mode", "Gemini transcription mode", nil),
                    .init("stt.elevenlabs.model_id", "ElevenLabs STT Model", nil),
                    .init(
                        "stt.elevenlabs.language_code", "ElevenLabs Language",
                        "Optional ISO-639-3 language code. Blank lets ElevenLabs auto-detect."),
                    .init("stt.elevenlabs.tag_audio_events", "Tag Audio Events", nil),
                    .init("stt.elevenlabs.diarize", "Speaker Diarization", nil),
                ]),
            Page(
                title: "Text to speech",
                fields: [
                    .init("tts.provider", "Text-To-Speech Provider", nil),
                    .init("voice.auto_tts", "Read Responses Aloud", "Automatically speak assistant responses."),
                    .init("tts.edge.voice", "Edge Voice", nil),
                    .init("tts.openai.model", "OpenAI TTS Model", nil),
                    .init("tts.openai.voice", "OpenAI Voice", nil),
                    .init("tts.elevenlabs.voice_id", "ElevenLabs Voice", nil),
                    .init("tts.elevenlabs.model_id", "ElevenLabs Model", nil),
                    .init("tts.xai.voice_id", "xAI (Grok) Voice", "xAI voice ID (e.g. eve) or a custom voice ID."),
                    .init(
                        "tts.xai.language", "xAI Language",
                        "Spoken language code (e.g. en, pt-BR) or \"auto\" for auto-detection."),
                    .init(
                        "tts.xai.speed", "xAI Playback Speed",
                        "Playback speed. 0.7 = slower, 1.0 = normal, 1.5 = faster."),
                    .init(
                        "tts.xai.auto_speech_tags", "xAI Auto Speech Tags",
                        "Let an LLM insert expressive audio tags ([laughing], [sighs]) into the script before synthesis."
                    ),
                    .init(
                        "tts.xai.optimize_streaming_latency", "xAI Streaming Latency Optimization",
                        "Latency vs. quality trade-off. 0 = best quality, 2 = lowest latency."),
                    .init(
                        "tts.xai.sample_rate", "xAI Sample Rate",
                        "Audio sample rate in Hz. Higher = better quality, larger files."),
                    .init("tts.xai.bit_rate", "xAI Bit Rate", "MP3 bitrate in bps. Only applies when codec is mp3."),
                    .init("tts.minimax.model", "MiniMax TTS Model", nil),
                    .init("tts.minimax.voice_id", "MiniMax Voice", nil),
                    .init("tts.mistral.model", "Mistral TTS Model", nil),
                    .init("tts.mistral.voice_id", "Mistral Voice", nil),
                    .init("tts.gemini.model", "Gemini TTS Model", nil),
                    .init("tts.gemini.voice", "Gemini Voice", nil),
                    .init("tts.neutts.model", "NeuTTS Model", nil),
                    .init("tts.neutts.device", "NeuTTS Device", "Local inference device for NeuTTS."),
                    .init("tts.kittentts.model", "KittenTTS Model", nil),
                    .init("tts.kittentts.voice", "KittenTTS Voice", nil),
                    .init("tts.piper.voice", "Piper Voice", nil),
                    .init("tts.deepinfra.model", "DeepInfra TTS Model", nil),
                    .init("tts.deepinfra.voice", "DeepInfra Voice", nil),
                ]),
        ],
        .updates: [
            Page(
                title: "Hermes update behavior",
                fields: [
                    .init(
                        "updates.non_interactive_local_changes", "In-App Update Local Changes",
                        "When Hermes updates itself from the app (no terminal prompt), keep local source edits (stash) or throw them away (discard). Terminal updates always ask."
                    )
                ])
        ],
        .advanced: [
            Page(
                title: "Agent limits",
                fields: [
                    .init(
                        "agent.max_turns", "Max Agent Steps",
                        "Upper bound for tool-calling turns before Hermes stops a run."),
                    .init("agent.api_max_retries", "API Retries", nil),
                    .init("agent.service_tier", "Service Tier", nil),
                ])
        ],
    ]

    /// Desktop `ENUM_OPTIONS`: suggestions for keys the schema types as free text.
    static let enumOptions: [String: [String]] = [
        "agent.image_input_mode": ["auto", "native", "text"],
        "approvals.mode": ["manual", "smart", "off"],
        "code_execution.mode": ["project", "strict"],
        "context.engine": ["compressor", "default", "custom"],
        "delegation.reasoning_effort": ["", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"],
        "stt.elevenlabs.model_id": ["scribe_v2", "scribe_v1"],
        "stt.local.model": ["tiny", "base", "small", "medium", "large-v3"],
        "stt.provider": ["local", "groq", "openai", "mistral", "xai", "elevenlabs"],
        "auxiliary.voice_chat.reasoning_effort": ["none", "minimal", "low", "medium", "high"],
        "voice.voice_chat_mode": ["chained", "gpt-live"],
        "voice.gpt_live.voice": [
            "marin", "cedar", "quartz", "ripple", "vesper", "willow", "stone", "gleam", "meridian", "bossa", "tempo",
            "beacon", "delta", "cinder",
        ],
        "tts.openai.voice": [
            "alloy", "ash", "ballad", "cedar", "coral", "echo", "fable", "marin", "nova", "onyx", "sage", "shimmer",
            "verse",
        ],
        "tts.edge.voice": [
            "en-US-AriaNeural", "en-US-JennyNeural", "en-US-AndrewNeural", "en-US-BrianNeural", "en-US-GuyNeural",
            "en-GB-SoniaNeural",
        ],
        "tts.gemini.model": ["gemini-2.5-flash-preview-tts", "gemini-2.5-pro-preview-tts"],
        "tts.gemini.voice": [
            "Zephyr", "Puck", "Charon", "Kore", "Fenrir", "Leda", "Orus", "Aoede", "Callirrhoe", "Autonoe", "Enceladus",
            "Iapetus", "Umbriel", "Algieba", "Despina", "Erinome", "Algenib", "Rasalgethi", "Laomedeia", "Achernar",
            "Alnilam", "Schedar", "Gacrux", "Pulcherrima", "Achird", "Zubenelgenubi", "Vindemiatrix", "Sadachbia",
            "Sadaltager", "Sulafat",
        ],
        "tts.xai.voice_id": ["eve"],
        "tts.minimax.model": ["speech-02-hd", "speech-02-turbo"],
        "tts.mistral.model": ["voxtral-mini-tts-2603"],
        "tts.kittentts.model": [
            "KittenML/kitten-tts-nano-0.8-int8", "KittenML/kitten-tts-micro-0.8-int8",
            "KittenML/kitten-tts-mini-0.8-int8",
        ],
        "tts.kittentts.voice": ["Jasper"],
        "tts.piper.voice": ["en_US-lessac-medium", "en_US-amy-medium", "en_US-ryan-high", "en_GB-alan-medium"],
        "tts.neutts.model": ["neuphonic/neutts-air-q4-gguf", "neuphonic/neutts-air-q8-gguf", "neuphonic/neutts-air"],
        "tts.provider": [
            "edge", "elevenlabs", "openai", "xai", "minimax", "mistral", "gemini", "neutts", "kittentts", "piper",
        ],
        "stt.openai.model": ["whisper-1", "gpt-4o-mini-transcribe", "gpt-4o-transcribe", "gpt-transcribe"],
        "stt.mistral.model": ["voxtral-mini-latest", "voxtral-mini-2602"],
        "tts.openai.model": ["gpt-4o-mini-tts", "tts-1", "tts-1-hd"],
        "tts.elevenlabs.model_id": [
            "eleven_v3", "eleven_ttv_v3", "eleven_multilingual_v2", "eleven_turbo_v2", "eleven_turbo_v2_5",
            "eleven_flash_v2", "eleven_flash_v2_5",
        ],
        "tts.neutts.device": ["cpu", "cuda", "mps"],
        "updates.non_interactive_local_changes": ["stash", "discard"],
    ]

    static let builtinPersonalities: [String] = [
        "helpful", "concise", "technical", "creative", "teacher", "kawaii", "catgirl", "pirate", "shakespeare",
        "surfer", "noir", "uwu", "philosopher", "hype",
    ]
}

/// Loads the selected profile's config and schema from its gateway and saves one
/// field at a time as a partial `PUT /api/config` (the server deep-merges it).
@MainActor
final class HermesConfigEditor: ObservableObject {
    enum LoadState: Equatable {
        case idle, loading, ready
        case failed(String)
    }

    @Published private(set) var state: LoadState = .idle
    @Published private(set) var config: [String: Any] = [:]
    @Published private(set) var schema: [String: [String: Any]] = [:]
    @Published private(set) var savingKeys: Set<String> = []
    @Published private(set) var errors: [String: String] = [:]

    private let rpc: () -> HermesControlRPC?
    private let profile: () -> String?
    private struct Binding: Equatable {
        let client: ObjectIdentifier
        let profile: String?

        func path(_ route: String) -> String {
            guard let profile, !profile.isEmpty else { return route }
            var components = URLComponents()
            components.queryItems = [URLQueryItem(name: "profile", value: profile)]
            return route + "?" + (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        }
    }
    private var loadedClient: Binding?
    private var loadingClient: Binding?
    private var loadGeneration = UUID()
    private var editGeneration = UUID()
    /// Called after Hermes accepts a write, so views that project the same
    /// file (e.g. Runtime's max turns / terminal timeout) can re-read it.
    var onSaved: (() -> Void)?

    init(profile: @escaping () -> String? = { nil }, rpc: @escaping () -> HermesControlRPC?) {
        self.profile = profile
        self.rpc = rpc
    }

    func loadIfNeeded() async {
        guard let rpc = rpc() else {
            await load()
            return
        }
        if state == .ready, loadedClient == Binding(client: ObjectIdentifier(rpc), profile: profile()) { return }
        await load(forceSchema: false)
    }

    func load(forceSchema: Bool = true) async {
        // Reloads on every call so edits made elsewhere (CLI, Desktop) show up,
        // but never over a pending write and without flashing the spinner.
        guard let rpc = rpc() else {
            state = .failed("Hermes is not connected.")
            return
        }
        let client = Binding(client: ObjectIdentifier(rpc), profile: profile())
        let rebound = loadedClient != client
        guard rebound || savingKeys.isEmpty, loadingClient != client else { return }
        let generation = UUID()
        loadGeneration = generation
        loadingClient = client
        defer { if loadGeneration == generation { loadingClient = nil } }
        if rebound {
            editGeneration = UUID()
            loadedClient = nil
            savingKeys = []
            errors = [:]
            state = .loading
            config = [:]
            schema = [:]
        }
        if state != .ready { state = .loading }
        do {
            let schemaJSON = forceSchema || rebound ? try await rpc.fetchHTTP(client.path("/api/config/schema")) : nil
            let configJSON = try await rpc.fetchHTTP(client.path("/api/config"))
            guard generation == loadGeneration, self.rpc().map(ObjectIdentifier.init) == client.client,
                profile() == client.profile,
                savingKeys.isEmpty
            else { return }
            if let schemaJSON {
                guard let next = schemaJSON["fields"] as? [String: [String: Any]] else {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                if !NSDictionary(dictionary: schema).isEqual(to: next) { schema = next }
            }
            if !NSDictionary(dictionary: config).isEqual(to: configJSON) { config = configJSON }
            loadedClient = client
            if state != .ready { state = .ready }
        } catch {
            guard generation == loadGeneration, self.rpc().map(ObjectIdentifier.init) == client.client,
                profile() == client.profile
            else { return }
            state = .failed(HermesDiagnosticsService.safeSummary(error.localizedDescription))
        }
    }

    func value(_ key: String) -> Any? {
        Self.nested(config, key)
    }

    /// Schema type, inferred from the value for config-only keys like `stt.provider`.
    func type(of key: String) -> String {
        if let type = schema[key]?["type"] as? String { return type }
        switch value(key) {
        case is Bool: return "boolean"
        case is NSNumber: return "number"
        case is [Any]: return "list"
        default: return "string"
        }
    }

    func options(for key: String) -> [String]? {
        // The gateway discovers installed plugins per profile. Local suggestions
        // are only for older schemas that offer no choices of their own.
        let advertised = schema[key]?["options"] as? [String]
        var options = advertised ?? HermesConfigCatalog.enumOptions[key]
        if key == "display.personality" {
            let custom = (value("agent.personalities") as? [String: Any]).map { Array($0.keys).sorted() } ?? []
            options = [""] + (advertised ?? HermesConfigCatalog.builtinPersonalities) + custom
        }
        guard var options else { return nil }
        if schema[key]?["clearable"] as? Bool == true { options.insert("", at: 0) }
        if let current = value(key) as? String, !current.isEmpty, !options.contains(current) {
            options.append(current)
        }
        var seen = Set<String>()
        return options.filter { seen.insert($0).inserted }
    }

    /// Desktop `voiceFieldVisible`: provider-specific TTS/STT fields only show
    /// for the selected provider (STT ones only while STT is enabled).
    func isVisible(_ key: String) -> Bool {
        // Fresh profiles may have transcription enabled without a provider.
        if key == "stt.provider", schema["stt.enabled"] != nil || value("stt.enabled") != nil { return true }
        guard schema[key] != nil || value(key) != nil else { return false }
        let parts = key.split(separator: ".")
        if key == "voice.greeting" || (parts.count == 3 && parts[0] == "voice" && parts[1].hasSuffix("_live")) {
            let mode = value("voice.voice_chat_mode") as? String ?? "auto"
            if key == "voice.greeting" { return mode != "chained" }
            let engine = parts[1].replacingOccurrences(of: "_", with: "-")
            return mode == engine || (mode == "auto" && engine != "elevenlabs-live")
        }
        guard parts.count >= 3, parts[0] == "tts" || parts[0] == "stt" else { return true }
        let domain = String(parts[0])
        if domain == "stt", (value("stt.enabled") as? Bool) != true { return false }
        let selected = (value("\(domain).provider") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        // Nous proxies OpenAI audio, but not the realtime socket.
        if selected == "nous" { return parts[1] == "openai" && key != "stt.openai.streaming_model" }
        let fallback = domain == "tts" ? "edge" : "local"
        return parts[1] == (selected.isEmpty ? fallback : selected)
    }

    func set(_ key: String, _ newValue: Any) {
        guard let rpc = rpc() else {
            errors[key] = "Hermes is not connected."
            return
        }
        let binding = Binding(client: ObjectIdentifier(rpc), profile: profile())
        guard state == .ready, loadedClient == binding, !savingKeys.contains(key), isVisible(key) else { return }
        let editGeneration = editGeneration
        // A refresh that began before this edit must not overwrite its receipt.
        loadGeneration = UUID()
        loadingClient = nil
        savingKeys.insert(key)
        errors[key] = nil
        Task {
            do {
                let result = try await rpc.sendHTTP(
                    "PUT", path: binding.path("/api/config"), body: ["config": Self.setting([:], key, newValue)])
                guard result["ok"] as? Bool == true else { throw HermesGateway.GatewayError.malformedResponse }
                guard self.editGeneration == editGeneration, self.rpc().map(ObjectIdentifier.init) == binding.client,
                    profile() == binding.profile
                else { return }
                config = Self.setting(config, key, newValue)
                onSaved?()
            } catch {
                guard self.editGeneration == editGeneration, self.rpc().map(ObjectIdentifier.init) == binding.client,
                    profile() == binding.profile
                else { return }
                errors[key] = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
            savingKeys.remove(key)
        }
    }

    nonisolated static func nested(_ root: [String: Any], _ key: String) -> Any? {
        var current: Any? = root
        for part in key.split(separator: ".") {
            current = (current as? [String: Any])?[String(part)]
        }
        return current is NSNull ? nil : current
    }

    nonisolated static func setting(_ root: [String: Any], _ key: String, _ value: Any) -> [String: Any] {
        let parts = key.split(separator: ".").map(String.init)
        guard let head = parts.first else { return root }
        var copy = root
        if parts.count == 1 {
            copy[head] = value
        } else {
            copy[head] = setting(root[head] as? [String: Any] ?? [:], parts.dropFirst().joined(separator: "."), value)
        }
        return copy
    }
}

struct HermesConfigCategoryView: View {
    @ObservedObject var editor: HermesConfigEditor
    let category: SettingsCategory

    var body: some View {
        let pages = HermesConfigCatalog.pages[category] ?? []
        if !pages.isEmpty {
            VStack(alignment: .leading, spacing: 17) {
                switch editor.state {
                case .idle, .loading:
                    HStack(spacing: 7) {
                        DockLoadingIndicator().controlSize(.small)
                        Text("READING HERMES CONFIG…").dockFont(.body).tracking(0.6).foregroundStyle(
                            Color.dockSecondaryText)
                    }
                case .failed(let message):
                    SettingsSection(title: "Hermes config unavailable", subtitle: "", tint: .dockWarning) {
                        Text(message).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                        DockAsyncButton("Retry") { await editor.load() }
                            .buttonStyle(.dockCompact)
                            .dockFont(.body, weight: .semibold)
                            .foregroundStyle(Color.dockAccent)
                    }
                case .ready:
                    let visible = pages.compactMap { page -> HermesConfigCatalog.Page? in
                        let fields = page.fields.filter { editor.isVisible($0.key) }
                        return fields.isEmpty ? nil : .init(title: page.title, fields: fields)
                    }
                    if visible.isEmpty {
                        DockEmptyState(
                            title: "Shared settings unavailable",
                            detail: "This gateway did not report any settings for this category.")
                    }
                    ForEach(visible, id: \.title) { page in
                        SettingsSection(title: page.title, subtitle: "", tint: .dockAccent) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(page.fields.enumerated()), id: \.element) { index, field in
                                    if index > 0 { Divider().overlay(Color.dockBorderLight) }
                                    HermesConfigFieldRow(editor: editor, field: field)
                                        .disabled(editor.savingKeys.contains(field.key))
                                }
                            }
                            .dockPadding(.vertical, -8)
                        }
                    }
                }
            }
            .task { await editor.loadIfNeeded() }
        }
    }
}

private struct HermesConfigFieldRow: View {
    @ObservedObject var editor: HermesConfigEditor
    let field: HermesConfigCatalog.Field

    @State private var draft = ""
    @State private var listDraft = ""

    private var key: String { field.key }
    private var title: String {
        field.label ?? (editor.schema[key]?["description"] as? String) ?? key
    }
    private var detail: String {
        [field.detail, editor.errors[key]].compactMap { $0 }.joined(separator: "\n")
    }

    var body: some View {
        switch editor.type(of: key) {
        case "list":
            VStack(alignment: .leading, spacing: 6) {
                SettingsPreferenceRow(title: title, detail: detail) {
                    if editor.savingKeys.contains(key) {
                        DockLoadingIndicator().controlSize(.small)
                    } else if listDraft != listText {
                        Button("Save") { editor.set(key, listItems(listDraft)) }
                            .buttonStyle(.dockCompact)
                            .dockFont(.body, weight: .semibold)
                            .foregroundStyle(Color.dockAccent)
                    }
                }
                TextEditor(text: $listDraft)
                    .dockFont(.body, weight: .regular, design: .monospaced)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 54, maxHeight: 120)
                    .dockPadding(6)
                    .background(
                        RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous).dockSurfaceFill(
                            Color.dockControlSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous).stroke(
                            Color.dockBorder, lineWidth: 0.5)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
                    .dockPadding(.bottom, 10)
            }
            .onAppear { listDraft = listText }
            .onChange(of: listText) { _, text in listDraft = text }
        default:
            SettingsPreferenceRow(title: title, detail: detail) {
                HStack(spacing: 8) {
                    if editor.savingKeys.contains(key) { DockLoadingIndicator().controlSize(.small) }
                    control
                }
            }
        }
    }

    @ViewBuilder
    private var control: some View {
        if editor.type(of: key) == "boolean" {
            SettingsPreferenceSwitch(
                isOn: Binding(
                    get: { editor.value(key) as? Bool ?? false },
                    set: { editor.set(key, $0) }
                )
            )
        } else if let options = editor.options(for: key), !options.isEmpty {
            DockMenuPicker(
                title: stringValue.isEmpty ? "Default" : stringValue,
                selection: Binding(
                    get: { stringValue },
                    set: { editor.set(key, $0) }
                ),
                leading: providerLeading(stringValue)
            ) {
                if !options.contains(stringValue) {
                    DockMenuOption(
                        stringValue.isEmpty ? "Default" : stringValue, value: stringValue,
                        leading: providerLeading(stringValue))
                }
                ForEach(options, id: \.self) { option in
                    DockMenuOption(
                        option.isEmpty ? "Default" : option, value: option, leading: providerLeading(option))
                }
            }
            .controlSize(.small)
        } else if key == "terminal.backend" || editor.type(of: key) == "select" {
            Text(stringValue.isEmpty ? "Choices unavailable" : stringValue)
                .foregroundStyle(Color.dockSecondaryText)
        } else {
            HStack(spacing: 4) {
                providerLeading(draft)
                TextField(editor.type(of: key) == "number" ? "0" : "Default", text: $draft)
                    .textFieldStyle(.dockGlass)
                    .multilineTextAlignment(editor.type(of: key) == "number" ? .trailing : .leading)
                    .frame(width: editor.type(of: key) == "number" ? 90 : 220)
                    .onAppear { draft = stringValue }
                    .onChange(of: stringValue) { _, value in draft = value }
                    .onSubmit(commitDraft)
            }
        }
    }

    private func providerLeading(_ value: String) -> AnyView? {
        guard key.hasSuffix(".provider"), !["", "auto", "none"].contains(value.lowercased()) else { return nil }
        return ProviderLabel.leadingIcon(value)
    }

    private var stringValue: String {
        switch editor.value(key) {
        case let number as NSNumber: return number.stringValue
        case let text as String: return text
        default: return ""
        }
    }

    private var listText: String {
        (editor.value(key) as? [Any] ?? []).map { "\($0)" }.joined(separator: "\n")
    }

    private func listItems(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func commitDraft() {
        guard draft != stringValue else { return }
        guard editor.type(of: key) == "number" else {
            editor.set(key, draft)
            return
        }
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        if let int = Int(trimmed) {
            editor.set(key, int)
        } else if let double = Double(trimmed) {
            editor.set(key, double)
        } else {
            draft = stringValue
        }
    }
}
