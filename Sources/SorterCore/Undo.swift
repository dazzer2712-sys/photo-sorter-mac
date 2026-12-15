import Foundation

public struct UndoLogInfo: Sendable {
    public var path: String
    public var name: String
    public var count: Int
    public var sourceRoot: String?    // nil for logs from the old Terminal version
    public var destRoot: String?
}

public struct UndoOutcome: Sendable {
    public var restored = 0
    public var renamed = 0      // something was in the way, so " (1)" was added
    public var missing = 0      // not where we left them any more
    public var failed = 0
    public var cancelled = false
}

public enum Undo {
    static func logs(destRoot: String) -> [String] {
        let reports = (destRoot == "/" ? "" : destRoot) + "/Sorted/_Reports"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: reports)) ?? []
        return names.filter { $0.hasPrefix("undo-log-") && $0.hasSuffix(".tsv") && !$0.contains("UNDONE") }
            .sorted().map { reports + "/" + $0 }
    }

    static func parse(_ path: String) -> (header: [String: String], entries: [(String, String, String)])? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var header: [String: String] = [:]
        var entries: [(String, String, String)] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#") {
                let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 { header[String(parts[0])] = LogCoding.dec(String(parts[1])) }
                continue
            }
            let p = line.split(separator: "\t", omittingEmptySubsequences: false)
            if p.count >= 2 { entries.append((LogCoding.dec(String(p[0])), LogCoding.dec(String(p[1])), p.count > 2 ? String(p[2]) : "")) }
        }
        return (header, entries)
    }

    /// The most recent sort that has not been undone yet.
    public static func latest(destRoot: String) -> UndoLogInfo? {
        let root = Planner.clean(destRoot)
        guard let path = logs(destRoot: root).last, let p = parse(path) else { return nil }
        return UndoLogInfo(path: path, name: (path as NSString).lastPathComponent, count: p.entries.count,
                           sourceRoot: p.header["#SOURCE-ROOT"], destRoot: p.header["#DEST-ROOT"])
    }

    /// Puts every file from the last sort back where it was. Nothing is deleted or overwritten.
    /// `sourceRootOverride` is only used if the original photos folder can't be found any more.
    public static func undoLast(destRoot: String, sourceRootOverride: String? = nil, control: RunControl,
                                progress: @escaping (ProgressUpdate) -> Void) throws -> UndoOutcome {
        let fm = FileManager.default
        let reporter = Reporter(control: control, callback: progress)
        let dst = Planner.clean(destRoot)
        guard Planner.isDirectory(dst) else { throw SorterError.folderMissing(dst) }
        guard let logPath = logs(destRoot: dst).last, let parsed = parse(logPath), !parsed.entries.isEmpty else { throw SorterError.noUndoLog }

        var srcRoot = dst
        if let h = parsed.header["#SOURCE-ROOT"] {
            if Planner.isDirectory(h) { srcRoot = h }
            else if let o = sourceRootOverride, Planner.isDirectory(Planner.clean(o)) { srcRoot = Planner.clean(o) }
            else { throw SorterError.folderMissing(h) }
        }
        let destDevice = Planner.device(dst)
        var outcome = UndoOutcome()
        let entries = parsed.entries
        reporter.begin("Putting files back", total: Double(entries.count))
        var used = Set<String>()
        var n = 0
        for (srcRel, dstRel, _) in entries.reversed() {
            do { try control.checkpoint() } catch { outcome.cancelled = true; break }
            n += 1
            inPool {
                let moved = dst == "/" ? "/" + dstRel : dst + "/" + dstRel
                let orig = srcRoot == "/" ? "/" + srcRel : srcRoot + "/" + srcRel
                guard let a = try? fm.attributesOfItem(atPath: moved) else {
                    outcome.missing += 1; return
                }
                if let dd = destDevice, let md = (a[.systemNumber] as? NSNumber)?.intValue, md != dd { outcome.failed += 1; return }
                var target = orig
                if (try? fm.attributesOfItem(atPath: target)) != nil || used.contains(target.lowercased()) {
                    let dir = (orig as NSString).deletingLastPathComponent
                    let name = (orig as NSString).lastPathComponent
                    let ext = (name as NSString).pathExtension
                    let base = (name as NSString).deletingPathExtension
                    var k = 0
                    var cand = orig
                    while (try? fm.attributesOfItem(atPath: cand)) != nil || used.contains(cand.lowercased()) {
                        k += 1
                        cand = dir + "/" + (base.isEmpty ? name : base) + " (\(k))" + (ext.isEmpty || base.isEmpty ? "" : "." + ext)
                    }
                    target = cand
                    outcome.renamed += 1
                }
                used.insert(target.lowercased())
                do {
                    try fm.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try fm.moveItem(atPath: moved, toPath: target)
                } catch { outcome.failed += 1; return }
                if (try? fm.attributesOfItem(atPath: target)) != nil { outcome.restored += 1 } else { outcome.failed += 1 }
            }
            reporter.tick(Double(n), detail: "\(Fmt.commas(outcome.restored)) put back")
        }
        reporter.tick(Double(n), detail: "\(Fmt.commas(outcome.restored)) put back", force: true)

        // Tidy up folders the sorter made that are now completely empty (never touches files).
        if !outcome.cancelled { removeEmptyFolders(under: (dst == "/" ? "" : dst) + "/Sorted") }

        if !outcome.cancelled && outcome.failed == 0 {
            let done = logPath.replacingOccurrences(of: ".tsv", with: ".UNDONE-" + Fmt.stamp(Date()) + ".tsv")
            try? fm.moveItem(atPath: logPath, toPath: done)
        }
        return outcome
    }

    static func removeEmptyFolders(under root: String) {
        let fm = FileManager.default
        func walk(_ dir: String) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names {
                let p = dir + "/" + name
                guard let a = try? fm.attributesOfItem(atPath: p), (a[.type] as? FileAttributeType) == .typeDirectory else { continue }
                if p == root + "/_Reports" { continue }
                walk(p)
                if ((try? fm.contentsOfDirectory(atPath: p)) ?? ["x"]).isEmpty { try? fm.removeItem(atPath: p) }   // empty folders only
            }
        }
        walk(root)
    }
}
