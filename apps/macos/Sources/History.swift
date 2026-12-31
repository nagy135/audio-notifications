import Foundation
import SQLite3

struct HistoryMessage: Identifiable {
    let id: String
    let receivedAt: Date
    let text: String
    let threadId: String?
    let threadTitle: String?
    var environmentId: String?
    var projectId: String?
    var projectName: String?
    var colorIndex: Int?

    var threadURL: URL? { T3Link.url(environmentId: environmentId, threadId: threadId) }

    var displayText: String {
        guard let threadTitle, !threadTitle.isEmpty else { return text }
        let prefix = "\(threadTitle) update,"
        guard text.hasPrefix(prefix) else { return text }
        let body = text.dropFirst(prefix.count).drop(while: { $0.isWhitespace })
        return body.isEmpty ? text : String(body)
    }

    init(_ message: IncomingMessage, at date: Date = Date()) {
        id = message.id
        receivedAt = date
        text = message.text
        threadId = message.threadId
        threadTitle = message.threadTitle
        environmentId = message.environmentId
        projectId = message.projectId
        projectName = message.projectName
    }

    /// Number threads by first appearance so each keeps its color as messages arrive.
    static func threadColors(_ newestFirst: [Self]) -> [String: Int] {
        var colors = [String: Int]()
        for message in newestFirst.reversed() {
            if let id = message.threadId, colors[id] == nil { colors[id] = colors.count }
        }
        return colors
    }

    /// The latest known T3 Code environment of each thread. Older messages can inherit it.
    static func threadEnvironments(_ newestFirst: [Self]) -> [String: String] {
        var environments = [String: String]()
        for message in newestFirst {
            if let id = message.threadId, environments[id] == nil { environments[id] = message.environmentId }
        }
        return environments
    }

    init(row: OpaquePointer) {
        func string(_ i: Int32) -> String? {
            guard let bytes = sqlite3_column_text(row, i) else { return nil }
            return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(row, i))), as: UTF8.self)
        }
        id = string(0) ?? ""
        receivedAt = Date(timeIntervalSince1970: sqlite3_column_double(row, 1))
        text = string(2) ?? ""
        threadId = string(3)
        threadTitle = string(4)
        projectId = string(5)
        projectName = string(6)
        environmentId = string(7)
    }
}

enum HistoryMode: String, CaseIterable {
    case project = "Project", thread = "Thread", arrival = "Arrival"
}

struct HistoryDay: Identifiable {
    struct Group: Identifiable {
        enum Key: Hashable { case project(String?), thread(String), single(String) }
        let id: Key
        var messages: [HistoryMessage]
    }

    let id: Date
    var groups: [Group]

    static func timeline(_ newestFirst: [HistoryMessage], query: String, mode: HistoryMode, calendar: Calendar = .current) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let colors = HistoryMessage.threadColors(newestFirst)
        let environments = HistoryMessage.threadEnvironments(newestFirst)
        var projects = [String: HistoryMessage]()
        for message in newestFirst.reversed() {
            if let id = message.threadId, message.projectName != nil { projects[id] = message }
        }
        // First appearance in reverse receipt order determines the group's position.
        var days = [Date: HistoryDay]()
        var indices = [Date: [Group.Key: Int]]()
        for var message in newestFirst {
            if let thread = message.threadId {
                message.colorIndex = colors[thread]
                message.environmentId = message.environmentId ?? environments[thread]
                // Older messages can inherit a project from a later delivery in the same thread.
                if message.projectName == nil, let known = projects[thread] {
                    message.projectId = known.projectId
                    message.projectName = known.projectName
                }
            }
            if !term.isEmpty && ![message.text, message.threadId, message.threadTitle, message.projectName].contains(where: {
                $0?.localizedCaseInsensitiveContains(term) == true
            }) { continue }
            let day = calendar.startOfDay(for: message.receivedAt)
            let key: Group.Key
            switch mode {
            case .project:
                key = .project(message.projectId.map { "id:" + $0 } ?? message.projectName.map { "name:" + $0 })
            case .thread: key = message.threadId.map(Group.Key.thread) ?? .single(message.id)
            case .arrival: key = .single(message.id)
            }
            if let index = indices[day]?[key] {
                days[day]?.groups[index].messages.append(message)
            } else {
                indices[day, default: [:]][key] = days[day]?.groups.count ?? 0
                days[day, default: HistoryDay(id: day, groups: [])].groups.append(
                    Group(id: key, messages: [message]))
            }
        }
        return days.values.sorted { $0.id > $1.id }
    }

    func age(on now: Date, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: id, to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...(-1): return ""
        case 0: return "Today"
        case 1: return "Yesterday"
        case 7: return "1 week ago"
        case let n where n % 7 == 0: return "\(n / 7) weeks ago"
        default: return "\(days) days ago"
        }
    }
}

