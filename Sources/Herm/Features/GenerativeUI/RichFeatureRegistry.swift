import Foundation

struct RichGenerationContext: Equatable, Sendable {
    var profileID: String?
    var sessionID: String?
    var availableRecords: Set<RichRecordTarget.Kind> = []
    var recordReferences: [RichRecordTarget] = []
    var terminalDirectory: String?
}

struct RichFeatureDescriptor: Identifiable, Sendable {
    let id: String
    let version: Int
    let guidance: String
    let example: String
    var recordKind: RichRecordTarget.Kind?
    var exampleDataset: String?

    func isAvailable(in context: RichGenerationContext) -> Bool {
        recordKind.map { context.availableRecords.contains($0) } ?? true
    }
}

/// Every advertised example is decoded through the production format and rendered by its typed block view.
enum RichFeatureRegistry {
    private static let textBlock = RichFeatureDescriptor(
        id: "text", version: 1, guidance: "Readable text", example: #"{"type":"text","text":"Explanation"}"#)
    private static let tableBlock = RichFeatureDescriptor(
        id: "table", version: 1, guidance: "String or number cells, matching columns",
        example: #"{"type":"table","columns":["Month","Sales"],"rows":[["January",12]]}"#)

    static let local: [RichFeatureDescriptor] = [
        .init(
            id: "map", version: 2,
            guidance:
                "A native map with a named pin from verified place coordinates. Use title, latitude and longitude. Never invent coordinates.",
            example:
                #"{"id":"place","type":"map","payload":{"title":"Greenwich Observatory","latitude":51.4778,"longitude":-0.0014}}"#
        ),
        .init(
            id: "faq", version: 2,
            guidance:
                "Expandable reference questions. Each item has an id, a question in label and a Markdown answer in value.",
            example:
                #"{"id":"questions","type":"faq","payload":{"items":[{"id":"encoding","label":"Which encoding does the export use?","value":"The export uses **UTF-8**."}]}}"#
        ),
        .init(
            id: "breakdown", version: 2,
            guidance:
                "Compare nonnegative amounts in one unit with horizontal bars scaled to the largest supplied value. Keep the intended category order.",
            example:
                #"{"id":"time","type":"breakdown","payload":{"unit":"min","items":[{"id":"read","label":"Reading","value":24},{"id":"practice","label":"Practice","value":36}]}}"#
        ),
        .init(
            id: "callout", version: 2,
            guidance: "One note, tip, important point, warning or caution with a Markdown body",
            example:
                #"{"id":"retention","type":"callout","payload":{"tone":"note","body":"The export includes archived entries."}}"#
        ),
        .init(
            id: "facts", version: 2,
            guidance: "A compact list of supplied label–value pairs for specifications, handoffs or summaries",
            example:
                #"{"id":"format","type":"facts","payload":{"items":[{"id":"format","label":"File format","value":"CSV"},{"id":"encoding","label":"Encoding","value":"UTF-8"}]}}"#
        ),
        .init(
            id: "command", version: 2,
            guidance:
                "One explicit shell command (up to 512 UTF-8 bytes, no control characters or newlines). Run in Terminal is a user click in the original loaded session, in a fresh local shell at the displayed session directory. Use separate ordered blocks for migrations, installs, tests or dev servers. No automatic execution or success claims; code remains copy-only",
            example: #"{"id":"migrate","type":"command","payload":{"command":"bun run db:migrate"}}"#),
        .init(
            id: "code", version: 2, guidance: "Copyable code, commands, config or logs; display only, never executed",
            example:
                #"{"id":"snippet","type":"code","payload":{"language":"sh","filename":"Suggested check","code":"swift test --filter ExampleTests"}}"#
        ),
        .init(
            id: "findings", version: 2,
            guidance:
                "Reviews, research caveats and diagnostics; severity info/warning/critical, detail, optional location and recommendation",
            example:
                #"{"id":"review","type":"findings","payload":{"items":[{"id":"coverage","title":"Missing failure coverage","severity":"warning","detail":"The supplied test only covers success.","location":"Tests/ExampleTests.swift","recommendation":"Cover an unavailable response."}]}}"#
        ),
        .init(
            id: "workflow", version: 2,
            guidance:
                "Task plans, CI snapshots, release checks and runbooks; status proposed/running/passed/failed/blocked/skipped. Every non-proposed status requires supplied evidence; never implies live execution",
            example:
                #"{"id":"checks","type":"workflow","payload":{"items":[{"id":"build","title":"Build","status":"passed","evidence":"Supplied build log: exit 0"},{"id":"review","title":"Review changes","status":"proposed","detail":"Inspect the diff before publishing."}]}}"#
        ),
        textBlock,
        tableBlock,
        .init(
            id: "chart", version: 1, guidance: "Bar or line with numeric values",
            example: #"{"type":"chart","style":"bar","points":[{"label":"January","value":12}]}"#),
        .init(
            id: "dataset.table", version: 2, guidance: "Use type table with a typed shared dataset payload",
            example: #"{"id":"table","type":"table","payload":{"dataset":"sales"}}"#),
        .init(
            id: "dataset.chart", version: 2,
            guidance:
                "Shared dataset and numeric series IDs. Styles: bar for comparisons, line for ordered trends, point for discrete observations, area for one cumulative or volume series. Labels follow supplied row order; include units in columns",
            example:
                #"{"id":"chart","type":"chart","payload":{"dataset":"sales","label":"month","series":["sales"],"style":"bar"}}"#
        ),
        .init(
            id: "dataset.donut", version: 2,
            guidance:
                "Parts of one whole. Use 2–10 distinct categories, one nonnegative series with positive total. Exclude subtotal and total rows",
            example:
                #"{"id":"share","type":"chart","payload":{"dataset":"time","label":"task","series":["minutes"],"style":"donut"}}"#,
            exampleDataset:
                #"{"id":"time","columns":[{"id":"task","title":"Activity","type":"text"},{"id":"minutes","title":"Time spent","type":"number","unit":"min"}],"rows":[{"id":"a","values":["Reading","30"]},{"id":"b","values":["Practice","20"]},{"id":"c","values":["Review","10"]}]}"#
        ),
        .init(
            id: "dataset.range", version: 2,
            guidance:
                "Intervals or uncertainty. Up to 24 distinct labels, two series in low, high order with matching units and low ≤ high",
            example:
                #"{"id":"bounds","type":"chart","payload":{"dataset":"routes","label":"route","series":["low","high"],"style":"range"}}"#,
            exampleDataset:
                #"{"id":"routes","columns":[{"id":"route","title":"Route","type":"text"},{"id":"low","title":"Fastest","type":"number","unit":"min"},{"id":"high","title":"Slowest","type":"number","unit":"min"}],"rows":[{"id":"a","values":["Ridge","35","55"]},{"id":"b","values":["Valley","20","40"]},{"id":"c","values":["Forest","25","50"]}]}"#
        ),
        .init(
            id: "dataset.heatmap", version: 2,
            guidance:
                "Patterns across comparable measurements. Up to 24 distinct labels and 2–8 numeric series in a single unit. Never fill missing values with zeros",
            example:
                #"{"id":"activity","type":"chart","payload":{"dataset":"traffic","label":"day","series":["am","pm","eve"],"style":"heatmap"}}"#,
            exampleDataset:
                #"{"id":"traffic","columns":[{"id":"day","title":"Visits by day","type":"text"},{"id":"am","title":"Morning","type":"number"},{"id":"pm","title":"Afternoon","type":"number"},{"id":"eve","title":"Evening","type":"number"}],"rows":[{"id":"a","values":["Monday","8","15","32"]},{"id":"b","values":["Tuesday","20","12","6"]},{"id":"c","values":["Wednesday","12","24","15"]}]}"#
        ),
        .init(
            id: "dataset.line", version: 2, guidance: "Trends over time in chronological order",
            example:
                #"{"id":"trend","type":"chart","payload":{"dataset":"sales","label":"month","series":["sales"],"style":"line"}}"#
        ),
        .init(
            id: "dataset.area", version: 2,
            guidance: "Single-series filled trend; ordered supplied values, never inferred forecasts",
            example:
                #"{"id":"trend","type":"chart","payload":{"dataset":"sales","label":"month","series":["sales"],"style":"area"}}"#
        ),
        .init(
            id: "dataset.point", version: 2,
            guidance: "Discrete observations across labelled categories without implying interpolation",
            example:
                #"{"id":"observations","type":"chart","payload":{"dataset":"sales","label":"month","series":["sales"],"style":"point"}}"#
        ),
        .init(
            id: "sources", version: 1, guidance: "Public HTTPS source links",
            example: #"{"type":"sources","items":[{"title":"Reference","url":"https://example.com"}]}"#),
        .init(
            id: "gallery", version: 1,
            guidance: "Inline image data or direct HTTPS image URLs. Use MEDIA: for delivered files and videos",
            example: #"{"type":"gallery","items":[{"title":"Reference","url":"https://example.com/image.png"}]}"#),
        .init(
            id: "form", version: 1,
            guidance: "Fields: text, number, choice, multipleChoice, boolean; choices need options. Answers go to chat",
            example:
                #"{"type":"form","fields":[{"id":"answer","label":"Answer","type":"text"}],"submitLabel":"Send answer"}"#
        ),
        .init(
            id: "metrics", version: 2, guidance: "At most 20 supplied values and comparisons",
            example:
                #"{"id":"totals","type":"metrics","payload":{"items":[{"id":"sales","label":"Sales","value":"12","unit":"units"}]}}"#
        ),
        .init(
            id: "comparison", version: 2, guidance: "Options against shared criteria",
            example:
                #"{"id":"options","type":"comparison","payload":{"criteria":["Cost"],"options":[{"id":"a","title":"Option A","values":["$12"],"detail":"Example option"}]}}"#
        ),
        .init(
            id: "planner", version: 2,
            guidance:
                "Editable local to-do list or planner. Supply items (0–100) with id, title, optional detail, estimated minutes (1–1440) and group matching one of 1–14 optional groups. Omit groups for a single list. All items start unchecked. Never claim a task, calendar or reminder was updated",
            example:
                #"{"id":"day","type":"planner","payload":{"groups":["Morning","Afternoon"],"items":[{"id":"read","title":"Read the brief","group":"Morning","minutes":15},{"id":"draft","title":"Draft the outline","group":"Morning","minutes":30,"detail":"Start with the key decisions."},{"id":"review","title":"Review the draft","group":"Afternoon","minutes":20}]}}"#
        ),
        .init(
            id: "checklist", version: 2, guidance: "Local selections; user explicitly attaches results to chat",
            example:
                #"{"id":"steps","type":"checklist","payload":{"items":[{"id":"test","title":"Run focused tests"}]}}"#),
        .init(
            id: "timeline", version: 2, guidance: "Ordered or dated items with optional dependency IDs",
            example:
                #"{"id":"plan","type":"timeline","payload":{"items":[{"id":"first","title":"Prepare","date":"2026-10-24"},{"id":"next","title":"Review","dependencies":["first"]}]}}"#
        ),
        .init(
            id: "graph", version: 2,
            guidance:
                "Selectable nodes and directed edges; 200 nodes, 500 edges. Optional node status uses workflow states; edge style solid or dashed",
            example:
                #"{"id":"architecture","type":"graph","payload":{"nodes":[{"id":"ui","title":"UI","status":"passed"},{"id":"runtime","title":"Runtime","status":"failed"}],"edges":[{"source":"ui","target":"runtime","label":"retry","style":"dashed"}]}}"#
        ),
        .init(
            id: "tree", version: 2, guidance: "Flat items with optional parent ID; at most 1000 items, no cycles",
            example:
                #"{"id":"payload","type":"tree","payload":{"items":[{"id":"root","title":"Response"},{"id":"status","parent":"root","title":"Status","value":"200"}]}}"#
        ),
        .init(
            id: "imageComparison", version: 2,
            guidance: "Two inline PNG/JPEG/WebP images with synchronized comparison controls",
            example:
                #"{"id":"images","type":"imageComparison","payload":{"before":{"title":"Before","url":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMICAgAAAHkAPEGGOe8AAAAAElFTkSuQmCC"},"after":{"title":"After","url":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPYsmULAAQ8Ah36QelnAAAAAElFTkSuQmCC"}}}"#
        ),
        .init(
            id: "section", version: 2,
            guidance: "Single-level named groups reference block IDs; paired groups become columns at 640pt",
            example:
                #"{"id":"overview","type":"section","payload":{"title":"Overview","blocks":["totals"],"paired":true}}"#),
    ]

    static func descriptors(in context: RichGenerationContext) -> [RichFeatureDescriptor] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return
            (local
            + RichRecordTarget.Kind.allCases.compactMap { kind -> RichFeatureDescriptor? in
                let references = context.recordReferences.filter {
                    $0.kind == kind && RichBlockPayload.record($0).validate()
                }.sorted { $0.id < $1.id }
                guard let target = references.first,
                    let encoded = try? encoder.encode(
                        RichBlock(type: .record, id: "record", payload: .record(target)))
                else { return nil }
                return RichFeatureDescriptor(
                    id: "record.\(kind.rawValue)", version: 2,
                    guidance: "Loaded \(kind.rawValue) record; status and navigation resolve from Herm. Available IDs: "
                        + references.map(\.id).joined(separator: ", "),
                    example: String(decoding: encoded, as: UTF8.self),
                    recordKind: kind)
            }).filter { $0.isAvailable(in: context) }.sorted { $0.id < $1.id }
    }

    private static let markdownGuidance =
        "Ordinary Markdown pipe tables are sortable in Herm. Use a GitHub-style alert such as > [!NOTE] followed by a quoted paragraph for an important aside. For specs, two or more bullets like - **Format:** CSV form a label–value list. These formats work directly in Markdown."

    static let mediaGuidance =
        "For a real image, video, or file, deliver the verified local path or direct public HTTPS media URL on its own MEDIA: line outside code fences. Prefer a file already produced or downloaded by your tools. An image or video delivery counts as the visual. Use source links for web pages, and don't repeat the same asset in a gallery and as a delivery."

    private static let replyGuidance = """
        This turn explicitly requests a Herm artifact. Use one useful fenced `herm-ui` JSON surface with blocks suited to the result, and don't repeat its contents as prose.
        Use native planner for editable plans and to-do lists. For calculators, simulations, interactive graphics and tools whose results change with inputs, return a working self-contained HTML surface. Wire inputs to update results immediately.
        Honor explicit requests for plain text, raw code, or another exact format. Carry out project and file work normally. A verified media delivery can stand on its own. Never invent data, actions, status, or execution outcomes.
        """

    private static let referenceGuidance = """
        For specialized blocks, call herm_reference with surface "herm.generative-ui" if available. If no reference is available, use the basic native formats or a Markdown table.
        """

    private static let writtenGuidance = """
        Use ordinary Markdown for simple written answers. Honor explicit formats, raw code, file requests and opt-outs. Use Markdown pipe tables for lookup, alerts for asides and Mermaid fences for diagrams.
        When asked to visualize, or when the answer reveals a pattern, choice, sequence or interactive task, proactively return one fenced `herm-ui` JSON object with a readable fallback. Use comparisons for tradeoffs, charts for trends (line), breakdown for rankings, donut for shares of a whole, range for low/high intervals and heatmap for same-unit grids. Use timeline for milestones, graph for dependencies, planner for editable plans and to-do lists, checklist for simple selections, findings for reviews, workflow for test results, sources for research and offline HTML for calculators. Never invent facts, records or results. If data is missing, ask for it. Don't repeat the visual in prose.
        """

    static let rules = """
        For spoken turns, follow that turn's instructions for the spoken summary and visual preview.
        \(writtenGuidance)
        \(referenceGuidance)
        """

    /// Without herm_reference, supply just the relevant, validated example on a written turn.
    static func writtenInstructions(for request: String) -> String? {
        // Pasted documents and source examples aren't reliable signals of the user's preferred format.
        guard request.utf8.count <= 8_192, !request.contains("```") else { return writtenGuidance }
        let text = request.lowercased()
        guard
            !text.contains(
                /\b(plain[ -]text|text only|(?:no|without) (?:any )?(charts?|visuals?|graphs?|tables?|diagrams?)|raw (code|json)|(?:json|csv|markdown|code) only|just the code)\b/
            )
        else { return nil }
        guard let id = suggestedFeature(for: text), let feature = local.first(where: { $0.id == id }) else {
            return writtenGuidance
        }
        return """
            \(writtenGuidance)
            If supported by the answer, use this format. \(feature.guidance). Replace all example content with the actual answer.
            \(exampleSurface(feature))
            """
    }

    private static func suggestedFeature(for text: String) -> String? {
        guard !text.contains(/\b(implement|refactor|fix|debug|write code|edit the file|what is an?|how to build)\b/)
        else { return nil }
        // Named formats take precedence over the topic, e.g. “bar chart of visits over time”.
        if text.contains(/\b(bar chart|bar graph)\b/) { return "dataset.chart" }
        if text.contains(/\b(line chart|line graph)\b/) { return "dataset.line" }
        if text.contains(/\barea chart\b/) { return "dataset.area" }
        if text.contains(/\b(point chart|dot plot)\b/) { return "dataset.point" }
        if text.contains(/\b(heat ?map|activity by (hour|day)|busiest (hours|days))\b/) { return "dataset.heatmap" }
        if text.contains(
            /\b(doughnut chart|donut chart|pie chart|market shares?|share of (the )?total|spending split|split (our |my )?time|budget allocation)\b/
        ) {
            return "dataset.donut"
        }
        if text.contains(/\b(range chart|price ranges?|time ranges?|confidence intervals?|low and high|min and max)\b/)
        {
            return "dataset.range"
        }
        if text.contains(/\b(trends?|over time)\b/) { return "dataset.line" }
        if text.contains(/\b(breakdown|rankings?|rank by)\b/) { return "breakdown" }
        if text.contains(
            /\b(planner|to[ -]?dos?|task list|editable checklist|shopping list|grocery list|daily plan|weekly plan|study plan|meal plan|workout plan|plan (my |our |the )?(day|week|weekend|today|tomorrow)|organize (my |these )?tasks)\b/
        ),
            !text.contains(/\b(app|software|source code|sync|calendar event|remind me|in herm tasks)\b/)
        {
            return "planner"
        }
        if text.contains(/\b(timeline|milestones|roadmap)\b/) { return "timeline" }
        if text.contains(/\b(dependency graph|dependency map|show dependencies)\b/) { return "graph" }
        if text.contains(/\b(checklist|packing list|step[ -]by[ -]step plan)\b/) { return "checklist" }
        if text.contains(/\b(test results|ci results|runbook)\b/) { return "workflow" }
        if text.contains(/\b(review findings|code review|audit findings)\b/) { return "findings" }
        if text.contains(/\b(faq|frequently asked questions)\b/) { return "faq" }
        if text.contains(/\b(key metrics|kpis)\b/) { return "metrics" }
        if text.contains(/\b(chart|plot) (the|these|this|my|our)\b|\bas a chart\b/) { return "dataset.chart" }
        if text.contains(/\b(compare|comparison|trade[ -]?offs?|pros and cons|versus|vs)\b/) { return "comparison" }
        return nil
    }

    /// Envelope, composition rules and the local block catalog. Session records come from `sessionReference`.
    static let reference = {
        """
        \(markdownGuidance)
        \(mediaGuidance)
        Example HTML tool: a savings calculator needs editable balance, contribution, rate and years with a recalculating result.
        Envelope: {"version":1,"id":"stable-short-id","title":"Title","fallback":"Readable explanation","kind":"native","blocks":[...]}. Use version 2 for new components, datasets or revisionOf. Native surfaces omit html. HTML uses kind "html", complete inline HTML/CSS/JS in html, and omits blocks. Include a useful fallback. HTML is offline and has no host bridge, credentials, storage, files, tools, downloads, popups or device access. Never request secrets.
        V2 blocks have stable id, type and typed payload. Legacy blocks still work. V2 datasets: [{"id":"sales","columns":[{"id":"month","title":"Month","type":"text"},{"id":"sales","title":"Sales","type":"number","unit":"units"}],"rows":[{"id":"jan","values":["January","12"]}]}]. Table payload: {"dataset":"sales"}; chart payload: {"dataset":"sales","label":"month","series":["sales"],"style":"bar"}. Columns use text, number or ISO8601 date; dataset cells, metric values, comparison values and tree values are strings. Share datasets to link selection. Optional metadata example: \(metadataExample). assumptions accepts a string or an array of strings; source and observedAt are strings, fictional is a boolean. Supply only known metadata. Only use revisionOf when the user supplies an exact artifact reference; copy it unchanged.
        Use planner for local schedules and editable lists. Leave actual task changes and reminders to their tools. Runbooks use workflow + checklist; debugging and code review use findings + code; research uses sources + comparison; budgets use metrics + shared table/chart; onboarding uses tree + code; suggested shell actions use command blocks for install, migrate, test and start-server steps; release reviews use workflow + findings. Ask for missing requirements with form. Use only the blocks that help the current task, not every component. Workflows and findings are supplied snapshots, never verified runtime records. Non-proposed workflow states require evidence from the input. Use readable headings, short detail, and one primary working surface; avoid decorative dashboards. In HTML use the injected --herm-* theme variables, visible input labels, keyboard-accessible controls, responsive layouts and reduced-motion support. Use color for data identity and meaningful state, pair it with labels or symbols, and keep explanatory text readable.
        Limits: 1 MiB per surface, 100 blocks, 1000 rows/items/points, 20 table columns. Available blocks:
        \(catalog(descriptors(in: RichGenerationContext())))
        """
    }()

    static func instructions(
        context: RichGenerationContext = RichGenerationContext(), servedByPlugin: Bool = false
    ) -> String {
        let catalog =
            servedByPlugin
            ? """
            Use one JSON object inside a herm-ui fence. Replace the example content with the actual answer.
            Short answer: \(exampleSurface(textBlock))
            Native table: \(exampleSurface(tableBlock))
            \(mediaGuidance)
            \(referenceGuidance)
            """
            : reference + (sessionReference(context: context).map { "\n" + $0 } ?? "")
        return "[Herm rendering context v1]\n" + replyGuidance + "\n" + catalog + "\n[/Herm rendering context]"
    }

    static func sessionReference(context: RichGenerationContext) -> String? {
        let records = descriptors(in: context).filter { $0.recordKind != nil }
        var parts: [String] = []
        if let directory = context.terminalDirectory {
            parts.append("Native command blocks can run on this Mac in the session Terminal at: " + directory)
        }
        if !records.isEmpty { parts.append("Record blocks for this chat:\n" + catalog(records)) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private static func catalog(_ descriptors: [RichFeatureDescriptor]) -> String {
        descriptors.map { descriptor in
            let dataset = descriptor.exampleDataset.map { " Dataset: " + $0 } ?? ""
            return "\(descriptor.id) (v\(descriptor.version)): \(descriptor.guidance). Example: \(descriptor.example)"
                + dataset
        }
        .joined(separator: "\n")
    }

    static let datasetExample =
        #"{"id":"sales","columns":[{"id":"month","title":"Month","type":"text"},{"id":"sales","title":"Sales","type":"number","unit":"units"}],"rows":[{"id":"jan","values":["January","12"]},{"id":"feb","values":["February","18"]}]}"#

    static let metadataExample =
        #"{"fictional":true,"assumptions":["Illustrative supplied figures"],"source":"Supplied sample","observedAt":"2026-10-24T10:00:00Z"}"#

    static func exampleSurface(_ descriptor: RichFeatureDescriptor) -> String {
        let blocks =
            descriptor.id == "section"
            ? descriptor.example + "," + local.first { $0.id == "metrics" }!.example : descriptor.example
        let datasets =
            descriptor.id.hasPrefix("dataset.")
            ? ",\"datasets\":[" + (descriptor.exampleDataset ?? datasetExample) + "]" : ""
        return
            "{\"version\":\(descriptor.version),\"id\":\"example\",\"title\":\"Example\",\"fallback\":\"Example result\",\"kind\":\"native\",\"blocks\":[\(blocks)]\(datasets)}"
    }
}
