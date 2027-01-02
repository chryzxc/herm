import Foundation

/// Distance-driven gait: slowing down travel also slows the steps. No second timer.
/// `amount` (0...1) follows walking speed so starts and stops blend into the idle pose.
struct OfficePreviewWalkPose {
    static let strideLength: Float = 0.95
    let legAngle: Float
    let leftLift: Float
    let rightLift: Float
    let bounce: Float
    let sway: Float
    let footTravel: Float
    let armAngle: Float
    let armLead: Float
    let leftReach: Float
    let rightReach: Float
    let lean: Float
    let twist: Float
    let headBob: Float
    let gaze: Float
    let headRoll: Float

    init(distance: Float, amount: Float = 1, acceleration: Float = 0, look: Float = 0, seed: UInt64 = 0) {
        let amount = min(1, max(0, amount))
        // A springy march or an easy ramble, with the same footfall timing and route.
        let spring = Float(seed % 11) / 10
        let bank = look * amount
        // Push off from the waist and pull back when braking. Fade the effort at a standstill.
        let drive = min(1, max(-1, acceleration / 2.2)) * min(1, amount * 4)
        let phase = max(0, distance).truncatingRemainder(dividingBy: Self.strideLength) / Self.strideLength * 2 * .pi
        let swing = sin(phase)
        // A slightly sharpened swing keeps feet planted longer at each extreme.
        let planted = swing * (1.25 - 0.25 * swing * swing)
        legAngle = planted * 0.50 * amount
        leftLift = max(0, swing) * 0.085 * amount
        rightLift = max(0, -swing) * 0.085 * amount
        let beat = 1 - 2 * swing * swing
        bounce = (1 - beat) * (0.014 + 0.006 * spring) * amount
        sway = swing * (0.065 - 0.03 * spring) * amount - bank * 0.16
        footTravel = swing * 0.075 * amount
        armAngle = -planted * (0.48 + 0.28 * spring) * amount
        // The outside arm opens for balance. Both hands come forward to catch a stop.
        armLead = drive * 0.28
        let reach = 0.08 + max(0, -drive) * 0.22
        leftReach = -reach - max(0, bank) * 0.52
        rightReach = reach + max(0, -bank) * 0.52
        lean = 0.07 * amount + drive * 0.17
        twist = swing * 0.07 * amount
        headBob = -beat * 0.035 * amount
        gaze = look * 0.72 - twist * 0.6
        headRoll = -sway * 0.68
    }
}

struct OfficePreviewCameraInput: Equatable, Sendable {
    var right: Float = 0
    var forward: Float = 0
    var orbit: Float = 0
    var tilt: Float = 0
    var zoom: Float = 0
    var fast = false
    var isActive: Bool { right != 0 || forward != 0 || orbit != 0 || tilt != 0 || zoom != 0 }
}

struct OfficePreviewCameraState: Equatable, Sendable {
    static let target = SIMD3<Float>(0, 0.55, 0)
    static let defaultAzimuth: Float = .pi * 8 / 180
    static let defaultElevation: Float = .pi * 57 / 180
    static let defaultDistance: Float = 17
    static let elevationRange = (min: Float.pi * 12 / 180, max: Float.pi * 82 / 180)
    static let distanceRange = (min: Float(3), max: Float(48))
    static let panXRange: ClosedRange<Float> = -5.5...11.5
    static let panZRange: ClosedRange<Float> = -4...9

    var azimuth: Float = Self.defaultAzimuth
    var elevation: Float = Self.defaultElevation
    var distance: Float = Self.defaultDistance
    var orbitTarget = Self.target

    var position: SIMD3<Float> {
        let horizontal = cos(elevation) * distance
        return orbitTarget
            + SIMD3<Float>(sin(azimuth) * horizontal, sin(elevation) * distance, cos(azimuth) * horizontal)
    }

    mutating func applyDrag(deltaX: CGFloat, deltaY: CGFloat) {
        // Horizontal orbit is deliberately unbounded: a management-sim camera
        // must let people inspect the whole room, not just its front 180°.
        azimuth = wrappedAngle(azimuth + Float(deltaX) * 0.008)
        elevation = clamped(elevation - Float(deltaY) * 0.008, to: Self.elevationRange)
    }

