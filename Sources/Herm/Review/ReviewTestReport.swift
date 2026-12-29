import Foundation

struct ReviewTestCase: Identifiable, Equatable, Sendable {
    let id: Int
    let suite: String
    let name: String
    var assertion: String?
    var skipped = false
    var key: [String] { [suite, name] }
    var status: String { assertion != nil ? "Failed" : skipped ? "Skipped" : "Passed" }
}

/// Accept bounded UTF-8 JUnit reports only. Do not resolve entities or retain stdout and stderr.
final class ReviewTestReport: NSObject, XMLParserDelegate {
    private var suites: [String] = []
    private var cases: [ReviewTestCase] = []
    private var active = false
    private var failure = false
    private var invalid = false

    static func read(_ data: Data) -> [ReviewTestCase]? {
        guard data.count <= 2_000_000, let text = String(data: data, encoding: .utf8),
            !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY"), !text.contains("\0")
        else { return nil }
        let delegate = ReviewTestReport()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), !delegate.invalid, !delegate.cases.isEmpty else { return nil }
        return delegate.cases
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes: [String: String] = [:]
    ) {
        switch elementName {
        case "testsuite": suites.append(String((attributes["name"] ?? "Unnamed suite").prefix(240)))
        case "testcase":
            guard !active, let suite = suites.last, let name = attributes["name"], cases.count < 5000 else {
                invalid = true
                parser.abortParsing()
                return
            }
            active = true
            let group = [suite, attributes["classname"]].compactMap { $0 }.joined(separator: " / ")
            cases.append(
                ReviewTestCase(id: cases.count, suite: String(group.prefix(480)), name: String(name.prefix(500))))
        case "failure", "error":
            guard active else { return }
            failure = true
            cases[cases.count - 1].assertion = String((attributes["message"] ?? elementName).prefix(4096)) + "\n"
        case "skipped": if active { cases[cases.count - 1].skipped = true }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard failure, let prior = cases.last?.assertion, prior.count < 8192 else { return }
        cases[cases.count - 1].assertion = prior + String(string.prefix(8192 - prior.count))
    }
    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        if let text = String(data: block, encoding: .utf8) { self.parser(parser, foundCharacters: text) }
    }
    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
    ) {
        if elementName == "testsuite" { _ = suites.popLast() }
        if elementName == "testcase" { active = false }
        if elementName == "failure" || elementName == "error" { failure = false }
    }
}