// Keep text independently of the 200 delivery receipts and the evictable audio cache.
final class HistoryStore {
    private let db: OpaquePointer
    private static let failure = ClientError.message("Could not access message history. Check available disk space.")

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var handle: OpaquePointer?
        guard sqlite3_open(directory.appendingPathComponent("messages.sqlite").path, &handle) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            throw Self.failure
        }
        db = handle
        let schema = """
            CREATE TABLE IF NOT EXISTS messages (
                seq INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, received_at REAL NOT NULL,
                body TEXT NOT NULL, thread_id TEXT, thread_title TEXT
            )
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { throw Self.failure }
        for column in ["project_id", "project_name", "environment_id"] {
            if sqlite3_table_column_metadata(db, nil, "messages", column, nil, nil, nil, nil, nil) != SQLITE_OK {
                let sql = "ALTER TABLE messages ADD COLUMN \(column) TEXT"
                guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Self.failure }
            }
        }
    }

    deinit { sqlite3_close(db) }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Self.failure }
        return statement
    }

    func insert(_ message: HistoryMessage) throws -> Bool {
        let statement = try prepare("""
            INSERT INTO messages (id, received_at, body, thread_id, thread_title, project_id, project_name, environment_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO NOTHING
            """)
        defer { sqlite3_finalize(statement) }
        for (index, value) in [(1, message.id), (3, message.text), (4, message.threadId), (5, message.threadTitle),
                               (6, message.projectId), (7, message.projectName), (8, message.environmentId)] {
            if let value {
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                guard sqlite3_bind_text(statement, Int32(index), value, Int32(value.utf8.count), transient) == SQLITE_OK
                else { throw Self.failure }
            }
        }
        guard sqlite3_bind_double(statement, 2, message.receivedAt.timeIntervalSince1970) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_DONE else { throw Self.failure }
        return sqlite3_changes(db) == 1
    }

    func all() throws -> [HistoryMessage] {
        let statement = try prepare("SELECT id, received_at, body, thread_id, thread_title, project_id, project_name, environment_id FROM messages ORDER BY seq DESC")
        defer { sqlite3_finalize(statement) }
        var result = [HistoryMessage]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: result.append(HistoryMessage(row: statement))
            case SQLITE_DONE: return result
            default: throw Self.failure
            }
        }
    }
}

actor ReplayCache {
    private let directory: URL
    private let limit: Int
    init(directory: URL, limit: Int = 32 * 1024 * 1024) {
        self.directory = directory
        self.limit = limit
    }

    func audio(for id: String) -> Data? {
        guard UUID(uuidString: id) != nil else { return nil }
        return try? Data(contentsOf: directory.appendingPathComponent(id).appendingPathExtension("wav"))
    }

    func save(_ data: Data, for id: String) {
        guard UUID(uuidString: id) != nil, data.count <= limit else { return }
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            let target = directory.appendingPathComponent(id).appendingPathExtension("wav")
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
            let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
                .filter { $0.pathExtension == "wav" && $0.lastPathComponent != target.lastPathComponent }
                .map { ($0, try $0.resourceValues(forKeys: keys)) }
                .sorted { ($0.1.contentModificationDate ?? .distantPast) > ($1.1.contentModificationDate ?? .distantPast) }
            var size = data.count
            for (file, values) in files {
                size += values.fileSize ?? 0
                if size > limit { try manager.removeItem(at: file) }
            }
            try data.write(to: target, options: .atomic)
        } catch { /* Replay can always use the local voice. */ }
    }
}