    mutating func applyGroundPan(
        deltaX: CGFloat, deltaY: CGFloat, xRange: ClosedRange<Float> = Self.panXRange,
        zRange: ClosedRange<Float> = Self.panZRange
    ) {
        let speed = max(0.012, distance * 0.00115)
        let right = SIMD3<Float>(cos(azimuth), 0, -sin(azimuth))
        let forward = SIMD3<Float>(-sin(azimuth), 0, -cos(azimuth))
        // Grab-and-drag follows the pointer in either AppKit vertical convention
        // after the view supplies a positive-up delta. Compensate for foreshortening.
        orbitTarget += right * -Float(deltaX) * speed - forward * Float(deltaY) * speed / max(0.3, sin(elevation))
        orbitTarget.x = clamped(orbitTarget.x, to: (xRange.lowerBound, xRange.upperBound))
        orbitTarget.z = clamped(orbitTarget.z, to: (zRange.lowerBound, zRange.upperBound))
    }

    mutating func applyZoom(delta: CGFloat, maximumDistance: Float = Self.distanceRange.max) {
        let exponent = max(-20, min(20, -Float(delta) * 0.008))
        distance = min(maximumDistance, max(Self.distanceRange.min, distance * exp(exponent)))
    }

    /// Frame-time based controls preserve speed across refresh rates. Diagonal
    /// movement is normalized and always relative to the current camera heading.
    mutating func advance(
        input: OfficePreviewCameraInput, delta: TimeInterval,
        xRange: ClosedRange<Float> = Self.panXRange,
        zRange: ClosedRange<Float> = Self.panZRange,
        maximumDistance: Float = Self.distanceRange.max
    ) {
        let dt = Float(min(0.05, max(0, delta)))
        let boost: Float = input.fast ? 2.5 : 1
        azimuth = wrappedAngle(azimuth + input.orbit * dt * 1.3)
        elevation = clamped(elevation + input.tilt * dt * 0.8, to: Self.elevationRange)
        let length = max(1, sqrt(input.right * input.right + input.forward * input.forward))
        let right = SIMD3<Float>(cos(azimuth), 0, -sin(azimuth))
        let forward = SIMD3<Float>(-sin(azimuth), 0, -cos(azimuth))
        let speed = max(2, distance * 0.4) * boost
        orbitTarget += (right * input.right + forward * input.forward) / length * speed * dt
        orbitTarget.x = clamped(orbitTarget.x, to: (xRange.lowerBound, xRange.upperBound))
        orbitTarget.z = clamped(orbitTarget.z, to: (zRange.lowerBound, zRange.upperBound))
        if input.zoom != 0 {
            applyZoom(delta: CGFloat(input.zoom * dt * 100 * boost), maximumDistance: maximumDistance)
        }
    }

    mutating func easeZoom(toward target: Float, delta: TimeInterval) {
        let amount = 1 - exp(-Float(max(0, min(0.05, delta))) * 18)
        distance += (target - distance) * amount
    }

    mutating func reset() {
        orbitTarget = Self.target
        azimuth = Self.defaultAzimuth
        elevation = Self.defaultElevation
        distance = Self.defaultDistance
    }

    private func clamped(_ value: Float, to range: (min: Float, max: Float)) -> Float {
        min(range.max, max(range.min, value))
    }

    private func wrappedAngle(_ value: Float) -> Float {
        let fullTurn = 2 * Float.pi
        let remainder = value.truncatingRemainder(dividingBy: fullTurn)
        return remainder < 0 ? remainder + fullTurn : remainder
    }
}

enum OfficePreviewLocation: String, CaseIterable, Sendable {
    case kanbanBoard = "Kanban board"
    case desk = "Assigned desk"
    case reviewTable = "Review table"
    case waitingArea = "Help point"
    case lounge = "Garden patio"
    case library = "Library"
    case qaLab = "QA Lab"
    case securityOps = "Security Ops"
    case serverRoom = "Server Room"
    case designStudio = "Design Studio"
    case assemblyBay = "Assembly Bay"
    case missionWall = "Mission Control wall"

