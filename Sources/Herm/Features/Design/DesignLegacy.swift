import Foundation
import SQLite3

/// One-time import of artwork from the 1.2.0 integration. The old database
/// stays read-only. The first native revision starts a fresh undo history.
enum DesignLegacy {
    static func migrate(
        to file: DesignFile, profile: String, session: String,
        home: URL = HermesDesktopPluginCatalog.defaultHome()
    ) throws {
        guard !FileManager.default.fileExists(atPath: file.url.path),
            ![".", "..", ""].contains(profile), !profile.contains("/")
        else { return }
        let folder = profile == "default" ? home : home.appendingPathComponent("profiles/\(profile)")
        let source = folder.appendingPathComponent("plugin-data/agent-plugin-herm-26bbd553/design.sqlite")
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(source.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw DesignFailure.unavailable
        }
        // json_each retains the insertion order used to draw the original layers.
        let query = """
            SELECT rev, (SELECT json_group_array(json(value)) FROM json_each(scene))
            FROM scenes WHERE chat = ?
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK,
            sqlite3_bind_text(statement, 1, session, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                == SQLITE_OK
        else { throw DesignFailure.unavailable }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return }
        guard status == SQLITE_ROW, let json = sqlite3_column_text(statement, 1) else {
            throw DesignFailure.unavailable
        }
        let data = Data(bytes: json, count: Int(sqlite3_column_bytes(statement, 1)))
        let nodes = try JSONDecoder().decode([DesignNode].self, from: data)
        let revision = Int(sqlite3_column_int64(statement, 0))
        _ = try file.transact { document in
            guard document.revision == 0 else { return }
            document = DesignDocument(revision: revision, nodes: nodes)
        }
    }
}
