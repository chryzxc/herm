import Testing

@testable import Herm

struct RepositoryUniverseTests {
    @Test func folderAndActivityFiltersDoNotInferGitStatus() {
        let paths = ["main.ts", "src/main.ts", "src/test/main.ts", "src/helper.ts"]
        let reports = [ReportedFileActivity(worker: "one", paths: ["src/helper.ts"])]
        let map = RepositoryUniverseMap(paths: paths, indices: [:], root: "/project", reports: reports)
        #expect(map.visible(folder: "", query: "", activeOnly: false, statuses: nil) == [paths[0]])
        #expect(map.visible(folder: "src", query: "MAIN", activeOnly: false, statuses: nil) == [paths[1]])
        #expect(map.visible(folder: nil, query: "", activeOnly: true, statuses: nil) == [paths[3]])
        let activity = map.visible(folder: "src", query: "", activeOnly: true, statuses: [paths[1]: "added"])
        #expect(activity == [paths[1], paths[3]])
    }

    @Test func exactReportsAndUniqueImports() {
        let paths = ["ui/main.ts", "core/data.ts", "other/data.ts"]
        let index = RepositorySourceIndex(path: paths[0], source: "import { data } from '../core/data'")
        let reports = [
            ReportedFileActivity(worker: "one", paths: ["/project/core/data.ts", "core/data.ts"]),
            ReportedFileActivity(worker: "two", paths: ["/elsewhere/other/data.ts", "main.ts"]),
        ]
        var map = RepositoryUniverseMap(
            paths: paths, indices: [index.path: index], root: "/project", reports: reports)
        #expect(map.workers == [paths[1]: ["one"]])
        map.updateWorkers(root: "/project", reports: [])
        #expect(map.workers.isEmpty)
        #expect(map.imports[paths[0]] == [paths[1]])
        let ambiguous = RepositoryUniverseMap(
            paths: paths + ["core/data.js"], indices: [index.path: index], root: "/project", reports: [])
        #expect(ambiguous.imports[paths[0]]?.isEmpty == true)
        #expect(ambiguous.workers.isEmpty)
    }
}