    /// Rooms entered only for a running task's work kind. They exist only in
    /// the authored office; a full or missing room falls back to the desk.
    static let workZones: [OfficePreviewLocation] = [
        .library, .qaLab, .securityOps, .serverRoom, .designStudio, .assemblyBay, .missionWall,
    ]
    var isWorkZone: Bool { Self.workZones.contains(self) }
}

enum OfficePreviewPhase: String, Sendable {
    case planning = "Reading task cards"
    case implementing = "Typing"
    case testing = "Checking results"
    case reading = "Reading at desk"
    case reviewing = "Reviewing"
    case waiting = "Waiting for help"
    case resting = "Taking a break outside"

    var isSeated: Bool {
        switch self {
        case .implementing, .testing, .reading, .reviewing, .resting, .waiting: true
        default: false
        }
    }
}

enum OfficePreviewLane: String, CaseIterable, Sendable {
    case triage, todo, ready, running, review, scheduled, blocked, done, unknown

    init(_ raw: String) {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "triage": self = .triage
        case "todo": self = .todo
        case "ready": self = .ready
        case "running", "active", "working", "in_progress", "in-progress", "inprogress": self = .running
        case "review", "waiting", "pending": self = .review
        case "scheduled": self = .scheduled
        case "blocked", "failed", "error": self = .blocked
        case "done", "completed", "complete", "archived": self = .done
        default: self = .unknown
        }
    }

    var rank: Int {
        switch self {
        case .running: 0
        case .review: 1
        case .blocked: 2
        case .ready: 3
        case .triage: 4
        case .todo, .scheduled: 5
        case .unknown: 6
        case .done: 7
        }
    }

    var location: OfficePreviewLocation {
        switch self {
        case .running: .desk
        case .review: .reviewTable
        case .blocked: .desk
        case .triage, .ready: .kanbanBoard
        default: .lounge
        }
    }
}

struct OfficePreviewTaskData: Identifiable, Equatable, Sendable {
    let id: String
    let boardSlug: String?
    let title: String
    let status: String
    let detail: String?
    let priority: String?
    let assignee: String?
    let currentStepKey: String?
    let latestEventKind: String?
    let latestEventNote: String?
    let latestEventAt: Date?
    let startedAt: Date?
    let skills: [String]
    let workflowTemplateID: String?
    let tenant: String?
    let lane: OfficePreviewLane
    var work: OfficeWorkClassification { OfficeWorkClassifier.classify(self) }

    init(_ task: KanbanTaskSummary) {
        id = task.id
        boardSlug = task.boardSlug
        title = task.title
        status = task.status
        lane = OfficePreviewLane(task.status)
        detail = task.detail
        priority = task.priority
        assignee = task.assignee
        currentStepKey = task.currentStepKey
        latestEventKind = task.latestEventKind
        latestEventNote = task.latestEventNote
        latestEventAt = task.latestEventAt
        startedAt = task.startedAt
        skills = task.skills
        workflowTemplateID = task.workflowTemplateID
        tenant = task.tenant
    }

    var phase: OfficePreviewPhase {
        switch lane {
        case .running: return work.kind.phase
        case .review: return .reviewing
        case .blocked: return .waiting
        case .triage, .ready: return .planning
        default: return .resting
        }
    }
}

struct OfficeMainSession: Equatable, Sendable, Identifiable {
    struct Activity: Equatable, Sendable, Identifiable {
        let id: String
        let name: String
        let timestamp: Date
    }
    let id: String
    let title: String
    let state: String
    let isCurrent: Bool
    let activities: [Activity]
    var lane: OfficePreviewLane { Self.lane(for: state) }

    static func lane(for state: String) -> OfficePreviewLane {
        if SessionAttentionPolicy.reported(state) != nil { return .blocked }
        return switch state.lowercased() {
        case "idle", "completed", "done": .done
        case "working", "running", "active", "busy", "streaming": .running
        case "failed", "error": .blocked
        default: .unknown
        }
    }
}

