import Foundation
import SoniqueCore
import SoniqueDSP
import SQLite3

/// Imports Audacity 3.x `.aup3` projects (and `.aup4`, which keeps the same SQLite schema:
/// `project`/`autosave` dict+doc blobs and `sampleblocks`) into a Sonique `Project`.
public enum AudacityProjectImport {
    /// Audacity's SQLite `application_id` ("AUDY").
    static let applicationID: Int32 = 0x4155_4459
    /// Audacity sample formats as stored in `sampleblocks.sampleformat`.
    static let int16Format: Int64 = 0x0002_0001
    static let int24Format: Int64 = 0x0004_0001
    static let floatFormat: Int64 = 0x0004_000F

    public enum ImportError: Error, LocalizedError, Equatable {
        case notAudacityProject
        case noProjectDocument
        case missingBlock(Int64)
        case database(String)

        public var errorDescription: String? {
            switch self {
            case .notAudacityProject: "The file is not an Audacity project."
            case .noProjectDocument: "The Audacity project contains no saved document."
            case let .missingBlock(id): "The Audacity project is missing sample block \(id)."
            case let .database(msg): "The Audacity project could not be read: \(msg)"
            }
        }
    }

    /// True for `.aup3`/`.aup4` SQLite files carrying Audacity's application ID and schema.
    public static func canImport(_ url: URL) -> Bool {
        guard ["aup3", "aup4"].contains(url.pathExtension.lowercased()) else { return false }
        guard let db = try? AudacityDatabase(url: url) else { return false }
        return db.isAudacityProject
    }

    public static func importAUP3(from url: URL, store: BlockStore) throws -> Project {
        let db = try AudacityDatabase(url: url)
        guard db.isAudacityProject else { throw ImportError.notAudacityProject }
        guard let (dict, doc) = db.document() else { throw ImportError.noProjectDocument }
        let root = try AudacityBinaryXML.decode(dict: dict, doc: doc)
        guard root.name == "project" else { throw ImportError.notAudacityProject }
        let signpost = ioSignposter.beginInterval("AUP3 import")
        defer { ioSignposter.endInterval("AUP3 import", signpost) }
        return try AudacityProjectConverter(db: db, store: store).convert(root)
    }
}

/// Read-only access to an Audacity project database.
final class AudacityDatabase {
    private var db: OpaquePointer?
    private var blockStatement: OpaquePointer?

    init(url: URL) throws {
        let status = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
        guard status == SQLITE_OK, db != nil else {
            sqlite3_close(db)
            throw AudacityProjectImport.ImportError.database(String(cString: sqlite3_errstr(status)))
        }
        // The file is someone else's: its schema may not call functions with side effects.
        sqlite3_exec(db, "PRAGMA trusted_schema = OFF;", nil, nil, nil)
    }

    deinit {
        sqlite3_finalize(blockStatement)
        sqlite3_close(db)
    }

    private func scalar(_ sql: String) -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(stmt, 0)
    }

    var isAudacityProject: Bool {
        guard let id = scalar("PRAGMA application_id;"), Int32(truncatingIfNeeded: id) == AudacityProjectImport.applicationID else { return false }
        return scalar("SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name IN ('project','sampleblocks');") == 2
    }

    /// `dict` and `doc` of the autosave row if present (Audacity recovers it first), else of the project row.
    func document() -> (Data, Data)? {
        for table in ["autosave", "project"] {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT dict, doc FROM \(table) WHERE id = 1;", -1, &stmt, nil) == SQLITE_OK else { continue }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                let dict = blob(stmt, 0)
                let doc = blob(stmt, 1)
                if !doc.isEmpty { return (dict, doc) }
            }
        }
        return nil
    }

    private func blob(_ stmt: OpaquePointer?, _ column: Int32) -> Data {
        let n = Int(sqlite3_column_bytes(stmt, column))
        guard n > 0, let p = sqlite3_column_blob(stmt, column) else { return Data() }
        return Data(bytes: p, count: n)
    }

    /// Decodes one stored block to Float32.
    func samples(block id: Int64) throws -> [Float] {
        if blockStatement == nil {
            guard sqlite3_prepare_v2(db, "SELECT sampleformat, samples FROM sampleblocks WHERE blockid = ?1;", -1, &blockStatement, nil) == SQLITE_OK else {
                throw AudacityProjectImport.ImportError.database(String(cString: sqlite3_errmsg(db)))
            }
        }
        sqlite3_reset(blockStatement)
        sqlite3_bind_int64(blockStatement, 1, id)
        guard sqlite3_step(blockStatement) == SQLITE_ROW else { throw AudacityProjectImport.ImportError.missingBlock(id) }
        let format = sqlite3_column_int64(blockStatement, 0)
        let bytes = blob(blockStatement, 1)
        return bytes.withUnsafeBytes { raw -> [Float] in
            switch format {
            case AudacityProjectImport.int16Format:
                return (0..<(raw.count / 2)).map { Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32768 }
            case AudacityProjectImport.int24Format:
                return (0..<(raw.count / 4)).map { Float(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self))) / 8_388_608 }
            default:
                return (0..<(raw.count / 4)).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
            }
        }
    }
}
