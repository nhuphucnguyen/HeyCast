import AppKit
import SQLite3

/// One assistant exchange. Requests are fire-and-forget: the row is created
/// as soon as the user hits Enter (status "pending"), and the response (or
/// error) is filled in when the agent answers — even across app restarts.
struct AssistantMessage: Identifiable, Equatable {
    enum Status: String { case pending, done, failed }

    let id: Int64
    let agent: String       // display name at send time
    let request: String
    var response: String?
    var error: String?
    /// Raw provider text behind a failure (HTTP status and body).
    var errorDetail: String?
    var status: Status
    let createdAt: Date
    var doneAt: Date?
    var viewedAt: Date?
    /// A screenshot is attached to the conversation's first question; its
    /// bytes load on demand (AssistantStore.imageData(id:)).
    var hasImage: Bool
    /// Earlier finished turns of this conversation, oldest first. The row's
    /// own request/response is always the latest turn.
    var history: [AssistantTurn] = []

    var isUnread: Bool { status != .pending && viewedAt == nil }
    /// The conversation's opening question (inbox row title).
    var title: String { history.first?.request ?? request }
}

/// One finished question/answer pair of a conversation.
struct AssistantTurn: Codable, Equatable {
    let request: String
    let response: String
}

/// SQLite persistence for the assistant inbox (same system-libsqlite3
/// pattern as ClipboardStore). Everything runs on a private serial queue:
/// writes are fire-and-forget, reads complete on the main queue, so a read
/// always sees the writes issued before it.
final class AssistantStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.heycast.assistant-db")

    init() {
        let url = Config.directory.appendingPathComponent("assistant.db")
        try? FileManager.default.createDirectory(at: Config.directory, withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            NSLog("%@", "HeyCast: failed to open assistant db at \(url.path)")
            db = nil
            return
        }
        _ = execute("""
        CREATE TABLE IF NOT EXISTS assistant_messages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            agent TEXT NOT NULL,
            request TEXT NOT NULL,
            response TEXT,
            error TEXT,
            status TEXT NOT NULL CHECK(status IN ('pending','done','failed')),
            created_at INTEGER NOT NULL,
            done_at INTEGER,
            viewed_at INTEGER,
            image_data BLOB
        );
        CREATE INDEX IF NOT EXISTS idx_assistant_created ON assistant_messages(created_at DESC);
        """)
        _ = execute("ALTER TABLE assistant_messages ADD COLUMN image_data BLOB")
        _ = execute("ALTER TABLE assistant_messages ADD COLUMN history TEXT")
        _ = execute("ALTER TABLE assistant_messages ADD COLUMN error_detail TEXT")
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private func execute(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    func insert(agent: String, request: String, imageData: Data?, completion: @escaping (Int64?) -> Void) {
        queue.async { [weak self] in
            var rowID: Int64?
            defer { DispatchQueue.main.async { completion(rowID) } }
            guard let self, let db = self.db else { return }
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO assistant_messages (agent, request, status, created_at, image_data)
            VALUES (?,?, 'pending', ?, ?)
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, agent, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, request, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int64(stmt, 3, Int64(Date().timeIntervalSince1970 * 1000))
            if let imageData {
                _ = imageData.withUnsafeBytes { buf in
                    sqlite3_bind_blob(stmt, 4, buf.baseAddress, Int32(buf.count), SQLITE_TRANSIENT)
                }
            } else {
                sqlite3_bind_null(stmt, 4)
            }
            if sqlite3_step(stmt) == SQLITE_DONE {
                rowID = sqlite3_last_insert_rowid(db)
            }
        }
    }

    /// `note` carries a non-fatal warning (e.g. "image not sent") shown with
    /// the finished response.
    func updateResponse(id: Int64, response: String, note: String? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            if let note {
                exec("UPDATE assistant_messages SET response = ?, error = ?, error_detail = NULL, status = 'done', done_at = ? WHERE id = ?",
                     [response, note, String(Int64(Date().timeIntervalSince1970 * 1000)), String(id)])
            } else {
                exec("UPDATE assistant_messages SET response = ?, error = NULL, error_detail = NULL, status = 'done', done_at = ? WHERE id = ?",
                     [response, String(Int64(Date().timeIntervalSince1970 * 1000)), String(id)])
            }
        }
    }

    /// Stores the in-progress streamed text; the row stays "pending" until
    /// updateResponse/updateError finalize it.
    func updatePartial(id: Int64, response: String) {
        queue.async { [weak self] in
            guard let self else { return }
            exec("UPDATE assistant_messages SET response = ? WHERE id = ? AND status = 'pending'",
                 [response, String(id)])
        }
    }

    func updateError(id: Int64, error: String, detail: String?) {
        queue.async { [weak self] in
            guard let self else { return }
            exec("UPDATE assistant_messages SET error = ?, error_detail = ?, status = 'failed', done_at = ? WHERE id = ?",
                 [String(error.prefix(500)), detail.map { String($0.prefix(4000)) },
                  String(Int64(Date().timeIntervalSince1970 * 1000)), String(id)])
        }
    }

    /// Follow-up in a conversation: the finished turn moves into `history`
    /// and the row goes back to pending with the new question.
    func appendTurn(id: Int64, history: [AssistantTurn], request: String) {
        guard let json = try? JSONEncoder().encode(history),
              let historyText = String(data: json, encoding: .utf8) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            exec("""
            UPDATE assistant_messages SET history = ?, request = ?, response = NULL, error = NULL, error_detail = NULL,
                status = 'pending', done_at = NULL, viewed_at = NULL WHERE id = ?
            """, [historyText, request, String(id)])
        }
    }

    /// Puts a row back into the send queue (Retry).
    func reset(id: Int64) {
        queue.async { [weak self] in
            guard let self else { return }
            exec("UPDATE assistant_messages SET response = NULL, error = NULL, error_detail = NULL, status = 'pending', done_at = NULL WHERE id = ?",
                 [String(id)])
        }
    }

    func markViewed(id: Int64) {
        queue.async { [weak self] in
            guard let self else { return }
            exec("UPDATE assistant_messages SET viewed_at = ? WHERE id = ? AND viewed_at IS NULL",
                 [String(Int64(Date().timeIntervalSince1970 * 1000)), String(id)])
        }
    }

    func delete(id: Int64) {
        queue.async { [weak self] in
            guard let self else { return }
            exec("DELETE FROM assistant_messages WHERE id = ?", [String(id)])
        }
    }

    /// The newest conversations (without image bytes) and the unread count.
    func load(limit: Int = 100, completion: @escaping ([AssistantMessage], Int) -> Void) {
        queue.async { [weak self] in
            let messages = self?.fetchMessages(limit: limit) ?? []
            let unread = self?.fetchUnreadCount() ?? 0
            DispatchQueue.main.async { completion(messages, unread) }
        }
    }

    func imageData(id: Int64) async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                var data: Data?
                defer { continuation.resume(returning: data) }
                guard let self, let db = self.db else { return }
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, "SELECT image_data FROM assistant_messages WHERE id = ?",
                                         -1, &stmt, nil) == SQLITE_OK else { return }
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, id)
                if sqlite3_step(stmt) == SQLITE_ROW, let blob = sqlite3_column_blob(stmt, 0) {
                    data = Data(bytes: blob, count: Int(sqlite3_column_bytes(stmt, 0)))
                }
            }
        }
    }

    private func fetchMessages(limit: Int) -> [AssistantMessage] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let sql = """
        SELECT id, agent, request, response, error, status, created_at, done_at, viewed_at,
               image_data IS NOT NULL, history, error_detail
        FROM assistant_messages ORDER BY created_at DESC LIMIT ?
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(limit))

        var messages: [AssistantMessage] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let agent = String(cString: sqlite3_column_text(stmt, 1))
            let request = String(cString: sqlite3_column_text(stmt, 2))
            let response = sqlite3_column_text(stmt, 3).map { String(cString: $0) }
            let error = sqlite3_column_text(stmt, 4).map { String(cString: $0) }
            let status = AssistantMessage.Status(rawValue: String(cString: sqlite3_column_text(stmt, 5))) ?? .failed
            let created = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 6)) / 1000)
            let doneAt = sqlite3_column_type(stmt, 7) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 7)) / 1000)
            let viewedAt = sqlite3_column_type(stmt, 8) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 8)) / 1000)
            let hasImage = sqlite3_column_int(stmt, 9) != 0
            var history: [AssistantTurn] = []
            if let text = sqlite3_column_text(stmt, 10),
               let decoded = try? JSONDecoder().decode([AssistantTurn].self, from: Data(String(cString: text).utf8)) {
                history = decoded
            }
            let errorDetail = sqlite3_column_text(stmt, 11).map { String(cString: $0) }
            messages.append(AssistantMessage(id: id, agent: agent, request: request, response: response,
                                             error: error, errorDetail: errorDetail, status: status, createdAt: created,
                                             doneAt: doneAt, viewedAt: viewedAt, hasImage: hasImage,
                                             history: history))
        }
        return messages
    }

    private func fetchUnreadCount() -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM assistant_messages WHERE status != 'pending' AND viewed_at IS NULL",
                                 -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func exec(_ sql: String, _ args: [String?]) {
        var stmt: OpaquePointer?
        guard let db, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        for (index, arg) in args.enumerated() {
            if let arg {
                sqlite3_bind_text(stmt, Int32(index + 1), arg, -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(stmt, Int32(index + 1))
            }
        }
        _ = sqlite3_step(stmt)
    }
}