struct OfficePreviewAgentPresentation: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let tasks: [OfficePreviewTaskData]
    var mainSession: OfficeMainSession? = nil
    var liveWork: BotLiveWork? = nil
    var reportedWork: [BotLiveWork] = []
    var gatewayID: String?
    var gatewayName: String?
    var gatewayIcon: Ph?
    var displayName: String { gatewayName.map { "\(name) · \($0)" } ?? name }
    var ownsMainOffice = false
    var kanbanCurrent = true
    var avatarID: String? = nil
    var faceID: String { avatarID ?? id }
    /// Settled work kind from `OfficePreviewSimulation`; nil means unsmoothed.
    var settledWork: OfficeWorkClassification? = nil
    var activityLane: OfficePreviewLane? {
        if let liveWork { return liveWork.status == .blocked ? .blocked : .running }
        return mainSession?.lane ?? taskData?.lane
    }
    func isActivityCurrent(kanbanCurrent: Bool) -> Bool {
        if liveWork != nil { return true }
        return mainSession.map { $0.lane != .unknown } ?? (kanbanCurrent && self.kanbanCurrent)
    }
    var isAtWork: Bool {
        activityLane == .running || reportedWork.contains { $0.status == .working }
            || (kanbanCurrent && tasks.contains { $0.lane == .running })
    }
    var taskData: OfficePreviewTaskData? { tasks.first }
    var phase: OfficePreviewPhase {
        if isAtWork { return .implementing }
        if liveWork != nil { return activityLane == .blocked ? .waiting : .implementing }
        if let mainSession {
            return mainSession.lane == .running ? .implementing : mainSession.lane == .done ? .resting : .waiting
        }
        return taskData?.phase ?? .resting
    }
    /// The running work kind and its evidence; nil when no work is in progress.
    var work: OfficeWorkClassification? {
        if let mainSession { return activityLane == .running ? OfficeWorkClassifier.classify(mainSession) : nil }
        if liveWork != nil { return nil }
        guard let taskData, taskData.lane == .running else { return nil }
        return settledWork ?? taskData.work
    }
    var location: OfficePreviewLocation {
        if isAtWork || liveWork != nil { return .desk }
        if let mainSession { return mainSession.lane == .done ? .lounge : .desk }
        return taskData?.lane.location ?? .lounge
    }
    var hasNoPendingTasks: Bool { liveWork == nil && mainSession == nil && tasks.allSatisfy { $0.lane == .done } }
    var canWander: Bool {
        liveWork == nil
            && (mainSession.map { $0.lane == .done }
                ?? tasks.allSatisfy { [.todo, .scheduled, .done].contains($0.lane) })
    }
    var availabilityLabel: String {
        if liveWork != nil { return monitorStatus }
        if let mainSession { return "Orchestrator · \(mainSession.state.replacingOccurrences(of: "_", with: " "))" }
        if hasNoPendingTasks { return "No pending Kanban tasks" }
        if tasks.contains(where: { $0.lane == .running }) { return "Working" }
        if tasks.contains(where: { $0.lane == .blocked || $0.lane == .unknown }) { return "Needs attention" }
        return "Assigned work · \(tasks.filter { $0.lane != .done }.count) pending"
    }
    var activitySymbol: Ph {
        if liveWork != nil { return activityLane == .blocked ? .warningCircle : .desktop }
        if let mainSession {
            switch mainSession.lane {
            case .running: return .desktop
            case .blocked: return .warningCircle
            case .done: return .chat
            default: return .question
            }
        }
        if hasNoPendingTasks { return .diamond }
        switch taskData?.lane {
        case .running: return work?.kind.symbol ?? .desktop
        case .review: return .eye
        case .blocked: return .warningCircle
        case .scheduled: return .clock
        case .triage, .unknown: return .question
        case .ready: return .play
        default: return .listBullets
        }
    }
    var monitorTitle: String {
        if let liveWork { return liveWork.title ?? "No reported activity details" }
        return mainSession?.title ?? taskData?.title ?? "No assigned Kanban task"
    }
    var monitorStatus: String {
        if liveWork != nil { return activityLane == .blocked ? "Blocked" : "Working" }
        if let mainSession { return mainSession.state.replacingOccurrences(of: "_", with: " ").capitalized }
        guard let taskData else { return "No assigned task" }
        return taskData.lane == .unknown ? "Unknown status" : taskData.lane.rawValue.capitalized
    }
    var monitorDetail: String? {
        if let detail = liveWork?.detail { return detail }
        if let mainSession { return mainSession.activities.max(by: { $0.timestamp < $1.timestamp })?.name }
        guard liveWork == nil, let task = taskData, task.lane == .running else { return nil }
        return [task.currentStepKey, task.latestEventNote].compactMap {
            $0?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .first { !$0.isEmpty }?.replacingOccurrences(of: "_", with: " ")
    }
    var bubbleText: String {
        guard let taskData else { return "No assigned task" }
        if taskData.lane == .blocked { return "Blocked" }
        if taskData.lane == .unknown { return "Unknown status" }
        return "\(monitorStatus) · \(String(taskData.title.prefix(42)))"
    }
    // FNV-1a is deterministic across launches; Swift Hasher deliberately is not.
    var identitySeed: UInt64 {
        id.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
    var identityHue: Double { mainSession == nil ? Double(identitySeed % 360) / 360 : 0.56 }
}

/// The frame driver needs only these inputs from the roster. Resolve task lists
/// and the identity hash once per update, independently of the display rate.
struct OfficeAvatarMotion {
    let id: String
    let identitySeed: UInt64
    let status: OfficeAgentStatus
    let phase: OfficePreviewPhase
    let location: OfficePreviewLocation
    let canWander: Bool

    init(_ agent: OfficePreviewAgentPresentation, isDataCurrent: Bool) {
        id = agent.id
        identitySeed = agent.identitySeed
        status = OfficeAgentStatus(agent: agent, isDataCurrent: isDataCurrent)
        phase = agent.phase
        location = agent.location
        canWander = agent.canWander
    }
}

enum OfficePreviewResolver {
    static func ordered(_ tasks: [OfficePreviewTaskData]) -> [OfficePreviewTaskData] {
        tasks.sorted {
            if $0.lane.rank != $1.lane.rank { return $0.lane.rank < $1.lane.rank }
            if $0.latestEventAt != $1.latestEventAt {
                return ($0.latestEventAt ?? .distantPast) > ($1.latestEventAt ?? .distantPast)
            }
            if $0.startedAt != $1.startedAt { return ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
            if $0.title != $1.title { return $0.title < $1.title }
            return $0.id < $1.id
        }
    }

    static func agents(bots: [BotSummary], tasks: [KanbanTaskSummary], includeDefault: Bool = false)
        -> [OfficePreviewAgentPresentation]
    {
        agents(
            bots: bots, assignments: assignments(tasks.map(OfficePreviewTaskData.init)), includeDefault: includeDefault)
    }

    static func assignments(_ tasks: [OfficePreviewTaskData]) -> [String: [OfficePreviewTaskData]] {
        Dictionary(grouping: tasks, by: { $0.assignee ?? "" }).mapValues(ordered)
    }

    static func agents(bots: [BotSummary], assignments: [String: [OfficePreviewTaskData]], includeDefault: Bool)
        -> [OfficePreviewAgentPresentation]
    {
        var seen = Set<String>()
        // The office is a roster view: hidden profiles remain intentionally
        // absent from selectors but keep their physical desk here.
        return bots.filter { (includeDefault || !$0.isDefault) && seen.insert($0.id).inserted }.sorted { $0.id < $1.id }
            .map {
                OfficePreviewAgentPresentation(id: $0.id, name: $0.name, tasks: assignments[$0.id] ?? [])
            }
    }

    static func board(tasks: [KanbanTaskSummary]) -> [OfficePreviewBoardLane] {
        board(rows: tasks.map(OfficePreviewTaskData.init))
    }

    static func board(rows: [OfficePreviewTaskData]) -> [OfficePreviewBoardLane] {
        let grouped = Dictionary(grouping: rows, by: \.lane)
        return OfficePreviewLane.allCases.filter { $0 != .unknown || grouped[$0] != nil }.map {
            OfficePreviewBoardLane(lane: $0, tasks: ordered(grouped[$0] ?? []))
        }
    }
}

struct OfficePreviewBoardLane: Identifiable, Equatable {
    let lane: OfficePreviewLane
    let tasks: [OfficePreviewTaskData]
    var id: String { lane.rawValue }
}

/// Presentation only. Incoming canonical snapshots are the sole semantic clock.
@MainActor
final class OfficePreviewSimulation: ObservableObject {
    @Published private(set) var agents: [OfficePreviewAgentPresentation] = []
    @Published private(set) var board: [OfficePreviewBoardLane] = []
    private var stabilizer = OfficeWorkStabilizer()
    // Keep the last immutable input snapshot so streaming activity can reuse both sorted indexes.
    private var lastTasks: [KanbanTaskSummary]?
    private var assignments: [String: [OfficePreviewTaskData]] = [:]

    init(
        bots: [BotSummary] = [], tasks: [KanbanTaskSummary] = [], sessions: [OfficeMainSession] = [],
        liveWork: [BotLiveWork] = [], botActivity: BotActivityBoard = BotActivityBoard(), kanbanCurrent: Bool = true
    ) {
        update(
            bots: bots, tasks: tasks, sessions: sessions, liveWork: liveWork, botActivity: botActivity,
            kanbanCurrent: kanbanCurrent)
    }

    func update(
        bots: [BotSummary], tasks: [KanbanTaskSummary], sessions: [OfficeMainSession] = [],
        liveWork: [BotLiveWork] = [], botActivity: BotActivityBoard = BotActivityBoard(), kanbanCurrent: Bool = true,
        now: Date = Date()
    ) {
        if lastTasks != tasks {
            lastTasks = tasks
            let rows = tasks.map(OfficePreviewTaskData.init)
            assignments = OfficePreviewResolver.assignments(rows)
            let lanes = OfficePreviewResolver.board(rows: rows)
            if lanes != board { board = lanes }
        }
        var next = Self.presentations(
            bots: bots, assignments: assignments, sessions: sessions, liveWork: liveWork,
            botActivity: botActivity, kanbanCurrent: kanbanCurrent)
        var keys = Set<String>()
        for index in next.indices {
            guard let task = next[index].taskData else { continue }
            let key = "\(next[index].id)|\(task.boardSlug ?? "")|\(task.id)"
            keys.insert(key)
            next[index].settledWork = stabilizer.stabilize(key: key, lane: task.lane, proposed: task.work, now: now)
        }
        stabilizer.retain(keys: keys)
        if next != agents { agents = next }
    }

    static func presentations(
        bots: [BotSummary], tasks: [KanbanTaskSummary], sessions: [OfficeMainSession] = [],
        liveWork: [BotLiveWork], botActivity: BotActivityBoard, kanbanCurrent: Bool
    ) -> [OfficePreviewAgentPresentation] {
        presentations(
            bots: bots, assignments: OfficePreviewResolver.assignments(tasks.map(OfficePreviewTaskData.init)),
            sessions: sessions, liveWork: liveWork, botActivity: botActivity, kanbanCurrent: kanbanCurrent)
    }

    private static func presentations(
        bots: [BotSummary], assignments: [String: [OfficePreviewTaskData]], sessions: [OfficeMainSession],
        liveWork: [BotLiveWork], botActivity: BotActivityBoard, kanbanCurrent: Bool
    ) -> [OfficePreviewAgentPresentation] {
        var seen = Set<String>()
        // The default bot's current name; users can rename it in Hermes.
        let defaultBot = bots.first(where: \.isDefault)
        let defaultProfileID = defaultBot?.id ?? "default"
        var workByBot = Dictionary(grouping: liveWork, by: \.profileID)
        let main = sessions.filter { seen.insert($0.id).inserted }.sorted { $0.id < $1.id }
        var unrostered: [OfficePreviewAgentPresentation] = []
        for session in main {
            let matching = workByBot[defaultProfileID]?.filter { $0.sessionID == session.id } ?? []
            let exact = matching.first { $0.status == .blocked } ?? matching.first
            if let defaultBot {
                guard exact == nil, [.running, .blocked].contains(session.lane) else { continue }
                workByBot[defaultBot.id, default: []].append(
                    BotLiveWork(
                        profileID: defaultBot.id, sessionID: session.id,
                        status: session.lane == .blocked ? .blocked : .working, title: session.title))
            } else if exact != nil || session.isCurrent || [.running, .blocked].contains(session.lane) {
                unrostered.append(
                    OfficePreviewAgentPresentation(
                        id: "main-session:\(session.id)", name: "Herm · \(session.title)", tasks: [],
                        mainSession: session, liveWork: exact, avatarID: defaultProfileID))
            }
        }
        let roster = OfficePreviewResolver.agents(bots: bots, assignments: assignments, includeDefault: true).map {
            agent in
            var agent = agent
            agent.kanbanCurrent = kanbanCurrent
            agent.ownsMainOffice = agent.id == defaultBot?.id
            agent.reportedWork = Self.distinctWork(workByBot[agent.id] ?? [])
            let exact = agent.reportedWork.first
            let status = max(exact?.status ?? .idle, botActivity.status(of: agent.id))
            if let exact, exact.status == status {
                agent.liveWork = exact
            } else if status >= .working {
                let lane = agent.taskData?.lane
                if !kanbanCurrent || (lane != .blocked && (lane != .running || status == .blocked)) {
                    agent.liveWork = BotLiveWork(profileID: agent.id, status: status)
                }
            }
            if agent.ownsMainOffice, let sessionID = agent.liveWork?.sessionID {
                agent.mainSession = main.first { $0.id == sessionID }
            }
            return agent
        }
        return unrostered + roster
    }

    private static func distinctWork(_ work: [BotLiveWork]) -> [BotLiveWork] {
        var indices: [String: Int] = [:]
        var distinct: [BotLiveWork] = []
        for item in work {
            guard let index = indices[item.id] else {
                indices[item.id] = distinct.count
                distinct.append(item)
                continue
            }
            var merged = item.status > distinct[index].status ? item : distinct[index]
            merged.originSessionID = distinct[index].originSessionID ?? item.originSessionID
            distinct[index] = merged
        }
        return distinct.filter { $0.status == .blocked } + distinct.filter { $0.status == .working }
    }
}

/// Visual conversations only: a shared board and reported planning/review phase
/// connect colleagues. This never assigns work or fabricates a task handoff.
struct OfficePreviewInteractionPlan {
    var partners: [String: String] = [:]
    var stations: [String: Int] = [:]

    static func make(agents: [OfficePreviewAgentPresentation]) -> Self {
        var plan = Self()
        for phase in [OfficePreviewPhase.planning, .reviewing] {
            let participants = agents.filter { $0.mainSession == nil && $0.phase == phase }
                .sorted {
                    let left = $0.taskData?.boardSlug ?? ""
                    let right = $1.taskData?.boardSlug ?? ""
                    return left == right ? $0.id < $1.id : left < right
                }
            var seat = 0
            var remaining = participants
            while !remaining.isEmpty {
                let first = remaining.removeFirst()
                plan.stations[first.id] = seat
                seat += 1
                guard let board = first.taskData?.boardSlug, !board.isEmpty,
                    let index = remaining.firstIndex(where: {
                        $0.gatewayID == first.gatewayID && $0.taskData?.boardSlug == board
                    })
                else { continue }
                let second = remaining.remove(at: index)
                plan.stations[second.id] = seat
                seat += 1
                plan.partners[first.id] = second.id
                plan.partners[second.id] = first.id
            }
        }
        return plan
    }
}
