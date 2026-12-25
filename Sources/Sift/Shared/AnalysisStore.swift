import Foundation
import SQLite3
import SiftCore

/// What Sift remembers about one photo between launches.
struct AnalysisRecord: Sendable {
    var id: String
    var signature: String
    var filename: String
    var uti: String
    var fileSize: Int64
    var metrics: ImageMetrics
    var aesthetics: Float?
    var isUtility: Bool?
    /// nil for results from older versions of Sift; the next scan adds it.
    var blur: BlurMeasure?
}

/// Per-photo analysis cache in SQLite (Application Support/Sift/analysis.sqlite).
/// Only new or changed photos are analysed on later scans.
final class AnalysisStore: @unchecked Sendable {
    /// Bump when analysis changes so older cached results are recomputed.
    static let version: Int32 = 1

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "sift.analysis-store")
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static var defaultURL: URL {
        let base = SupportFolder.url
        return base.appendingPathComponent("analysis.sqlite")
    }

    init(url: URL = AnalysisStore.defaultURL) {
        if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            db = nil
            return
        }
        exec("PRAGMA journal_mode=WAL")
        exec("PRAGMA synchronous=NORMAL")
        exec("""
            CREATE TABLE IF NOT EXISTS analysis (
              id TEXT PRIMARY KEY, sig TEXT NOT NULL, ver INTEGER NOT NULL,
              filename TEXT, uti TEXT, size INTEGER, metrics BLOB NOT NULL,
              aesthetics REAL, utility INTEGER, thumb BLOB, fp BLOB)
            """)
        // Added later; fails harmlessly when the column is already there.
        exec("ALTER TABLE analysis ADD COLUMN blur BLOB")
        exec("CREATE TABLE IF NOT EXISTS shots \(Self.shotsSchema)")
        exec("CREATE TABLE IF NOT EXISTS checks \(Self.checksSchema)")
    }

    /// Faces and detail of photos in a series, and subjects of suspicious photos.
    private static let shotsSchema = "(id TEXT PRIMARY KEY, sig TEXT NOT NULL, data BLOB NOT NULL)"
    /// Close-up comparisons of two photos.
    private static let checksSchema = """
        (a TEXT NOT NULL, b TEXT NOT NULL, turns INTEGER NOT NULL, sigA TEXT NOT NULL, sigB TEXT NOT NULL,
         mean REAL NOT NULL, worst REAL NOT NULL, changed REAL NOT NULL, PRIMARY KEY (a, b, turns))
        """

    deinit { sqlite3_close(db) }

    private func exec(_ sql: String) { sqlite3_exec(db, sql, nil, nil, nil) }

    /// All cached records of the current analysis version (without the bulky thumbnails and feature prints).
    func loadRecords() -> [String: AnalysisRecord] {
        queue.sync {
            var out: [String: AnalysisRecord] = [:]
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT id, sig, filename, uti, size, metrics, aesthetics, utility, blur FROM analysis WHERE ver = ?", -1, &stmt, nil) == SQLITE_OK else { return out }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Self.version)
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let id = text(stmt, 0), let sig = text(stmt, 1), let metrics = decodeMetrics(blob(stmt, 5)) else { continue }
                out[id] = AnalysisRecord(id: id, signature: sig, filename: text(stmt, 2) ?? "", uti: text(stmt, 3) ?? "",
                                         fileSize: sqlite3_column_int64(stmt, 4), metrics: metrics,
                                         aesthetics: sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : Float(sqlite3_column_double(stmt, 6)),
                                         isUtility: sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : sqlite3_column_int(stmt, 7) != 0,
                                         blur: decodeBlur(blob(stmt, 8)))
            }
            return out
        }
    }

    /// Thumbnails and feature prints for grouping.
    func loadGroupingData() -> [String: (thumb: [UInt8]?, print: [Float]?)] {
        queue.sync {
            var out: [String: (thumb: [UInt8]?, print: [Float]?)] = [:]
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT id, thumb, fp FROM analysis WHERE ver = ?", -1, &stmt, nil) == SQLITE_OK else { return out }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Self.version)
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let id = text(stmt, 0) else { continue }
                let thumb = blob(stmt, 1).map { [UInt8]($0) }
                let print: [Float]? = blob(stmt, 2).map { data in
                    data.withUnsafeBytes { raw in raw.bindMemory(to: Float16.self).map { Float($0) } }
                }
                out[id] = (thumb, print)
            }
            return out
        }
    }

    func save(_ entries: [(record: AnalysisRecord, thumb: [UInt8], print: [Float]?)]) {
        guard !entries.isEmpty else { return }
        queue.sync {
            exec("BEGIN")
            var stmt: OpaquePointer?
            let sql = "INSERT OR REPLACE INTO analysis (id, sig, ver, filename, uti, size, metrics, aesthetics, utility, thumb, fp, blur) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { exec("ROLLBACK"); return }
            defer { sqlite3_finalize(stmt) }
            for (r, thumb, print) in entries {
                sqlite3_reset(stmt)
                sqlite3_bind_text(stmt, 1, r.id, -1, Self.transient)
                sqlite3_bind_text(stmt, 2, r.signature, -1, Self.transient)
                sqlite3_bind_int(stmt, 3, Self.version)
                sqlite3_bind_text(stmt, 4, r.filename, -1, Self.transient)
                sqlite3_bind_text(stmt, 5, r.uti, -1, Self.transient)
                sqlite3_bind_int64(stmt, 6, r.fileSize)
                let m = encodeMetrics(r.metrics)
                _ = m.withUnsafeBytes { sqlite3_bind_blob(stmt, 7, $0.baseAddress, Int32($0.count), Self.transient) }
                if let a = r.aesthetics { sqlite3_bind_double(stmt, 8, Double(a)) } else { sqlite3_bind_null(stmt, 8) }
                if let u = r.isUtility { sqlite3_bind_int(stmt, 9, u ? 1 : 0) } else { sqlite3_bind_null(stmt, 9) }
                _ = thumb.withUnsafeBytes { sqlite3_bind_blob(stmt, 10, $0.baseAddress, Int32($0.count), Self.transient) }
                if let print {
                    let half = print.map { Float16($0) }
                    _ = half.withUnsafeBytes { sqlite3_bind_blob(stmt, 11, $0.baseAddress, Int32($0.count), Self.transient) }
                } else { sqlite3_bind_null(stmt, 11) }
                bindBlur(stmt, 12, r.blur)
                sqlite3_step(stmt)
            }
            exec("COMMIT")
        }
    }

    func delete(ids: [String]) {
        guard !ids.isEmpty else { return }
        queue.sync {
            exec("BEGIN")
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM analysis WHERE id = ?", -1, &stmt, nil) == SQLITE_OK {
                for id in ids {
                    sqlite3_reset(stmt)
                    sqlite3_bind_text(stmt, 1, id, -1, Self.transient)
                    sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
            }
            exec("COMMIT")
        }
    }

    // MARK: - Second looks

    /// Adds the blur measurement to results from an older version.
    func saveBlur(_ entries: [(id: String, blur: BlurMeasure)]) {
        write("UPDATE analysis SET blur = ? WHERE id = ?", entries) { stmt, e in
            self.bindBlur(stmt, 1, e.blur)
            sqlite3_bind_text(stmt, 2, e.id, -1, Self.transient)
        }
    }

    func saveShots(_ entries: [(id: String, signature: String, quality: ShotQuality)]) {
        let encoder = JSONEncoder()
        write("INSERT OR REPLACE INTO shots (id, sig, data) VALUES (?,?,?)", entries) { stmt, e in
            sqlite3_bind_text(stmt, 1, e.id, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, e.signature, -1, Self.transient)
            let data = (try? encoder.encode(e.quality)) ?? Data()
            _ = data.withUnsafeBytes { sqlite3_bind_blob(stmt, 3, $0.baseAddress, Int32($0.count), Self.transient) }
        }
    }

    func saveChecks(_ entries: [(pair: PairCandidate, sigA: String, sigB: String, difference: PairDifference)]) {
        write("INSERT OR REPLACE INTO checks (a, b, turns, sigA, sigB, mean, worst, changed) VALUES (?,?,?,?,?,?,?,?)", entries) { stmt, e in
            for (i, s) in [e.pair.a, e.pair.b].enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), s, -1, Self.transient) }
            sqlite3_bind_int(stmt, 3, Int32(e.pair.turns))
            sqlite3_bind_text(stmt, 4, e.sigA, -1, Self.transient)
            sqlite3_bind_text(stmt, 5, e.sigB, -1, Self.transient)
            for (i, v) in [e.difference.mean, e.difference.worst, e.difference.changed].enumerated() { sqlite3_bind_double(stmt, Int32(6 + i), Double(v)) }
        }
    }

    /// Second looks that still fit their photos: `signatures` is what each photo looks like now.
    func loadShots(_ signatures: [String: String]) -> [String: ShotQuality] {
        queue.sync {
            var out: [String: ShotQuality] = [:]
            let decoder = JSONDecoder()
            read("SELECT id, sig, data FROM shots") { stmt in
                guard let id = text(stmt, 0), let sig = text(stmt, 1), signatures[id] == sig, let data = blob(stmt, 2) else { return }
                out[id] = try? decoder.decode(ShotQuality.self, from: data)
            }
            return out
        }
    }

    func loadChecks(_ signatures: [String: String]) -> [PairCandidate: PairDifference] {
        queue.sync {
            var out: [PairCandidate: PairDifference] = [:]
            read("SELECT a, b, turns, sigA, sigB, mean, worst, changed FROM checks") { stmt in
                guard let a = text(stmt, 0), let b = text(stmt, 1), signatures[a] == text(stmt, 3), signatures[b] == text(stmt, 4) else { return }
                out[PairCandidate(a, b, turns: Int(sqlite3_column_int(stmt, 2)))] = PairDifference(
                    mean: Float(sqlite3_column_double(stmt, 5)), worst: Float(sqlite3_column_double(stmt, 6)), changed: Float(sqlite3_column_double(stmt, 7)))
            }
            return out
        }
    }

    private func read(_ sql: String, _ row: (OpaquePointer?) -> Void) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW { row(stmt) }
    }

    private func write<T>(_ sql: String, _ entries: [T], _ bindRow: (OpaquePointer?, T) -> Void) {
        guard !entries.isEmpty else { return }
        queue.sync {
            exec("BEGIN")
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { exec("ROLLBACK"); return }
            for e in entries { sqlite3_reset(stmt); bindRow(stmt, e); sqlite3_step(stmt) }
            sqlite3_finalize(stmt)
            exec("COMMIT")
        }
    }

    private func bindBlur(_ stmt: OpaquePointer?, _ i: Int32, _ blur: BlurMeasure?) {
        guard let b = blur else { sqlite3_bind_null(stmt, i); return }
        _ = [b.blur, b.smear, b.streaks, b.texture].withUnsafeBytes { sqlite3_bind_blob(stmt, i, $0.baseAddress, Int32($0.count), Self.transient) }
    }

    private func decodeBlur(_ data: Data?) -> BlurMeasure? {
        guard let data, data.count == 16 else { return nil }
        let v = data.withUnsafeBytes { raw in (0..<4).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }
        return BlurMeasure(blur: v[0], smear: v[1], streaks: v[2], texture: v[3])
    }

    // MARK: - Sharing results between devices

    private static let schema = """
        (id TEXT PRIMARY KEY, sig TEXT NOT NULL, ver INTEGER NOT NULL,
         filename TEXT, uti TEXT, size INTEGER, metrics BLOB NOT NULL,
         aesthetics REAL, utility INTEGER, thumb BLOB, fp BLOB, blur BLOB)
        """

    /// Writes the given results to a new file, keyed by `idMap` (this device's ID -> an ID every device shares).
    /// Returns how many results were written.
    func export(to url: URL, idMap: [String: String]) -> Int {
        try? FileManager.default.removeItem(at: url)
        return queue.sync {
            guard bind("ATTACH DATABASE ? AS share", url.path) else { return 0 }
            defer { exec("DETACH DATABASE share") }
            exec("CREATE TABLE share.analysis \(Self.schema)")
            exec("CREATE TABLE share.shots \(Self.shotsSchema)")
            exec("CREATE TABLE share.checks \(Self.checksSchema)")
            exec("CREATE TEMP TABLE idmap (local TEXT PRIMARY KEY, shared TEXT NOT NULL)")
            defer { exec("DROP TABLE temp.idmap") }
            insertPairs("INSERT OR REPLACE INTO temp.idmap VALUES (?, ?)", idMap.map { ($0.key, $0.value) })
            var stmt: OpaquePointer?
            let sql = """
                INSERT OR REPLACE INTO share.analysis
                SELECT m.shared, a.sig, a.ver, a.filename, a.uti, a.size, a.metrics, a.aesthetics, a.utility, a.thumb, a.fp, a.blur
                FROM analysis a JOIN temp.idmap m ON m.local = a.id WHERE a.ver = ?
                """
            exec("INSERT OR REPLACE INTO share.shots SELECT m.shared, s.sig, s.data FROM main.shots s JOIN temp.idmap m ON m.local = s.id")
            exec("""
                INSERT OR REPLACE INTO share.checks SELECT x.shared, y.shared, c.turns, c.sigA, c.sigB, c.mean, c.worst, c.changed
                FROM main.checks c JOIN temp.idmap x ON x.local = c.a JOIN temp.idmap y ON y.local = c.b
                """)
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Self.version)
            return sqlite3_step(stmt) == SQLITE_DONE ? Int(sqlite3_changes(db)) : 0
        }
    }

    /// The shared IDs and signatures in an exported file, or nil if it isn't one of Sift's.
    static func exportedEntries(at url: URL) -> [(id: String, signature: String)]? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, sig FROM analysis WHERE ver = ?", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, version)
        var out: [(String, String)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let a = sqlite3_column_text(stmt, 0), let b = sqlite3_column_text(stmt, 1) else { continue }
            out.append((String(cString: a), String(cString: b)))
        }
        return out
    }

    /// Copies results from an exported file, keyed by `idMap` (shared ID -> this device's ID). Only rows whose
    /// signature equals `signatures[local ID]` are taken, so an edited or different photo never gets another's
    /// results. Returns how many were added or replaced.
    func importResults(from url: URL, idMap: [String: String], signatures: [String: String]) -> Int {
        queue.sync {
            guard bind("ATTACH DATABASE ? AS share", url.path) else { return 0 }
            defer { exec("DETACH DATABASE share") }
            exec("CREATE TEMP TABLE idmap (shared TEXT PRIMARY KEY, local TEXT NOT NULL, sig TEXT NOT NULL)")
            defer { exec("DROP TABLE temp.idmap") }
            let rows = idMap.compactMap { shared, local in signatures[local].map { (shared, local, $0) } }
            exec("BEGIN")
            var ins: OpaquePointer?
            if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO temp.idmap VALUES (?, ?, ?)", -1, &ins, nil) == SQLITE_OK {
                for (a, b, c) in rows {
                    sqlite3_reset(ins)
                    sqlite3_bind_text(ins, 1, a, -1, Self.transient)
                    sqlite3_bind_text(ins, 2, b, -1, Self.transient)
                    sqlite3_bind_text(ins, 3, c, -1, Self.transient)
                    sqlite3_step(ins)
                }
                sqlite3_finalize(ins)
            }
            var stmt: OpaquePointer?
            // Files written by older versions of Sift have no second looks.
            var hasBlur = false
            read("PRAGMA share.table_info(analysis)") { if self.text($0, 1) == "blur" { hasBlur = true } }
            exec("INSERT OR REPLACE INTO main.shots SELECT m.local, s.sig, s.data FROM share.shots s JOIN temp.idmap m ON m.shared = s.id AND m.sig = s.sig")
            // Two IDs sort differently on each device, so put unrotated pairs in this device's order.
            exec("""
                INSERT OR REPLACE INTO main.checks
                SELECT CASE WHEN c.turns = 0 AND y.local < x.local THEN y.local ELSE x.local END,
                       CASE WHEN c.turns = 0 AND y.local < x.local THEN x.local ELSE y.local END, c.turns,
                       CASE WHEN c.turns = 0 AND y.local < x.local THEN c.sigB ELSE c.sigA END,
                       CASE WHEN c.turns = 0 AND y.local < x.local THEN c.sigA ELSE c.sigB END, c.mean, c.worst, c.changed
                FROM share.checks c JOIN temp.idmap x ON x.shared = c.a AND x.sig = c.sigA JOIN temp.idmap y ON y.shared = c.b AND y.sig = c.sigB
                """)
            let sql = """
                INSERT OR REPLACE INTO main.analysis (id, sig, ver, filename, uti, size, metrics, aesthetics, utility, thumb, fp, blur)
                SELECT m.local, s.sig, s.ver, s.filename, s.uti, s.size, s.metrics, s.aesthetics, s.utility, s.thumb, s.fp, \(hasBlur ? "s.blur" : "NULL")
                FROM share.analysis s JOIN temp.idmap m ON m.shared = s.id AND m.sig = s.sig WHERE s.ver = ?
                """
            var changed = 0
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, Self.version)
                if sqlite3_step(stmt) == SQLITE_DONE { changed = Int(sqlite3_changes(db)) }
                sqlite3_finalize(stmt)
            }
            exec(changed > 0 ? "COMMIT" : "ROLLBACK")
            return changed
        }
    }

    private func bind(_ sql: String, _ value: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, value, -1, Self.transient)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func insertPairs(_ sql: String, _ pairs: [(String, String)]) {
        exec("BEGIN")
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            for (a, b) in pairs {
                sqlite3_reset(stmt)
                sqlite3_bind_text(stmt, 1, a, -1, Self.transient)
                sqlite3_bind_text(stmt, 2, b, -1, Self.transient)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        exec("COMMIT")
    }

    func reset() {
        queue.sync {
            for table in ["analysis", "shots", "checks"] { exec("DELETE FROM \(table)") }
            exec("VACUUM")
        }
    }

    // MARK: - Helpers

    private func text(_ stmt: OpaquePointer?, _ i: Int32) -> String? {
        guard let c = sqlite3_column_text(stmt, i) else { return nil }
        return String(cString: c)
    }

    private func blob(_ stmt: OpaquePointer?, _ i: Int32) -> Data? {
        let n = Int(sqlite3_column_bytes(stmt, i))
        guard n > 0, let p = sqlite3_column_blob(stmt, i) else { return nil }
        return Data(bytes: p, count: n)
    }

    /// Fixed 48-byte layout: 8 floats then 2 hashes.
    private func encodeMetrics(_ m: ImageMetrics) -> Data {
        var d = Data(capacity: 48)
        for f in [m.meanLuma, m.lumaStdDev, m.p95Luma, m.darkFraction, m.brightFraction, m.sharpness, m.globalSharpness, m.edgeDensity] {
            withUnsafeBytes(of: f.bitPattern.littleEndian) { d.append(contentsOf: $0) }
        }
        withUnsafeBytes(of: m.pHash.littleEndian) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: m.dHash.littleEndian) { d.append(contentsOf: $0) }
        return d
    }

    private func decodeMetrics(_ data: Data?) -> ImageMetrics? {
        guard let data, data.count == 48 else { return nil }
        let bytes = [UInt8](data)
        func u32(_ o: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[o + $1]) << (8 * UInt32($1)) } }
        func u64(_ o: Int) -> UInt64 { (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[o + $1]) << (8 * UInt64($1)) } }
        let f = (0..<8).map { Float(bitPattern: u32($0 * 4)) }
        return ImageMetrics(meanLuma: f[0], lumaStdDev: f[1], p95Luma: f[2], darkFraction: f[3], brightFraction: f[4],
                            sharpness: f[5], globalSharpness: f[6], edgeDensity: f[7], pHash: u64(32), dHash: u64(40))
    }
}
