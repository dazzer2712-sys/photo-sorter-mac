import Foundation

enum LogCoding {
    static func enc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\t", with: "\\t").replacingOccurrences(of: "\n", with: "\\n")
    }
    static func dec(_ s: String) -> String {
        var out = ""
        var it = s.makeIterator()
        while let c = it.next() {
            if c == "\\" {
                guard let n = it.next() else { out.append(c); break }
                switch n {
                case "t": out.append("\t")
                case "n": out.append("\n")
                case "\\": out.append("\\")
                default: out.append(c); out.append(n)
                }
            } else { out.append(c) }
        }
        return out
    }
}

public enum Executor {
    /// Moves the files in the plan. Never deletes, never overwrites. Safe to pause or cancel at any time.
    public static func execute(plan: Plan, control: RunControl, progress: @escaping (ProgressUpdate) -> Void) throws -> SortOutcome {
        let fm = FileManager.default
        let reporter = Reporter(control: control, callback: progress)
        let src = plan.options.sourceRoot
        let dst = plan.options.destRoot
        let sorted = plan.sortedFolder
        let reports = sorted + "/_Reports"
        var stamp = Fmt.stamp(Date())
        try fm.createDirectory(atPath: reports, withIntermediateDirectories: true)
        // Never reuse a log name, even if two sorts start in the same second.
        var counter = 1
        while fm.fileExists(atPath: reports + "/undo-log-" + stamp + ".tsv") {
            counter += 1
            stamp = Fmt.stamp(Date()) + "_" + String(counter)
        }
        let logPath = reports + "/undo-log-" + stamp + ".tsv"
        let header = "#TSORT-UNDO-LOG 2\n#SOURCE-ROOT\t" + LogCoding.enc(src) + "\n#DEST-ROOT\t" + LogCoding.enc(dst) + "\n"
        try header.write(toFile: logPath, atomically: true, encoding: .utf8)
        guard let log = FileHandle(forWritingAtPath: logPath) else { throw SorterError.notWritable("") }
        defer { try? log.close() }
        try log.seekToEnd()

        var outcome = SortOutcome()
        outcome.total = plan.moves.count
        outcome.undoLogPath = logPath
        let destDevice = Planner.device(dst)
        reporter.begin("Moving your files", total: Double(plan.moves.count))

        for (j, m) in plan.moves.enumerated() {
            do { try control.checkpoint() } catch { outcome.cancelled = true; break }
            inPool {
                let from = src == "/" ? "/" + m.srcRel : src + "/" + m.srcRel
                // Is it still the file we planned to move?
                guard let a = try? fm.attributesOfItem(atPath: from), (a[.type] as? FileAttributeType) == .typeRegular,
                      let size = (a[.size] as? NSNumber)?.int64Value, size == m.size,
                      let mt = (a[.modificationDate] as? Date)?.timeIntervalSince1970, abs(mt - m.mtime) < 2 else {
                    outcome.gone += 1; return
                }
                if let dd = destDevice, let sd = (a[.systemNumber] as? NSNumber)?.intValue, sd != dd { outcome.failed += 1; return }
                var to = dst == "/" ? "/" + m.dstRel : dst + "/" + m.dstRel
                if (try? fm.attributesOfItem(atPath: to)) != nil {
                    // Something is already there (never overwrite): add " (1)", " (2)"...
                    let dir = (to as NSString).deletingLastPathComponent
                    let name = (to as NSString).lastPathComponent
                    let ext = (name as NSString).pathExtension
                    let base = (name as NSString).deletingPathExtension
                    var n = 0
                    var cand = to
                    while (try? fm.attributesOfItem(atPath: cand)) != nil || fm.fileExists(atPath: cand) {
                        n += 1
                        cand = dir + "/" + (base.isEmpty ? name : base) + " (\(n))" + (ext.isEmpty || base.isEmpty ? "" : "." + ext)
                    }
                    to = cand
                }
                do {
                    try fm.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try fm.moveItem(atPath: from, toPath: to)
                } catch { outcome.failed += 1; return }
                if fm.fileExists(atPath: to) && (try? fm.attributesOfItem(atPath: from)) == nil {
                    let toRel = Planner.rel(to, under: dst)
                    let line = LogCoding.enc(m.srcRel) + "\t" + LogCoding.enc(toRel) + "\t" + m.kind.rawValue + "\n"
                    try? log.write(contentsOf: Data(line.utf8))
                    outcome.moved += 1
                } else { outcome.failed += 1 }
            }
            if j % 50 == 0 { try? log.synchronize() }
            reporter.tick(Double(j + 1), detail: "\(Fmt.commas(outcome.moved)) moved")
        }
        try? log.synchronize()
        reporter.tick(Double(outcome.moved + outcome.failed + outcome.gone), detail: "\(Fmt.commas(outcome.moved)) moved", force: true)

        // the final report
        let reportPath = reports + "/Sort-Report-" + stamp + ".txt"
        let txt = Reports.text(plan: plan, title: "PHOTO SORTER - SORT REPORT", made: Date(), outcome: outcome)
        try? txt.write(toFile: reportPath, atomically: true, encoding: .utf8)
        outcome.reportPath = reportPath
        return outcome
    }
}
