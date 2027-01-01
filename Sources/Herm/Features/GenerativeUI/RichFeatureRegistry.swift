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
            id: "breakdown.funnel", version: 2,
            guidance: "Use funnel for two or more successive stages of one cohort. Start positive and never increase.",
            example:
                #"{"id":"stages","type":"breakdown","payload":{"style":"funnel","items":[{"id":"start","label":"Started","value":80},{"id":"finish","label":"Finished","value":56}]}}"#
        ),
        .init(
            id: "breakdown.goals", version: 2,
            guidance:
                "Compare nonnegative readings to one supplied positive target. Bars cap at the target; labels retain actual values.",
            example:
                #"{"id":"progress","type":"breakdown","payload":{"style":"goals","target":30,"unit":"min","items":[{"id":"mon","label":"Monday","value":24},{"id":"tue","label":"Tuesday","value":36}]}}"#
        ),
        .init(
            id: "breakdown.composition", version: 2,
            guidance: "Show 2–12 nonnegative, non-overlapping parts of a positive total in one composition bar.",
            example:
                #"{"id":"split","type":"breakdown","payload":{"style":"composition","unit":"min","items":[{"id":"read","label":"Reading","value":24},{"id":"practice","label":"Practice","value":36}]}}"#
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
        .init(
            id: "breakdown.waterfall", version: 2,
            guidance: "Signed changes from zero in order; do not include a total",
            example:
                #"{"id":"waterfall","type":"breakdown","payload":{"style":"waterfall","items":[{"id":"0","label":"Opening","value":120},{"id":"1","label":"Sales","value":75},{"id":"2","label":"Costs","value":-50},{"id":"3","label":"Fees","value":-20}]}}"#
        ),
        .init(
            id: "breakdown.diverging", version: 2, guidance: "Changes above and below zero in one unit",
            example:
                #"{"id":"diverging","type":"breakdown","payload":{"style":"diverging","items":[{"id":"0","label":"North","value":18},{"id":"1","label":"South","value":-8},{"id":"2","label":"East","value":12},{"id":"3","label":"West","value":-14}]}}"#
        ),
        .init(
            id: "breakdown.lollipop", version: 2, guidance: "Nonnegative category comparisons on a shared scale",
            example:
                #"{"id":"lollipop","type":"breakdown","payload":{"style":"lollipop","items":[{"id":"0","label":"Search","value":78},{"id":"1","label":"Email","value":53},{"id":"2","label":"Direct","value":32},{"id":"3","label":"Social","value":15}]}}"#
        ),
        .init(
            id: "breakdown.pareto", version: 2,
            guidance: "Nonnegative contributions; sorted by size with cumulative share",
            example:
                #"{"id":"pareto","type":"breakdown","payload":{"style":"pareto","items":[{"id":"0","label":"Timeout","value":36},{"id":"1","label":"Input","value":20},{"id":"2","label":"Quota","value":15},{"id":"3","label":"Other","value":9}]}}"#
        ),
        .init(
            id: "breakdown.waffle", version: 2,
            guidance: "2–8 positive shares in one whole; 100 cells rounded to nearest boundary",
            example:
                #"{"id":"waffle","type":"breakdown","payload":{"style":"waffle","items":[{"id":"0","label":"Design","value":26},{"id":"1","label":"Build","value":58},{"id":"2","label":"Review","value":16}]}}"#
        ),
        .init(
            id: "breakdown.gauges", version: 2,
            guidance: "One to six readings from zero to a supplied common maximum in target",
            example:
                #"{"id":"gauges","type":"breakdown","payload":{"style":"gauges","items":[{"id":"0","label":"CPU","value":42},{"id":"1","label":"Memory","value":71},{"id":"2","label":"Disk","value":28}],"target":100,"unit":"%"}}"#
        ),
        .init(
            id: "breakdown.radar", version: 2,
            guidance: "3–8 scores on the same scale from zero to the supplied maximum in target",
            example:
                #"{"id":"radar","type":"breakdown","payload":{"style":"radar","items":[{"id":"0","label":"Speed","value":85},{"id":"1","label":"Cost","value":60},{"id":"2","label":"Reach","value":70},{"id":"3","label":"Quality","value":92},{"id":"4","label":"Support","value":55}],"target":100}}"#
        ),
        .init(
            id: "breakdown.step", version: 2,
            guidance: "Nonnegative levels held until the next observation, not increments",
            example:
                #"{"id":"step","type":"breakdown","payload":{"style":"step","items":[{"id":"0","label":"09","value":20},{"id":"1","label":"10","value":35},{"id":"2","label":"11","value":35},{"id":"3","label":"12","value":15},{"id":"4","label":"13","value":55}]}}"#
        ),
        .init(
            id: "breakdown.cumulative", version: 2,
            guidance: "Nonnegative increments in order, not already accumulated totals",
            example:
                #"{"id":"cumulative","type":"breakdown","payload":{"style":"cumulative","items":[{"id":"0","label":"Mon","value":12},{"id":"1","label":"Tue","value":5},{"id":"2","label":"Wed","value":22},{"id":"3","label":"Thu","value":7},{"id":"4","label":"Fri","value":16}]}}"#
        ),
        .init(
            id: "breakdown.boxplot", version: 2,
            guidance:
                "Exactly five ordered nonnegative statistics with nonzero range: minimum, Q1, median, Q3, maximum. Never guess missing quartiles",
            example:
                #"{"id":"boxplot","type":"breakdown","payload":{"style":"boxplot","items":[{"id":"0","label":"Min","value":5},{"id":"1","label":"Q1","value":17},{"id":"2","label":"Median","value":24},{"id":"3","label":"Q3","value":39},{"id":"4","label":"Max","value":52}]}}"#
        ),
        .init(
            id: "facts.flashcards", version: 2, guidance: "Question as label and answer as value; one at a time",
            example:
                #"{"id":"flashcards","type":"facts","payload":{"style":"flashcards","items":[{"id":"0","label":"What does TTL mean?","value":"Time to live"},{"id":"1","label":"What is a cache hit?","value":"A read served from the cache"}]}}"#
        ),
        .init(
            id: "facts.glossary", version: 2, guidance: "Searchable terms and definitions",
            example:
                #"{"id":"glossary","type":"facts","payload":{"style":"glossary","items":[{"id":"0","label":"Cache","value":"A local copy for faster reads."},{"id":"1","label":"Expiry","value":"When a cached entry becomes stale."},{"id":"2","label":"Origin","value":"The authoritative source."}]}}"#
        ),
        .init(
            id: "facts.agenda", version: 2, guidance: "Times as labels and agenda entries as values in order",
            example:
                #"{"id":"agenda","type":"facts","payload":{"style":"agenda","items":[{"id":"0","label":"09:00","value":"Review open questions"},{"id":"1","label":"09:15","value":"Discuss options"},{"id":"2","label":"09:45","value":"Assign next steps"}]}}"#
        ),
        .init(
            id: "facts.route", version: 2,
            guidance: "Stops in travel order with directions or transfer details; not geographic coordinates",
            example:
                #"{"id":"route","type":"facts","payload":{"style":"route","items":[{"id":"0","label":"Central station","value":"Take the east exit"},{"id":"1","label":"River walk","value":"Follow the path north"},{"id":"2","label":"City museum","value":"Enter through the courtyard"}]}}"#
        ),
        .init(
            id: "facts.shortcuts", version: 2,
            guidance: "Action as label and up to six space-separated keys (32 characters) as value",
            example:
                #"{"id":"shortcuts","type":"facts","payload":{"style":"shortcuts","items":[{"id":"0","label":"Find","value":"⌘ F"},{"id":"1","label":"Quick open","value":"⌘ P"},{"id":"2","label":"Save as","value":"⇧ ⌘ S"}]}}"#
        ),
        .init(
            id: "facts.palette", version: 2, guidance: "Up to 24 named swatches with exact #RRGGBB values",
            example:
                ##"{"id":"palette","type":"facts","payload":{"style":"palette","items":[{"id":"0","label":"Lagoon","value":"#087F8C"},{"id":"1","label":"Mist","value":"#BEE9E8"},{"id":"2","label":"Ink","value":"#18314F"},{"id":"3","label":"Apricot","value":"#FFB677"}]}}"##
        ),
        .init(
            id: "facts.kanban", version: 2,
            guidance: "Read-only board snapshot; repeat the column label once per task, up to six columns",
            example:
                #"{"id":"kanban","type":"facts","payload":{"style":"kanban","items":[{"id":"0","label":"Planned","value":"Draft outline"},{"id":"1","label":"In progress","value":"Review copy"},{"id":"2","label":"Planned","value":"Book room"},{"id":"3","label":"Done","value":"Collect notes"}]}}"#
        ),
        .init(
            id: "facts.quadrant", version: 2,
            guidance: "Four supplied quadrants in row order; labels name the quadrants",
            example:
                #"{"id":"quadrant","type":"facts","payload":{"style":"quadrant","items":[{"id":"0","label":"Do","value":"Restore service"},{"id":"1","label":"Schedule","value":"Review alerts"},{"id":"2","label":"Delegate","value":"Send notes"},{"id":"3","label":"Drop","value":"Duplicate report"}]}}"#
        ),
        .init(
            id: "facts.revisions", version: 2,
            guidance: "Original wording as label and replacement as value for each edit",
            example:
                #"{"id":"revisions","type":"facts","payload":{"style":"revisions","items":[{"id":"0","label":"Submit","value":"Save changes"},{"id":"1","label":"Invalid input","value":"Enter a valid date"}]}}"#
        ),
        .init(
            id: "facts.walkthrough", version: 2, guidance: "Ordered step titles and instructions, one step at a time",
            example:
                #"{"id":"walkthrough","type":"facts","payload":{"style":"walkthrough","items":[{"id":"0","label":"Choose a file","value":"Select a local CSV file."},{"id":"1","label":"Check columns","value":"Match each field to a column."},{"id":"2","label":"Preview","value":"Review the first five rows."}]}}"#
        ),
        .init(
            id: "breakdown.scatter", version: 2, guidance: "X and Y coordinates for each labeled observation",
            example:
                #"{"id":"scatter","type":"breakdown","payload":{"style":"scatter","items":[{"id":"0","label":"A","value":2,"second":6},{"id":"1","label":"B","value":4,"second":3},{"id":"2","label":"C","value":8,"second":9},{"id":"3","label":"D","value":9,"second":7},{"id":"4","label":"E","value":5,"second":5}]}}"#
        ),
        .init(
            id: "breakdown.slope", version: 2, guidance: "Before and after readings for the same categories",
            example:
                #"{"id":"slope","type":"breakdown","payload":{"style":"slope","items":[{"id":"0","label":"North","value":12,"second":27},{"id":"1","label":"West","value":30,"second":20},{"id":"2","label":"East","value":8,"second":15}]}}"#
        ),
        .init(
            id: "breakdown.paired", version: 2, guidance: "Two series A and B in the same unit",
            example:
                #"{"id":"paired","type":"breakdown","payload":{"style":"paired","items":[{"id":"0","label":"Mon","value":12,"second":8},{"id":"1","label":"Tue","value":7,"second":10},{"id":"2","label":"Wed","value":9,"second":14},{"id":"3","label":"Thu","value":8,"second":7}]}}"#
        ),
        .init(
            id: "breakdown.stacked", version: 2, guidance: "Two additive parts A and B per category",
            example:
                #"{"id":"stacked","type":"breakdown","payload":{"style":"stacked","items":[{"id":"0","label":"Jan","value":8,"second":3},{"id":"1","label":"Feb","value":6,"second":6},{"id":"2","label":"Mar","value":12,"second":4},{"id":"3","label":"Apr","value":14,"second":6}]}}"#
        ),
        .init(
            id: "breakdown.bullet", version: 2, guidance: "Actual then positive target per row",
            example:
                #"{"id":"bullet","type":"breakdown","payload":{"style":"bullet","items":[{"id":"0","label":"Revenue","value":82,"second":100},{"id":"1","label":"Visits","value":75,"second":60},{"id":"2","label":"Orders","value":55,"second":80}]}}"#
        ),
        .init(
            id: "breakdown.pyramid", version: 2, guidance: "Mirrored left and right group counts by band",
            example:
                #"{"id":"pyramid","type":"breakdown","payload":{"style":"pyramid","items":[{"id":"0","label":"60+","value":16,"second":22},{"id":"1","label":"40–59","value":35,"second":31},{"id":"2","label":"20–39","value":46,"second":39},{"id":"3","label":"0–19","value":21,"second":24}]}}"#
        ),
        .init(
            id: "breakdown.gantt", version: 2, guidance: "Start and end offsets in the same unit from a common origin",
            example:
                #"{"id":"gantt","type":"breakdown","payload":{"style":"gantt","items":[{"id":"0","label":"Plan","value":0,"second":3},{"id":"1","label":"Design","value":2,"second":6},{"id":"2","label":"Build","value":5,"second":10},{"id":"3","label":"Review","value":9,"second":12}]}}"#
        ),
        .init(
            id: "breakdown.band", version: 2, guidance: "Ordered lower and upper limits for each observation",
            example:
                #"{"id":"band","type":"breakdown","payload":{"style":"band","items":[{"id":"0","label":"Mon","value":10,"second":13},{"id":"1","label":"Tue","value":11,"second":16},{"id":"2","label":"Wed","value":16,"second":22},{"id":"3","label":"Thu","value":14,"second":19},{"id":"4","label":"Fri","value":15,"second":23}]}}"#
        ),
        .init(
            id: "breakdown.capacity", version: 2,
            guidance: "Used and positive capacity per resource; used cannot exceed capacity",
            example:
                #"{"id":"capacity","type":"breakdown","payload":{"style":"capacity","items":[{"id":"0","label":"Studio","value":18,"second":24},{"id":"1","label":"Lab","value":9,"second":10},{"id":"2","label":"Hall","value":20,"second":60}]}}"#
        ),
        .init(
            id: "breakdown.invoice", version: 2, guidance: "Quantity and unit price in one currency. Subtotal only",
            example:
                #"{"id":"invoice","type":"breakdown","payload":{"style":"invoice","items":[{"id":"0","label":"Prints","value":4,"second":12},{"id":"1","label":"Frames","value":2,"second":24},{"id":"2","label":"Shipping","value":1,"second":8}]}}"#
        ),
        .init(
            id: "breakdown.histogram", version: 2, guidance: "Counts in consecutive equal-width bins. Label each bin",
            example:
                #"{"id":"histogram","type":"breakdown","payload":{"style":"histogram","items":[{"id":"0","label":"0–9","value":3},{"id":"1","label":"10–19","value":8},{"id":"2","label":"20–29","value":14},{"id":"3","label":"30–39","value":9},{"id":"4","label":"40–49","value":5},{"id":"5","label":"50–59","value":2}]}}"#
        ),
        .init(
            id: "breakdown.ranks", version: 2, guidance: "Old and new positive integer ranks; smaller is better",
            example:
                #"{"id":"ranks","type":"breakdown","payload":{"style":"ranks","items":[{"id":"0","label":"Design","value":3,"second":1},{"id":"1","label":"Search","value":1,"second":2},{"id":"2","label":"Support","value":5,"second":3},{"id":"3","label":"Sales","value":2,"second":4}]}}"#
        ),
        .init(
            id: "breakdown.stars", version: 2, guidance: "Scores from zero to five",
            example:
                #"{"id":"stars","type":"breakdown","payload":{"style":"stars","items":[{"id":"0","label":"Comfort","value":4.5},{"id":"1","label":"Sound","value":5},{"id":"2","label":"Portability","value":3.5}]}}"#
        ),
        .init(
            id: "breakdown.votes", version: 2, guidance: "Whole vote counts by option; total must be positive",
            example:
                #"{"id":"votes","type":"breakdown","payload":{"style":"votes","items":[{"id":"0","label":"Morning","value":24},{"id":"1","label":"Afternoon","value":18},{"id":"2","label":"Evening","value":8}]}}"#
        ),
        .init(
            id: "breakdown.clock", version: 2,
            guidance: "Hour (0–23) and minute (0–59) of supplied local times; static snapshot",
            example:
                #"{"id":"clock","type":"breakdown","payload":{"style":"clock","items":[{"id":"0","label":"Manila","value":18,"second":30},{"id":"1","label":"London","value":10,"second":30},{"id":"2","label":"Tokyo","value":19,"second":30}]}}"#
        ),
        .init(
            id: "facts.month", version: 2, guidance: "ISO YYYY-MM-DD labels in a single month and event names",
            example:
                #"{"id":"month","type":"facts","payload":{"style":"month","items":[{"id":"0","label":"2026-12-03","value":"Kickoff"},{"id":"1","label":"2026-12-14","value":"Design review"},{"id":"2","label":"2026-12-18","value":"Demo"}]}}"#
        ),
        .init(
            id: "facts.week", version: 2, guidance: "Seven consecutive day labels and plans",
            example:
                #"{"id":"week","type":"facts","payload":{"style":"week","items":[{"id":"0","label":"Mon","value":"Design"},{"id":"1","label":"Tue","value":"Build"},{"id":"2","label":"Wed","value":"Review"},{"id":"3","label":"Thu","value":"Test"},{"id":"4","label":"Fri","value":"Release"},{"id":"5","label":"Sat","value":"Rest"},{"id":"6","label":"Sun","value":"Plan"}]}}"#
        ),
        .init(
            id: "facts.quiz", version: 2, guidance: "Short prompts and exact text answers for local self-checking",
            example:
                #"{"id":"quiz","type":"facts","payload":{"style":"quiz","items":[{"id":"0","label":"Largest planet?","value":"Jupiter"},{"id":"1","label":"How many sides in a hexagon?","value":"6"}]}}"#
        ),
        .init(
            id: "facts.match", version: 2, guidance: "Unique short terms paired with unique short definitions",
            example:
                #"{"id":"match","type":"facts","payload":{"style":"match","items":[{"id":"0","label":"Mercury","value":"Closest to the Sun"},{"id":"1","label":"Earth","value":"Our home planet"},{"id":"2","label":"Mars","value":"The red planet"}]}}"#
        ),
        .init(
            id: "facts.bilingual", version: 2, guidance: "Source and translation in reading order",
            example:
                #"{"id":"bilingual","type":"facts","payload":{"style":"bilingual","items":[{"id":"0","label":"Good morning.","value":"Buenos días."},{"id":"1","label":"Thank you.","value":"Gracias."},{"id":"2","label":"See you soon.","value":"Hasta pronto."}]}}"#
        ),
        .init(
            id: "facts.quote", version: 2, guidance: "Attribution and exact supplied quotation",
            example:
                #"{"id":"quote","type":"facts","payload":{"style":"quote","items":[{"id":"0","label":"Design notes","value":"Give the user a clear next step."},{"id":"1","label":"Review notes","value":"Keep the focus on the work."}]}}"#
        ),
        .init(
            id: "facts.chat", version: 2, guidance: "Two speakers with verbatim turns",
            example:
                #"{"id":"chat","type":"facts","payload":{"style":"chat","items":[{"id":"0","label":"Alex","value":"Do we have the final draft?"},{"id":"1","label":"Sam","value":"Yes. I added the new diagram."},{"id":"2","label":"Alex","value":"Great. I will review it."}]}}"#
        ),
        .init(
            id: "facts.pros", version: 2, guidance: "Use labels Pro or Con; one argument per item",
            example:
                #"{"id":"pros","type":"facts","payload":{"style":"pros","items":[{"id":"0","label":"Pro","value":"Less setup"},{"id":"1","label":"Con","value":"Fewer controls"},{"id":"2","label":"Pro","value":"Lower cost"},{"id":"3","label":"Con","value":"Limited export"}]}}"#
        ),
        .init(
            id: "facts.swimlane", version: 2, guidance: "Lane label and ordered action for each handoff",
            example:
                #"{"id":"swimlane","type":"facts","payload":{"style":"swimlane","items":[{"id":"0","label":"Design","value":"Prepare"},{"id":"1","label":"Engineering","value":"Implement"},{"id":"2","label":"QA","value":"Verify"},{"id":"3","label":"Engineering","value":"Ship"}]}}"#
        ),
        .init(
            id: "facts.org", version: 2,
            guidance: "First entry is lead; remaining entries direct reports. Name and role",
            example:
                #"{"id":"org","type":"facts","payload":{"style":"org","items":[{"id":"0","label":"Ari","value":"Team lead"},{"id":"1","label":"Jo","value":"Design"},{"id":"2","label":"Max","value":"Engineering"},{"id":"3","label":"Lee","value":"Research"}]}}"#
        ),
        .init(
            id: "facts.breadcrumb", version: 2, guidance: "Path components and descriptions from root to leaf",
            example:
                #"{"id":"breadcrumb","type":"facts","payload":{"style":"breadcrumb","items":[{"id":"0","label":"Workspace","value":"All projects"},{"id":"1","label":"Herm","value":"Desktop app"},{"id":"2","label":"Views","value":"Native components"}]}}"#
        ),
        .init(
            id: "facts.release", version: 2, guidance: "One change per item. Use Added, Changed, Fixed or Removed",
            example:
                #"{"id":"release","type":"facts","payload":{"style":"release","items":[{"id":"0","label":"Added","value":"Offline mode"},{"id":"1","label":"Changed","value":"Simpler settings"},{"id":"2","label":"Fixed","value":"Window resizing"}]}}"#
        ),
        .init(
            id: "facts.recipe", version: 2, guidance: "Ingredient and amount for a local preparation checklist",
            example:
                #"{"id":"recipe","type":"facts","payload":{"style":"recipe","items":[{"id":"0","label":"Flour","value":"200 g"},{"id":"1","label":"Water","value":"120 ml"},{"id":"2","label":"Olive oil","value":"1 tbsp"},{"id":"3","label":"Salt","value":"1 pinch"}]}}"#
        ),
        .init(
            id: "facts.contacts", version: 2,
            guidance: "Person and role or contact details. Use only supplied information",
            example:
                #"{"id":"contacts","type":"facts","payload":{"style":"contacts","items":[{"id":"0","label":"Ari Chen","value":"Research"},{"id":"1","label":"Sam Ellis","value":"Engineering"},{"id":"2","label":"Jo Park","value":"Design"}]}}"#
        ),
        .init(
            id: "facts.tabs", version: 2, guidance: "Short tab names with independent content",
            example:
                #"{"id":"tabs","type":"facts","payload":{"style":"tabs","items":[{"id":"0","label":"Overview","value":"Start with the project brief."},{"id":"1","label":"Setup","value":"Choose your workspace."},{"id":"2","label":"Review","value":"Check the final preview."}]}}"#
        ),
        .init(
            id: "breakdown.split", version: 2,
            guidance: "One or more charges in the same currency. Local equal-split estimate",
            example:
                #"{"id":"split","type":"breakdown","payload":{"style":"split","items":[{"id":"0","label":"Dinner","value":62.5},{"id":"1","label":"Drinks","value":14},{"id":"2","label":"Tax","value":6.5}],"unit":"USD"}}"#
        ),
        .init(
            id: "breakdown.scale", version: 2,
            guidance: "Ingredient quantities for one batch. Put individual units in labels",
            example:
                #"{"id":"scale","type":"breakdown","payload":{"style":"scale","items":[{"id":"0","label":"Flour (g)","value":240},{"id":"1","label":"Milk (ml)","value":180},{"id":"2","label":"Eggs","value":2}]}}"#
        ),
        .init(
            id: "breakdown.unitPrice", version: 2,
            guidance: "Price then positive quantity for each offer. Use a shared quantity unit",
            example:
                #"{"id":"unitPrice","type":"breakdown","payload":{"style":"unitPrice","items":[{"id":"0","label":"Small pack","value":6,"second":4},{"id":"1","label":"Family pack","value":15,"second":12},{"id":"2","label":"Bulk box","value":27,"second":24}],"unit":"USD"}}"#
        ),
        .init(
            id: "breakdown.basket", version: 2, guidance: "Unit prices for locally adjusting quantities. No checkout",
            example:
                #"{"id":"basket","type":"breakdown","payload":{"style":"basket","items":[{"id":"0","label":"Notebook","value":6.5},{"id":"1","label":"Pencil","value":1.25},{"id":"2","label":"Pen","value":3}],"unit":"USD"}}"#
        ),
        .init(
            id: "breakdown.budget", version: 2,
            guidance: "Fixed nonnegative expenses with a positive total budget in target. Toggle included costs",
            example:
                #"{"id":"budget","type":"breakdown","payload":{"style":"budget","items":[{"id":"0","label":"Transport","value":125},{"id":"1","label":"Groceries","value":260},{"id":"2","label":"Activities","value":95}],"unit":"USD","target":600}}"#
        ),
        .init(
            id: "breakdown.focus", version: 2,
            guidance: "Ordered whole minute durations. Show cumulative start and end offsets",
            example:
                #"{"id":"focus","type":"breakdown","payload":{"style":"focus","items":[{"id":"0","label":"Brief","value":10},{"id":"1","label":"Workshop","value":40},{"id":"2","label":"Break","value":10},{"id":"3","label":"Discussion","value":25}],"unit":"min"}}"#
        ),
        .init(
            id: "breakdown.standings", version: 2, guidance: "Higher scores rank first. Ties share a rank",
            example:
                #"{"id":"standings","type":"breakdown","payload":{"style":"standings","items":[{"id":"0","label":"Lake","value":42},{"id":"1","label":"Forest","value":48},{"id":"2","label":"Coast","value":38},{"id":"3","label":"Hill","value":38}],"unit":"pts"}}"#
        ),
        .init(
            id: "breakdown.summary", version: 2,
            guidance: "Two or more raw nonnegative observations. Show mean median and range",
            example:
                #"{"id":"summary","type":"breakdown","payload":{"style":"summary","items":[{"id":"0","label":"A","value":12},{"id":"1","label":"B","value":19},{"id":"2","label":"C","value":15},{"id":"3","label":"D","value":45},{"id":"4","label":"E","value":22}],"unit":"ms"}}"#
        ),
        .init(
            id: "facts.habit", version: 2,
            guidance:
                "One habit per label with exactly seven characters for Mon–Sun: 1 done, 0 missed, - not logged. Local changes only",
            example:
                #"{"id":"habit","type":"facts","payload":{"style":"habit","items":[{"id":"0","label":"Walk","value":"11101--"},{"id":"1","label":"Read","value":"10111--"},{"id":"2","label":"Stretch","value":"11001--"}]}}"#
        ),
        .init(
            id: "facts.shortlist", version: 2,
            guidance: "Option and rationale. Local shortlist with a selected-only filter",
            example:
                #"{"id":"shortlist","type":"facts","payload":{"style":"shortlist","items":[{"id":"0","label":"Riverside","value":"Close to the park"},{"id":"1","label":"Market Street","value":"Near the train"},{"id":"2","label":"Hilltop","value":"Quiet evenings"}]}}"#
        ),
        .init(
            id: "facts.order", version: 2, guidance: "Tasks in starting order. Allow local movement up or down",
            example:
                #"{"id":"order","type":"facts","payload":{"style":"order","items":[{"id":"0","label":"Research","value":"Gather sources"},{"id":"1","label":"Draft","value":"Write outline"},{"id":"2","label":"Review","value":"Check citations"}]}}"#
        ),
        .init(
            id: "facts.seating", version: 2,
            guidance:
                "Row label and occupant in left-to-right order. A dash denotes an empty seat. Up to eight seats per row",
            example:
                #"{"id":"seating","type":"facts","payload":{"style":"seating","items":[{"id":"0","label":"A","value":"Lee"},{"id":"1","label":"A","value":"Jo"},{"id":"2","label":"A","value":"Sam"},{"id":"3","label":"B","value":"Ari"},{"id":"4","label":"B","value":"-"},{"id":"5","label":"B","value":"Kai"}]}}"#
        ),
        .init(
            id: "facts.spelling", version: 2,
            guidance: "Hint and single answer word of up to 24 letters. Reveal letters progressively",
            example:
                #"{"id":"spelling","type":"facts","payload":{"style":"spelling","items":[{"id":"0","label":"A fruit","value":"orange"},{"id":"1","label":"A season","value":"winter"},{"id":"2","label":"An ocean","value":"Pacific"}]}}"#
        ),
        .init(
            id: "facts.packing", version: 2, guidance: "Bag name and one item per row. Local check-off per bag",
            example:
                #"{"id":"packing","type":"facts","payload":{"style":"packing","items":[{"id":"0","label":"Carry-on","value":"Passport"},{"id":"1","label":"Carry-on","value":"Charger"},{"id":"2","label":"Daypack","value":"Water bottle"},{"id":"3","label":"Daypack","value":"Sunscreen"}]}}"#
        ),
        .init(
            id: "facts.status", version: 2,
            guidance: "Service and supplied state: Operational, Degraded, Outage or Unknown. Not live monitoring",
            example:
                #"{"id":"status","type":"facts","payload":{"style":"status","items":[{"id":"0","label":"API","value":"Operational"},{"id":"1","label":"Search","value":"Degraded"},{"id":"2","label":"Sync","value":"Operational"},{"id":"3","label":"Reports","value":"Unknown"}]}}"#
        ),
        .init(
            id: "breakdown.overlap", version: 2,
            guidance:
                "One same-day window per person, start and end minutes after midnight in one time zone. Never invent availability.",
            example:
                #"{"id":"overlap","type":"breakdown","payload":{"style":"overlap","items":[{"id":"0","label":"Alex","value":480,"second":780},{"id":"1","label":"Jo","value":630,"second":900},{"id":"2","label":"Sam","value":570,"second":840}]}}"#
        ),
        .init(
            id: "breakdown.weather", version: 2,
            guidance: "Verified daily low and high temperatures with one shared unit, in date order.",
            example:
                #"{"id":"weather","type":"breakdown","payload":{"style":"weather","items":[{"id":"0","label":"Mon","value":-3,"second":5},{"id":"1","label":"Tue","value":1,"second":9},{"id":"2","label":"Wed","value":2,"second":12},{"id":"3","label":"Thu","value":0,"second":7}],"unit":"°C"}}"#
        ),
        .init(
            id: "breakdown.risk", version: 2, guidance: "Likelihood and impact as supplied integer scores from 1 to 5.",
            example:
                #"{"id":"risk","type":"breakdown","payload":{"style":"risk","items":[{"id":"0","label":"Vendor delay","value":4,"second":3},{"id":"1","label":"Scope change","value":3,"second":5},{"id":"2","label":"Data loss","value":1,"second":5},{"id":"3","label":"Rework","value":2,"second":2}]}}"#
        ),
        .init(
            id: "breakdown.tests", version: 2,
            guidance: "Passed then failed counts per suite. Exclude skipped tests; never infer outcomes.",
            example:
                #"{"id":"tests","type":"breakdown","payload":{"style":"tests","items":[{"id":"0","label":"API","value":43,"second":2},{"id":"1","label":"Client","value":30,"second":0},{"id":"2","label":"Integration","value":12,"second":3}]}}"#
        ),
        .init(
            id: "breakdown.burndown", version: 2,
            guidance: "Ordered actual and planned work remaining. Use the same unit throughout.",
            example:
                #"{"id":"burndown","type":"breakdown","payload":{"style":"burndown","items":[{"id":"0","label":"Mon","value":32,"second":32},{"id":"1","label":"Tue","value":27,"second":24},{"id":"2","label":"Wed","value":18,"second":16},{"id":"3","label":"Thu","value":10,"second":8},{"id":"4","label":"Fri","value":4,"second":0}],"unit":"pts"}}"#
        ),
        .init(
            id: "breakdown.dumbbell", version: 2,
            guidance: "Paired nonnegative before and after measurements on one shared scale.",
            example:
                #"{"id":"dumbbell","type":"breakdown","payload":{"style":"dumbbell","items":[{"id":"0","label":"Startup","value":820,"second":410},{"id":"1","label":"Search","value":380,"second":260},{"id":"2","label":"Export","value":570,"second":620}],"unit":"ms"}}"#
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
        Use native planner for editable plans and to-do lists. For calculators without a matching native block, simulations, interactive graphics and tools whose results change with inputs, return a working self-contained HTML surface. Wire inputs to update results immediately.
        Honor explicit requests for plain text, raw code, or another exact format. Carry out project and file work normally. A verified media delivery can stand on its own. Never invent data, actions, status, or execution outcomes.
        """

    private static let referenceGuidance = """
        For shared availability, risks, temperature ranges, sprint burndowns, test counts, native bill splitting, recipe scaling, budgets, shopping, habits, shortlists, rankings, detailed plots, schedules, quizzes, clocks, study cards, agendas, routes, boards, invoices, palettes, directories, editing and other specialized blocks, call herm_reference with surface "herm.generative-ui" if available. If no reference is available, use the basic native formats or a Markdown table.
        """

    private static let writtenGuidance = """
        Use ordinary Markdown for simple written answers. Honor explicit formats, raw code, file requests and opt-outs. Use Markdown pipe tables for lookup, alerts for asides and Mermaid fences for diagrams.
        When asked to visualize, or when the answer reveals a pattern, choice, sequence or interactive task, proactively return one fenced `herm-ui` JSON object with a readable fallback. Use comparisons for tradeoffs, charts for trends (line), breakdown for rankings (styles: funnel for decreasing stages, goals for a common target, composition for a segmented bar), donut for shares of a whole, range for low/high intervals and heatmap for same-unit grids. Use timeline for milestones, graph for dependencies, planner for editable plans and to-do lists, checklist for simple selections, findings for reviews, workflow for test results, sources for research and offline HTML for calculators. Never invent facts, records or results. If data is missing, ask for it. Don't repeat the visual in prose.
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
        if text.contains(/\b(meeting overlap|shared availability)\b/) { return "breakdown.overlap" }
        if text.contains(/\b(temperature outlook|temperature forecast)\b/) { return "breakdown.weather" }
        if text.contains(/\b(risk matrix|risk map)\b/) { return "breakdown.risk" }
        if text.contains(/\b(test suite breakdown|pass.fail breakdown)\b/) { return "breakdown.tests" }
        if text.contains(/\b(sprint burndown|burndown chart)\b/) { return "breakdown.burndown" }
        if text.contains(/\b(dumbbell chart|before and after plot)\b/) { return "breakdown.dumbbell" }
        if text.contains(/\b(bill splitter|split (?:the )?bill)\b/) { return "breakdown.split" }
        if text.contains(/\b(recipe scaler|scale (?:this )?recipe)\b/) { return "breakdown.scale" }
        if text.contains(/\b(unit price comparison|compare unit prices)\b/) { return "breakdown.unitPrice" }
        if text.contains(/\b(shopping basket|shopping cart)\b/) { return "breakdown.basket" }
        if text.contains(/\b(budget planner|spending plan)\b/) { return "breakdown.budget" }
        if text.contains(/\b(time budget|time allocation)\b/) { return "breakdown.focus" }
        if text.contains(/\b(leaderboard|score standings)\b/) { return "breakdown.standings" }
        if text.contains(/\b(statistical summary|summary statistics)\b/) { return "breakdown.summary" }
        if text.contains(/\b(habit tracker|weekly habit grid)\b/) { return "facts.habit" }
        if text.contains(/\b(option shortlist|shortlist options)\b/) { return "facts.shortlist" }
        if text.contains(/\b(priority sorter|reorder priorities)\b/) { return "facts.order" }
        if text.contains(/\b(seating plan|seating chart)\b/) { return "facts.seating" }
        if text.contains(/\b(spelling practice|spelling drill)\b/) { return "facts.spelling" }
        if text.contains(/\b(packing list by bag|grouped packing list)\b/) { return "facts.packing" }
        if text.contains(/\b(service status|uptime snapshot)\b/) { return "facts.status" }
        if text.contains(/\b(scatter ?plot)\b/) { return "breakdown.scatter" }
        if text.contains(/\b(slope chart)\b/) { return "breakdown.slope" }
        if text.contains(/\b(grouped bars?|grouped bar chart)\b/) { return "breakdown.paired" }
        if text.contains(/\b(stacked columns?|stacked bar chart)\b/) { return "breakdown.stacked" }
        if text.contains(/\b(bullet chart)\b/) { return "breakdown.bullet" }
        if text.contains(/\b(population pyramid)\b/) { return "breakdown.pyramid" }
        if text.contains(/\b(gantt( chart)?)\b/) { return "breakdown.gantt" }
        if text.contains(/\b(confidence band)\b/) { return "breakdown.band" }
        if text.contains(/\b(capacity rings)\b/) { return "breakdown.capacity" }
        if text.contains(/\b(itemi[sz]ed invoice|invoice breakdown)\b/) { return "breakdown.invoice" }
        if text.contains(/\b(histogram)\b/) { return "breakdown.histogram" }
        if text.contains(/\b(rank changes)\b/) { return "breakdown.ranks" }
        if text.contains(/\b(star ratings)\b/) { return "breakdown.stars" }
        if text.contains(/\b(poll results)\b/) { return "breakdown.votes" }
        if text.contains(/\b(world clocks?|time zone comparison)\b/) { return "breakdown.clock" }
        if text.contains(/\b(month calendar|monthly calendar)\b/) { return "facts.month" }
        if text.contains(/\b(weekly schedule|week at a glance)\b/) { return "facts.week" }
        if text.contains(/\b(practice quiz|quiz me)\b/) { return "facts.quiz" }
        if text.contains(/\b(matching game|matching exercise)\b/) { return "facts.match" }
        if text.contains(/\b(parallel translation)\b/) { return "facts.bilingual" }
        if text.contains(/\b(quote collection)\b/) { return "facts.quote" }
        if text.contains(/\b(dialogue transcript)\b/) { return "facts.chat" }
        if text.contains(/\b(pros (and|&) cons)\b/) { return "facts.pros" }
        if text.contains(/\b(swimlane diagram)\b/) { return "facts.swimlane" }
        if text.contains(/\b(org chart|organization chart)\b/) { return "facts.org" }
        if text.contains(/\b(breadcrumb trail)\b/) { return "facts.breadcrumb" }
        if text.contains(/\b(release notes)\b/) { return "facts.release" }
        if text.contains(/\b(recipe ingredients|ingredient checklist)\b/) { return "facts.recipe" }
        if text.contains(/\b(contact directory)\b/) { return "facts.contacts" }
        if text.contains(/\b(tabbed guide|tabbed view)\b/) { return "facts.tabs" }
        if text.contains(/\b(waterfall chart)\b/) { return "breakdown.waterfall" }
        if text.contains(/\b(diverging bars)\b/) { return "breakdown.diverging" }
        if text.contains(/\b(lollipop chart)\b/) { return "breakdown.lollipop" }
        if text.contains(/\b(pareto chart)\b/) { return "breakdown.pareto" }
        if text.contains(/\b(waffle chart)\b/) { return "breakdown.waffle" }
        if text.contains(/\b(radial gauges?|gauge chart)\b/) { return "breakdown.gauges" }
        if text.contains(/\b(radar chart)\b/) { return "breakdown.radar" }
        if text.contains(/\b(step chart)\b/) { return "breakdown.step" }
        if text.contains(/\b(running total|cumulative chart)\b/) { return "breakdown.cumulative" }
        if text.contains(/\b(box ?plot)\b/) { return "breakdown.boxplot" }
        if text.contains(/\b(flash ?cards?)\b/) { return "facts.flashcards" }
        if text.contains(/\b(glossary)\b/) { return "facts.glossary" }
        if text.contains(/\b(meeting agenda|timed agenda)\b/) { return "facts.agenda" }
        if text.contains(/\b(route stops|travel itinerary)\b/) { return "facts.route" }
        if text.contains(/\b(keyboard shortcuts?|key bindings)\b/) { return "facts.shortcuts" }
        if text.contains(/\b(colou?r palette)\b/) { return "facts.palette" }
        if text.contains(/\b(kanban( board)?)\b/) { return "facts.kanban" }
        if text.contains(/\b(priority matrix|eisenhower matrix)\b/) { return "facts.quadrant" }
        if text.contains(/\b(wording changes|copy edits)\b/) { return "facts.revisions" }
        if text.contains(/\b(guided walkthrough|step.by.step guide)\b/) { return "facts.walkthrough" }
        // Named formats take precedence over the topic, e.g. “bar chart of visits over time”.
        if text.contains(/\b(bar chart|bar graph)\b/) { return "dataset.chart" }
        if text.contains(/\b(line chart|line graph)\b/) { return "dataset.line" }
        if text.contains(/\barea chart\b/) { return "dataset.area" }
        if text.contains(/\b(point chart|dot plot)\b/) { return "dataset.point" }
        if text.contains(/\b(conversion funnel|sales funnel|funnel chart|funnel plot)\b/) { return "breakdown.funnel" }
        if text.contains(/\b(composition bar|segmented bar|share bar)\b/) { return "breakdown.composition" }
        if text.contains(/\b(goal tracker|progress (towards?|against|to) (.{0,24})?(goals?|targets?))\b/) {
            return "breakdown.goals"
        }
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
