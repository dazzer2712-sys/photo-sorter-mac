import Foundation

public struct SortOutcome: Sendable {
    public var total = 0
    public var moved = 0
    public var failed = 0
    public var gone = 0          // vanished or changed since the preview, so left alone
    public var cancelled = false
    public var undoLogPath = ""
    public var reportPath = ""
}

enum Reports {
    static func csvQuote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    static func text(plan: Plan, title: String, made: Date, outcome: SortOutcome?) -> String {
        let s = plan.summary
        var out = ""
        func say(_ t: String = "") { out += t + "\n" }
        say(title)
        say("Made: " + Fmt.nice(made))
        say("Photos folder checked: " + plan.options.sourceRoot)
        say("Sorted folder: " + plan.sortedFolder)
        say()
        if let o = outcome {
            say(o.cancelled ? "THIS SORT WAS STOPPED PART-WAY. Nothing was deleted. Use \"Undo last sort\" to put back what was moved." : "SORT FINISHED. NOTHING WAS DELETED.")
            say("  Files moved:                   \(Fmt.commas(o.moved))")
            if o.failed > 0 { say("  Could not be moved (left where they were): \(Fmt.commas(o.failed))") }
            if o.gone > 0 { say("  Gone or changed since the preview (left alone): \(Fmt.commas(o.gone))") }
            say("  Undo log: " + o.undoLogPath)
        } else {
            say("THIS IS ONLY A PREVIEW. NOTHING HAS BEEN MOVED.")
        }
        say()
        say("SUMMARY")
        say("  New photos and videos looked at:  \(Fmt.commas(s.newFiles))")
        if s.alreadySorted > 0 { say("  Already-sorted files used only for matching duplicates:  \(Fmt.commas(s.alreadySorted))") }
        say("  Will be sorted into Sorted/YEAR/YEAR-MONTH:   \(Fmt.commas(s.originals))")
        say("  Edited versions (Sorted/_Edited/...):         \(Fmt.commas(s.edited))")
        say("  Exact duplicates (Sorted/_Duplicates/):       \(Fmt.commas(s.duplicates))")
        say("  Space the duplicates take up (what you could free up later if you ever choose to delete them yourself): " + Fmt.human(s.duplicateBytes))
        if plan.options.reviewHelpers {
            say("  Likely blurry photos (Sorted/_Review/Blurry/...):  \(Fmt.commas(s.blurry))")
            say("  Bursts found (Sorted/_Review/Bursts/...):         \(Fmt.commas(s.burstGroups)) bursts, \(Fmt.commas(s.burstFiles)) photos")
        }
        say("  Could not be read (left exactly where they are):  \(Fmt.commas(s.unreadable.count))")
        say()
        say("Where the dates came from:")
        say("  The photo's own date (EXIF):          \(s.dateSources[.exif] ?? 0)")
        say("  Apple's image reader (HEIC, PNG...):  \(s.dateSources[.imageIO] ?? 0)")
        say("  The video's own date:                 \(s.dateSources[.video] ?? 0)")
        say("  Spotlight:                            \(s.dateSources[.spotlight] ?? 0)")
        say("  File's created / modified time:       \(s.dateSources[.fileDate] ?? 0)")
        say()
        say("COUNTS BY YEAR (originals / edited)")
        for y in s.years { let c = s.byYear[y]!; say("  \(y):  \(c.originals) / \(c.edited)") }
        if s.years.isEmpty { say("  (none)") }
        say()
        say("CAN'T BE READ")
        for u in s.unreadable { say("  \(u.path)  (\(u.reason))") }
        if s.unreadable.isEmpty { say("  (none)") }
        say()
        say("EXACT DUPLICATES (the copy that will move  ->  the copy that stays)")
        var n = 0
        for m in plan.moves where m.kind == .duplicate { say("  \(m.srcRel)  ->  \(m.keeps ?? "")  (\(Fmt.human(m.size)))"); n += 1 }
        if n == 0 { say("  (none)") }
        say()
        say("EDITED FILES (kept apart from your originals)")
        n = 0
        for m in plan.moves where m.kind == .edited { say("  \(m.srcRel)"); n += 1 }
        if n == 0 { say("  (none)") }
        if plan.options.reviewHelpers {
            say()
            say("LIKELY BLURRY (a guess, not a verdict - have a look)")
            n = 0
            for m in plan.moves where m.kind == .blurry { say("  \(m.srcRel)  (\(m.note ?? ""))"); n += 1 }
            if n == 0 { say("  (none)") }
            say()
            say("BURSTS (best shot in .../Best, the rest in .../Others)")
            n = 0
            for m in plan.moves where m.kind == .burstBest || m.kind == .burstOther {
                say("  \(m.kind == .burstBest ? "BEST  " : "other ") \(m.srcRel)  (\(m.note ?? ""))"); n += 1
            }
            if n == 0 { say("  (none)") }
        }
        say()
        say("Every planned move is in the spreadsheet next to this file (Preview-Report-....csv).")
        return out
    }

    static func csv(plan: Plan) -> String {
        var out = "What,From,To,Keeps this copy,Size (bytes),Month,Date came from,Note\n"
        for m in plan.moves {
            out += [m.kind.rawValue, m.srcRel, m.dstRel, m.keeps ?? "", String(m.size), m.ym ?? "", m.dateSource?.rawValue ?? "", m.note ?? ""]
                .map(csvQuote).joined(separator: ",") + "\n"
        }
        return out
    }

    static func writePreview(plan: inout Plan, made: Date) throws {
        try text(plan: plan, title: "PHOTO SORTER - PREVIEW REPORT", made: made, outcome: nil)
            .write(toFile: plan.reportTextPath, atomically: true, encoding: .utf8)
        try csv(plan: plan).write(toFile: plan.reportCSVPath, atomically: true, encoding: .utf8)
    }
}
